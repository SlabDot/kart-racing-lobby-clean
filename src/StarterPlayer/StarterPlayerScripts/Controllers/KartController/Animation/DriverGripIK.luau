--!strict
--@title: DriverGripIK
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Pins the driver's hands to the steering mesh with IKControl, so the grip tracks the bars
	continuously instead of snapping between DriverAnimator's three canned steer poses.

	Handlebar karts only (SteeringMesh decides) -- disc wheels keep the animation-only grip.
	Local player's own kart; the solved pose replicates via the network-owned character.

	Grip points: the mesh's authored LeftHandAttachment/RightHandAttachment, so moving those in
	Studio moves the hands -- no code change. Only a mesh shipping without them falls back to a
	point derived from the bar's span.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Utilities = Shared:WaitForChild("Utilities")
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local SteeringMesh = require(script.Parent.SteeringMesh)

local DriverGripIK = {}

local ENABLE_ATTR = "Kart_DriverGripIK"
local WEIGHT_ATTR = "Kart_DriverGripWeight"
-- Flip if the driver's arms end up crossed on a given mesh: the bar's long axis has no
-- inherent handedness, so which end is "left" depends on how the mesh was modelled.
local SWAP_ATTR = "Kart_DriverGripSwap"
-- Damping on the solve, seconds. Rides out the animator's pose crossfades so the hands ease
-- along the bar instead of popping when a steer triplet swaps.
local SMOOTH_TIME = 0.08
-- Derived grips only: inset from each end of the bar. The mesh spans 5.6 studs on the ATV,
-- which is reachable but splays the arms wide; pulling the hands inboard reads better and
-- leaves the solver slack. Live-tunable, since the right value is a look judgement.
local GRIP_INSET = 1.35
local GRIP_INSET_ATTR = "Kart_DriverGripInset"
-- Elbow direction. Without a Pole the solver is free to pick either elbow orientation and
-- flips between them mid-turn -- the "sometimes it reaches wrong" case. This pins the elbows
-- out and down from the bar, in Body-local studs (+X back, +Y up, +Z the driver's left).
local POLE_BACK = 1.0
local POLE_DOWN = 2.0
local POLE_OUT = 1.5

-- Every kart already ships authored LeftHandAttachment/RightHandAttachment on its steering
-- mesh -- those are the real grips and always win. `side` only places the last-resort derived
-- fallback: kart forward is -Body.RightVector, which puts the bar's +long end on the LEFT.
local ARMS = {
	{ attachment = "LeftHandAttachment", chainRoot = "LeftUpperArm", hand = "LeftHand", side = 1 },
	{ attachment = "RightHandAttachment", chainRoot = "RightUpperArm", hand = "RightHand", side = -1 },
}

export type Handle = { detach: () -> () }

function DriverGripIK.attach(kartModel: Model): Handle
	local noop: Handle = { detach = function() end }

	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then return noop end

	local steering = SteeringMesh.resolve(body)
	if not steering or not steering.isBar or not steering.grip then return noop end
	local grip = steering.grip :: BasePart

	local trove = ModuleUtils.Trove.new()
	local alive = true
	local enabled = workspace:GetAttribute(ENABLE_ATTR) ~= false
	local controls: { IKControl } = {}

	local axis, span = SteeringMesh.longAxis(grip)
	local swap = if workspace:GetAttribute(SWAP_ATTR) == true then -1 else 1
	local inset = workspace:GetAttribute(GRIP_INSET_ATTR)
	if typeof(inset) ~= "number" then inset = GRIP_INSET end

	-- The authored hand attachment wins. Only a mesh that ships without one falls back to a
	-- derived point, and that one is owned by this attach so nothing accumulates on the model.
	local function resolveGrip(name: string, side: number): Attachment
		local existing = grip:FindFirstChild(name)
		if existing and existing:IsA("Attachment") then return existing end
		local a = Instance.new("Attachment")
		a.Name = name
		a.CFrame = CFrame.new(axis * (side * swap) * math.max(span / 2 - inset, 0))
		a.Parent = grip
		trove:Add(a)
		return a
	end

	-- Pole lives on the Body, not the bar: the elbow should hold its direction relative to the
	-- seated driver rather than swinging around with the steering. Placed off wherever the grip
	-- actually ended up, so an authored attachment drags its pole with it.
	local function resolvePole(name: string, gripAtt: Attachment): Attachment
		local existing = body:FindFirstChild(name)
		if existing and existing:IsA("Attachment") then return existing end
		local g = body.CFrame:PointToObjectSpace(gripAtt.WorldPosition)
		local outward = if g.Z >= 0 then POLE_OUT else -POLE_OUT
		local a = Instance.new("Attachment")
		a.Name = name
		a.CFrame = CFrame.new(g.X + POLE_BACK, g.Y - POLE_DOWN, g.Z + outward)
		a.Parent = body
		trove:Add(a)
		return a
	end

	local function clearControls()
		for _, ik in controls do
			ik:Destroy()
		end
		table.clear(controls)
	end

	local function bindCharacter(char: Model?)
		clearControls()
		if not char or not alive or not enabled then return end
		local hum = char:FindFirstChildOfClass("Humanoid")
		if not hum then return end

		local weight = workspace:GetAttribute(WEIGHT_ATTR)
		for _, arm in ARMS do
			local chainRoot = char:FindFirstChild(arm.chainRoot) :: BasePart?
			local hand = char:FindFirstChild(arm.hand) :: BasePart?
			if not (chainRoot and hand) then
				-- R6 or a rig missing the arm; that side just keeps the animated pose.
				warn(string.format("[DriverGripIK] %s/%s missing; grip IK off for that arm",
					arm.chainRoot, arm.hand))
				continue
			end
			local ik = Instance.new("IKControl")
			-- Position, not Transform: Transform also demands an exact hand ROTATION, and when
			-- that is unreachable the solver trades away position to satisfy it -- which is the
			-- hand sliding off the bar. Position keeps contact and leaves the wrist to the clip.
			ik.Type = Enum.IKControlType.Position
			ik.ChainRoot = chainRoot
			ik.EndEffector = hand
			local gripAtt = resolveGrip(arm.attachment, arm.side)
			ik.Target = gripAtt
			ik.Pole = resolvePole(arm.attachment .. "Pole", gripAtt)
			ik.SmoothTime = SMOOTH_TIME
			ik.Weight = if typeof(weight) == "number" then weight else 1
			ik.Parent = hum
			table.insert(controls, ik)
		end
	end

	local player = Players.LocalPlayer
	trove:Add(player.CharacterAdded:Connect(bindCharacter))
	trove:Add(player.CharacterRemoving:Connect(clearControls))
	bindCharacter(player.Character)

	trove:Add(workspace:GetAttributeChangedSignal(ENABLE_ATTR):Connect(function()
		enabled = workspace:GetAttribute(ENABLE_ATTR) ~= false
		if enabled then
			bindCharacter(player.Character)
		else
			clearControls()
		end
	end))
	trove:Add(workspace:GetAttributeChangedSignal(WEIGHT_ATTR):Connect(function()
		local w = workspace:GetAttribute(WEIGHT_ATTR)
		for _, ik in controls do
			ik.Weight = if typeof(w) == "number" then w else 1
		end
	end))

	return {
		detach = function()
			if not alive then return end
			alive = false
			clearControls()
			trove:Clean()
		end,
	}
end

return DriverGripIK
