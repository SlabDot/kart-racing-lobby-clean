--@title: DashController
--[[@description: On-foot lobby dash. Q, or a double-tap of Space, throws the character along its
	movement direction: a hard launch that bleeds off into a run, steerable while it lasts. Client-only
	— the client owns its own character, so the burst replicates on its own (the trail and the FOV kick
	are local feel, seen only by the dasher). Q defers to InteractionController, so standing at a
	prompt Q still opens the prompt. ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local InteractionController = require(Controllers:WaitForChild("InteractionController"))
local Shared = Controllers:WaitForChild("Shared")
local CameraFov = require(Shared:WaitForChild("CameraFov"))
local MenuManager = require(Shared:WaitForChild("MenuManager"))
local PlayerState = require(Shared:WaitForChild("PlayerState"))
local UiSound = require(Shared:WaitForChild("UiSound"))

local PEAK_SPEED = 150
local EXIT_SPEED = 34 -- roughly a run, so the dash hands back to walking instead of stopping dead
local DURATION = 0.4 -- ~29 studs of ground covered under the decay curve
local COOLDOWN = 1.25
local LIFT = 14 -- clears a curb; only from the ground, or a double-tap would read as a second jump
local TURN_RATE = 5 -- rad-ish per second of steering; a heavier dash turns lazier
local DOUBLE_TAP = 0.28
local FOV_KICK = 13
local FOV_TAU = 0.16
local ACCENT = Color3.fromRGB(150, 190, 255)

local DashController = {}

local player = Players.LocalPlayer
local readyAt = 0
local lastSpace = 0
local airDashUsed = false
local fovKick = 0
local fovHeld = false

type Dash = {
	root: BasePart,
	humanoid: Humanoid,
	velocity: LinearVelocity,
	trail: Trail,
	dir: Vector3,
	elapsed: number,
}
local active: Dash? = nil

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function makeTrail(root: BasePart): Trail
	local top = Instance.new("Attachment")
	top.Position = Vector3.new(0, 1.4, 0)
	top.Parent = root
	local bottom = Instance.new("Attachment")
	bottom.Position = Vector3.new(0, -1.4, 0)
	bottom.Parent = root

	local trail = Instance.new("Trail")
	trail.Attachment0 = top
	trail.Attachment1 = bottom
	trail.Lifetime = 0.4
	trail.Color = ColorSequence.new(ACCENT)
	trail.LightEmission = 0.8
	trail.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.15),
		NumberSequenceKeypoint.new(1, 1),
	})
	trail.WidthScale = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1.35),
		NumberSequenceKeypoint.new(1, 0),
	})
	trail.Parent = root
	return trail
end

local function stop()
	local dash = active
	if not dash then
		return
	end
	active = nil
	dash.velocity.Enabled = false
	dash.trail.Enabled = false
	local top, bottom = dash.trail.Attachment0, dash.trail.Attachment1
	-- The trail outlives the dash by its own Lifetime; cutting it at once leaves a stub in the air.
	task.delay(dash.trail.Lifetime, function()
		dash.trail:Destroy()
		if top then
			top:Destroy()
		end
		if bottom then
			bottom:Destroy()
		end
	end)
	dash.velocity.Attachment0:Destroy()
	dash.velocity:Destroy()
end

local function start()
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not root or not humanoid or humanoid.Health <= 0 or humanoid.Sit then
		return
	end
	local grounded = humanoid.FloorMaterial ~= Enum.Material.Air
	if not grounded and airDashUsed then
		return
	end
	local move = humanoid.MoveDirection
	local dir = flat(if move.Magnitude > 0.1 then move else root.CFrame.LookVector)
	if dir.Magnitude < 1e-3 then
		return
	end
	dir = dir.Unit

	stop()
	readyAt = os.clock() + COOLDOWN
	airDashUsed = not grounded

	-- Plane mode leaves world Y free, so the dash never cancels gravity or flattens a jump arc.
	local attachment = Instance.new("Attachment")
	attachment.Parent = root
	local velocity = Instance.new("LinearVelocity")
	velocity.Attachment0 = attachment
	velocity.RelativeTo = Enum.ActuatorRelativeTo.World
	velocity.VelocityConstraintMode = Enum.VelocityConstraintMode.Plane
	velocity.PrimaryTangentAxis = Vector3.xAxis
	velocity.SecondaryTangentAxis = Vector3.zAxis
	velocity.PlaneVelocity = Vector2.new(dir.X * PEAK_SPEED, dir.Z * PEAK_SPEED)
	velocity.MaxForce = math.huge
	velocity.Parent = root

	if grounded then
		local current = root.AssemblyLinearVelocity
		root.AssemblyLinearVelocity = Vector3.new(current.X, math.max(current.Y, LIFT), current.Z)
	end

	active = {
		root = root,
		humanoid = humanoid,
		velocity = velocity,
		trail = makeTrail(root),
		dir = dir,
		elapsed = 0,
	}
	fovKick = FOV_KICK
	UiSound.play("Hop", 0.5, 0.95)
end

local function stepDash(dt: number)
	local dash = active
	if not dash then
		return
	end
	local humanoid = dash.humanoid
	if humanoid.Health <= 0 or humanoid.Sit or not dash.root:IsDescendantOf(Workspace) or not PlayerState.isLobby() then
		return stop()
	end
	dash.elapsed += dt
	if dash.elapsed >= DURATION then
		return stop()
	end

	local move = humanoid.MoveDirection
	if move.Magnitude > 0.1 then
		local wanted = flat(move).Unit
		dash.dir = flat(dash.dir:Lerp(wanted, math.min(TURN_RATE * dt, 1))).Unit
	end

	local remaining = 1 - dash.elapsed / DURATION
	local speed = EXIT_SPEED + (PEAK_SPEED - EXIT_SPEED) * remaining * remaining
	dash.velocity.PlaneVelocity = Vector2.new(dash.dir.X * speed, dash.dir.Z * speed)
end

-- Additive on top of whatever CameraFov settled the default camera at; skipped entirely while a
-- scripted camera (garage, kart) owns the frame.
local function stepFov(dt: number)
	if fovKick <= 0.01 and not fovHeld then
		return
	end
	fovKick = if fovKick > 0.01 then fovKick * math.exp(-dt / FOV_TAU) else 0
	local cam = Workspace.CurrentCamera
	if not cam or cam.CameraType == Enum.CameraType.Scriptable then
		fovHeld = false
		return
	end
	cam.FieldOfView = CameraFov.base() + fovKick
	fovHeld = fovKick > 0
end

local function tryDash()
	if os.clock() < readyAt or not PlayerState.isLobby() or MenuManager.groupOpen("panel") then
		return
	end
	start()
end

function DashController:Init() end

function DashController:Start()
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return
		end
		if input.KeyCode == Enum.KeyCode.Q then
			if InteractionController.armedKey() ~= Enum.KeyCode.Q then
				tryDash()
			end
		elseif input.KeyCode == Enum.KeyCode.Space then
			local now = os.clock()
			if now - lastSpace <= DOUBLE_TAP then
				lastSpace = 0
				tryDash()
			else
				lastSpace = now
			end
		end
	end)

	player.CharacterAdded:Connect(function()
		stop()
		airDashUsed = false
	end)

	RunService.Heartbeat:Connect(function(dt)
		stepDash(dt)
		stepFov(dt)
		if airDashUsed and not active then
			local character = player.Character
			local humanoid = character and character:FindFirstChildOfClass("Humanoid")
			if humanoid and humanoid.FloorMaterial ~= Enum.Material.Air then
				airDashUsed = false
			end
		end
	end)
end

return DashController
