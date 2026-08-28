--!strict
--@title: DriverGripIK
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Pins the driver's hands to the steering mesh with IKControl, so the grip tracks the bars
	continuously instead of snapping between DriverAnimator's three canned steer poses.

	OFF by default (`Kart_DriverGripIK` = true switches it on) -- the authored clips already place
	the hands, and the solved grip was not worth what it cost to look right.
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
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)

local DriverGripIK = {}

-- OFF by default: the driver clips were authored on these karts and already put the hands on the
-- bars, and a solver that has to be talked out of twisting, crossing and buzzing is worse than the
-- pose an animator placed by hand. Set the attribute true to switch it back on.
local ENABLE_ATTR = "Kart_DriverGripIK"
local WEIGHT_ATTR = "Kart_DriverGripWeight"
-- Flip if the driver's arms end up crossed on a given mesh: the bar's long axis has no
-- inherent handedness, so which end is "left" depends on how the mesh was modelled.
local SWAP_ATTR = "Kart_DriverGripSwap"
-- Damping on the solve, seconds. Rides out the animator's pose crossfades so the hands ease
-- along the bar instead of popping when a steer triplet swaps. The damping chases a WORLD-space
-- goal, though, and at speed the bar translates faster than it settles -- live-tunable so the
-- crossfade pop and the moving-kart lag can be traded off against each other in game.
local SMOOTH_TIME = 0.08
local SMOOTH_ATTR = "Kart_DriverGripSmooth"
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

-- Reach envelope. IKControl obeys an out-of-envelope goal literally, and BOTH ends of that are a
-- visible glitch: too far and it locks the arm straight and rolls the shoulder to squeeze out the
-- last stud (the twist at full lock); too near and it folds the elbow past the torso, which puts
-- the hand inside the body. So the solver is never given one -- the goal is clamped onto the arm's
-- own envelope and the hand simply stops short of the bar instead of contorting to meet it.
-- Fractions of the driver's MEASURED arm, not studs: every avatar is a different size.
-- 1.0 is the locked-straight singularity the shoulder roll comes from, and anywhere NEAR it the
-- two-bone solve is ill-conditioned: with almost no bend left, the idle clip's own breathing is
-- enough to swing the elbow's chosen direction from frame to frame, which buzzes on a target that
-- isn't moving at all. Lower = more bend = better conditioned, at the cost of the hand sitting
-- further off a far bar. Live-tunable because that trade is a look judgement per kart.
local MAX_EXTEND = 0.9
local MAX_EXTEND_ATTR = "Kart_DriverGripMaxExtend"
-- Cached at MODULE scope, not read in the bind: that bind runs per kart per frame, so on a full grid
-- this was a dozen attribute lookups a frame to learn a number a developer sets by hand.
local maxExtendPin = MAX_EXTEND
local function readMaxExtendPin()
	local v = workspace:GetAttribute(MAX_EXTEND_ATTR)
	maxExtendPin = if typeof(v) == "number" then v else MAX_EXTEND
end
readMaxExtendPin()
workspace:GetAttributeChangedSignal(MAX_EXTEND_ATTR):Connect(readMaxExtendPin)
local MIN_FOLD = 0.5
-- Eased, not cut off at the bound. A hard clamp is only C0: while a steer pose crossfades, the
-- distance hovers on the limit and the goal ping-pongs between "on the bar" and "clamped" every
-- frame, which is its own jitter. This eases over the last slice of the envelope so the goal never
-- changes direction abruptly -- the fraction of `reach` the easing occupies at each end.
local SOFT_ZONE = 0.12
-- The goal is the grip, pulled back along the arm only by however much the grip is out of the
-- envelope -- and it is that PULL-BACK that gets smoothed, not the tracking. In range the deficit is
-- zero and the hand sits exactly on the bar with no lag; out of range the hand still points at the
-- bar and only eases in and out. Smoothing the goal POSITION instead would either lag the hand off
-- the grip while steering, or let the driver's idle breathing pump the hand along its own arm.
local DEFICIT_TAU = 0.12
-- The bar has swung (WheelAnimator writes the steering joint at Camera.Value) by the time this
-- runs, so the goal is built from the pose that frame actually draws.
local GOAL_PRIORITY = Enum.RenderPriority.Camera.Value + 1
local nextBindId = 0

-- Distance eased onto [lo, hi]: identity through the middle, exponential approach at either end, and
-- the two agree in value AND slope where they meet, so nothing pops as the hand crosses in or out.
local function softClamp(d: number, lo: number, hi: number, zone: number): number
	if zone <= 0 then return math.clamp(d, lo, hi) end
	if d > hi - zone then return hi - zone * math.exp(-(d - (hi - zone)) / zone) end
	if d < lo + zone then return lo + zone * math.exp(-((lo + zone) - d) / zone) end
	return d
end

-- Every kart already ships authored LeftHandAttachment/RightHandAttachment on its steering
-- mesh -- those are the real grips and always win. `side` only places the last-resort derived
-- fallback: kart forward is -Body.RightVector, which puts the bar's +long end on the LEFT.
local ARMS = {
	{ attachment = "LeftHandAttachment", chainRoot = "LeftUpperArm", lower = "LeftLowerArm",
		hand = "LeftHand", shoulderAtt = "LeftShoulderRigAttachment", elbowAtt = "LeftElbowRigAttachment", side = 1 },
	{ attachment = "RightHandAttachment", chainRoot = "RightUpperArm", lower = "RightLowerArm",
		hand = "RightHand", shoulderAtt = "RightShoulderRigAttachment", elbowAtt = "RightElbowRigAttachment", side = -1 },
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
	local enabled = workspace:GetAttribute(ENABLE_ATTR) == true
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

	-- One goal attachment per arm, positioned each frame between the shoulder and the real grip.
	-- Parented to the BAR, and written in the bar's local space: the solve happens in the animation
	-- phase of the NEXT frame, by which time the kart has been moved again, and a goal pinned in
	-- world space is left behind by however far the kart travelled -- studs, at racing speed. Riding
	-- the bar means the goal arrives at the solver already carried along by the kart and the steer.
	local function makeGoal(name: string): Attachment
		local a = Instance.new("Attachment")
		a.Name = name .. "Goal"
		a.Parent = grip
		trove:Add(a)
		return a
	end

	-- The driver's arm, measured off the rig in front of us rather than assumed: shoulder->elbow and
	-- elbow->hand are rigid, so one read at bind time holds for every pose. Attachment-based because
	-- it has to work on both rig flavours (modern avatars carry no Motor6Ds at all).
	local function armLength(char: Model, arm): number?
		local upper = char:FindFirstChild(arm.chainRoot) :: BasePart?
		local lower = char:FindFirstChild(arm.lower) :: BasePart?
		local hand = char:FindFirstChild(arm.hand) :: BasePart?
		if not (upper and lower and hand) then return nil end
		local shoulderAtt = upper:FindFirstChild(arm.shoulderAtt) :: Attachment?
		local elbowAtt = lower:FindFirstChild(arm.elbowAtt) :: Attachment?
		if not (shoulderAtt and elbowAtt) then return nil end
		return (shoulderAtt.WorldPosition - elbowAtt.WorldPosition).Magnitude
			+ (elbowAtt.WorldPosition - hand.Position).Magnitude
	end

	-- The shoulder itself, for the same reason: it is the centre of the envelope.
	local function shoulderOf(char: Model, arm): Attachment?
		local upper = char:FindFirstChild(arm.chainRoot) :: BasePart?
		return upper and upper:FindFirstChild(arm.shoulderAtt) :: Attachment?
	end

	-- [{goal, grip, shoulder, reach}] for the arms currently solved; rebuilt per character.
	local solved: { { goal: Attachment, grip: Attachment, shoulder: Attachment, reach: number, deficit: number } } = {}

	local function clearControls()
		for _, ik in controls do
			ik:Destroy()
		end
		table.clear(controls)
		-- The goals are rebuilt per character; without this a respawn leaves its set on the Body.
		for _, s in solved do
			s.goal:Destroy()
		end
		table.clear(solved)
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
			local shoulder = shoulderOf(char, arm)
			local reach = armLength(char, arm)
			-- Clamped goal when the arm can be measured; the bar itself when it can't, which is the
			-- old behaviour and still better than no grip at all.
			local goal = if shoulder and reach then makeGoal(arm.attachment) else nil
			ik.Target = goal or gripAtt
			ik.Pole = resolvePole(arm.attachment .. "Pole", gripAtt)
			local smooth = workspace:GetAttribute(SMOOTH_ATTR)
			ik.SmoothTime = if typeof(smooth) == "number" then smooth else SMOOTH_TIME
			ik.Weight = if typeof(weight) == "number" then weight else 1
			ik.Parent = hum
			table.insert(controls, ik)
			if goal and shoulder and reach then
				goal.WorldCFrame = gripAtt.WorldCFrame
				table.insert(solved, { goal = goal, grip = gripAtt, shoulder = shoulder, reach = reach, deficit = 0 })
			end
		end
	end

	nextBindId += 1
	trove:BindToRenderStep("KartDriverGrip_" .. nextBindId, GOAL_PRIORITY, function(dt: number)
		if not alive or not enabled then return end
		local maxExtend = maxExtendPin
		local alpha = 1 - math.exp(-math.min(dt, 0.1) / DEFICIT_TAU)
		for _, s in solved do
			if not (s.goal.Parent and s.grip.Parent and s.shoulder.Parent) then continue end
			local gripPos = s.grip.WorldPosition
			local toGrip = gripPos - s.shoulder.WorldPosition
			local d = toGrip.Magnitude
			if d < 1e-3 then continue end
			local reachable = softClamp(d, s.reach * MIN_FOLD, s.reach * maxExtend, s.reach * SOFT_ZONE)
			s.deficit += (d - reachable - s.deficit) * alpha
			-- Keep the grip's ROTATION: the wrist still reads as holding the bar even on the frames
			-- where the hand is held short of it. Written bar-local, so the goal travels with the kart
			-- between now and the solve.
			local world = CFrame.new(gripPos - toGrip / d * s.deficit) * s.grip.WorldCFrame.Rotation
			-- Against the bar PART, not the grip attachment: an Attachment's .CFrame is its offset
			-- inside its parent, so using it here transforms by the wrong matrix -- and since the two
			-- grips sit on opposite ends of the bar, the error mirrors and the hands trade sides.
			s.goal.CFrame = grip.CFrame:ToObjectSpace(world)
		end
	end)

	local player = Players.LocalPlayer
	-- Whichever body is actually in the seat: the real character, or the rig this client drew for it
	-- under Kart_LocalRiders. Both carry the same joints the IK controls hang off.
	local BotRider = Import("BotRiderController")
	local function driverModel(): Model?
		return BotRider.rigFor(kartModel) or player.Character
	end
	local function rebind()
		bindCharacter(driverModel())
	end
	trove:Add(player.CharacterAdded:Connect(rebind))
	trove:Add(player.CharacterRemoving:Connect(function()
		if BotRider.rigFor(kartModel) then return end
		clearControls()
	end))
	trove:Add(BotRider.rigChanged:Connect(function(kart: Model)
		if kart == kartModel then rebind() end
	end))
	rebind()

	trove:Add(workspace:GetAttributeChangedSignal(ENABLE_ATTR):Connect(function()
		enabled = workspace:GetAttribute(ENABLE_ATTR) == true
		if enabled then
			rebind()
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
	trove:Add(workspace:GetAttributeChangedSignal(SMOOTH_ATTR):Connect(function()
		local s = workspace:GetAttribute(SMOOTH_ATTR)
		for _, ik in controls do
			ik.SmoothTime = if typeof(s) == "number" then s else SMOOTH_TIME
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
