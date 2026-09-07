--@title: FreeCamController
--[[@description:
	Shift+P detaches the camera and flies it: WASD + mouse look, E/Q (or Space/Ctrl) for height, wheel
	or Shift/Alt for speed. PRIVATE SERVERS ONLY — on a public server the key does nothing at all, so
	a match is never watched from the sky. Client-only; the camera never leaves this machine.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local CameraKit = Import("CameraKit")
local MatchmakingConfig = Import("Config/MatchmakingConfig")
local Notice = Import("Notice")

local FreeCamController = {}

local OWNER = "FreeCam"
local BIND = "FreeCamStep"

local BASE_SPEED = 180 -- studs/sec
local SPEED_MIN, SPEED_MAX = 8, 2000
local WHEEL_STEP = 1.2
local FAST_MULT, SLOW_MULT = 6, 0.2
local LOOK_SENS = 0.005 -- radians per pixel of mouse travel
local PITCH_LIMIT = math.rad(88)

local player = Players.LocalPlayer

local active = false
local pos = Vector3.zero
local yaw, pitch = 0, 0
local speed = BASE_SPEED
local savedMouseIcon = true
local wasUiLocked = false

-- Lazy: the kart input module is only needed once somebody actually flies, and this controller must
-- not drag the KartController tree onto the boot path to sit idle on a public server.
local function kartInput(): any?
	local ok, mod = pcall(Import, "InputGather")
	return if ok then mod else nil
end

local function playerControls(): any?
	local ps = player:FindFirstChild("PlayerScripts")
	local pm = ps and ps:FindFirstChild("PlayerModule")
	if not pm then
		return nil
	end
	local ok, module = pcall(require, pm)
	if not ok then
		return nil
	end
	local ok2, controls = pcall(function()
		return module:GetControls()
	end)
	return if ok2 then controls else nil
end

local function moveAxis(): Vector3
	local x, y, z = 0, 0, 0
	if UserInputService:IsKeyDown(Enum.KeyCode.W) then z -= 1 end
	if UserInputService:IsKeyDown(Enum.KeyCode.S) then z += 1 end
	if UserInputService:IsKeyDown(Enum.KeyCode.A) then x -= 1 end
	if UserInputService:IsKeyDown(Enum.KeyCode.D) then x += 1 end
	if UserInputService:IsKeyDown(Enum.KeyCode.E) or UserInputService:IsKeyDown(Enum.KeyCode.Space) then y += 1 end
	if UserInputService:IsKeyDown(Enum.KeyCode.Q) or UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) then y -= 1 end
	return Vector3.new(x, y, z)
end

local function step(dt: number)
	local cam = Workspace.CurrentCamera
	if not cam or not CameraKit.isTop(OWNER) then
		return
	end
	-- Re-asserted every frame: the default camera scripts hand MouseBehavior back the moment the
	-- character respawns, which would leave the look drifting with a loose cursor.
	if UserInputService.MouseBehavior ~= Enum.MouseBehavior.LockCenter then
		UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
	end
	if cam.CameraType ~= Enum.CameraType.Scriptable then
		cam.CameraType = Enum.CameraType.Scriptable
	end

	local delta = UserInputService:GetMouseDelta()
	yaw -= delta.X * LOOK_SENS
	pitch = math.clamp(pitch - delta.Y * LOOK_SENS, -PITCH_LIMIT, PITCH_LIMIT)

	local rot = CFrame.fromEulerAnglesYXZ(pitch, yaw, 0)
	local axis = moveAxis()
	if axis.Magnitude > 0 then
		local mult = 1
		if UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) or UserInputService:IsKeyDown(Enum.KeyCode.RightShift) then
			mult = FAST_MULT
		elseif UserInputService:IsKeyDown(Enum.KeyCode.LeftAlt) then
			mult = SLOW_MULT
		end
		-- Height is WORLD up, not the lens's: pitched down, a camera-relative rise flies you into the
		-- floor you were looking at.
		local flat = rot:VectorToWorldSpace(Vector3.new(axis.X, 0, axis.Z))
		pos += (flat + Vector3.new(0, axis.Y, 0)).Unit * (speed * mult * dt)
	end
	cam.CFrame = CFrame.new(pos) * rot
end

local function setActive(on: boolean)
	if on == active then
		return
	end
	active = on

	local controls = playerControls()
	local input = kartInput()

	if on then
		local cam = Workspace.CurrentCamera
		local cf = if cam then cam.CFrame else CFrame.new()
		pos = cf.Position
		-- Seeded off the live lens so the view never jumps on the keypress; the roll a chase cam may
		-- be carrying is dropped, which is the point of a level free cam.
		local x, y = cf:ToEulerAnglesYXZ()
		pitch, yaw = math.clamp(x, -PITCH_LIMIT, PITCH_LIMIT), y
		speed = BASE_SPEED

		CameraKit.claim(OWNER, CameraKit.Scope.Global, CameraKit.Priority.Foreground)
		if controls then
			controls:Disable()
		end
		if input then
			-- The kart parks itself on the same flag the loadout screens use, so flying off is not also
			-- steering a kart nobody can see.
			wasUiLocked = input.uiLocked
			input.uiLocked = true
		end
		savedMouseIcon = UserInputService.MouseIconEnabled
		UserInputService.MouseIconEnabled = false
		UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		RunService:BindToRenderStep(BIND, Enum.RenderPriority.Camera.Value, step)
		Notice.toast("Free cam on. Shift+P to exit")
		return
	end

	RunService:UnbindFromRenderStep(BIND)
	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	UserInputService.MouseIconEnabled = savedMouseIcon
	if input then
		input.uiLocked = wasUiLocked
	end
	if controls then
		controls:Enable()
	end
	-- unclaim, never pop: whoever was driving before (the kart chase cam) parked itself on isTop and
	-- resumes on its own the frame we let go. Only a camera with no owner left is ours to hand back.
	CameraKit.unclaim(OWNER)
	if not CameraKit.isOwned() then
		CameraKit.release()
	end
	Notice.toast("Free cam off")
end

function FreeCamController:Init()
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or input.KeyCode ~= Enum.KeyCode.P then
			return
		end
		if not (UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)) then
			return
		end
		-- Asked per press, not cached: the stamp arrives with the initial snapshot, which a very early
		-- keypress can beat.
		if not (active or MatchmakingConfig.IsPrivateServer()) then
			return
		end
		setActive(not active)
	end)

	UserInputService.InputChanged:Connect(function(input, gameProcessed)
		if active and not gameProcessed and input.UserInputType == Enum.UserInputType.MouseWheel then
			speed = math.clamp(speed * (WHEEL_STEP ^ input.Position.Z), SPEED_MIN, SPEED_MAX)
		end
	end)
end

return FreeCamController
