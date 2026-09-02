--!strict
--@title: ThrusterAnimator
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 07/19/26
--[[@description:
	Cosmetic pod motion for hover karts (Motor6D_Thruster* instead of wheels), run
	locally. Same contract as WheelAnimator -- writes Motor6D.Transform, nothing
	replicates -- but pods vector, rake and float instead of spinning and planting.

	Thruster joints are authored with an identity C0 rotation, so the joint frame is
	the Body frame: kart forward is local -X, lateral is Z, up is Y.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local Utilities = Shared:WaitForChild("Utilities")
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local getLocalFocusPosition = Import("RemoteKartView_FocusPosition")
local BotRiderController = Import("BotRiderController")

local ThrusterAnimator = {}

local nextBindId = 0

local JOINT_PREFIX = "Motor6D_Thruster"
local PART_PREFIX = "Thruster"

local PEAK_STEER_RAD = math.rad(30)
local STEER_SMOOTH_TAU = 0.05
local SLIDE_BIAS_TAU = 0.15
local SLIDE_BIAS_GAIN = 0.5

-- Thrust vectoring: the front pods swing further than a steered wheel would (a gimbal
-- has no contact patch to limit it) and the rears vector the opposite way, which is how
-- a real four-nozzle craft yaws. Live-tunable in Studio, no re-sync.
local VECTOR_GAIN = 1.6
local REAR_VECTOR_SHARE = -0.35
local VECTOR_GAIN_ATTR = "Kart_ThrusterVectorGain"

-- Rake = pitch about the lateral axis, driven by longitudinal acceleration: pods tip so
-- their exhaust points back under power and swivel forward to retro-brake. This is the
-- channel that replaces wheel spin as the "engine is working" read.
local RAKE_PER_ACCEL = 0.0032
local RAKE_MAX = math.rad(22)
local RAKE_SIGN = -1
local RAKE_SIGN_ATTR = "Kart_ThrusterRakeSign"
local ACCEL_TAU = 0.12
local BOOST_RAKE = math.rad(14)
local BOOST_RAKE_TAU = 0.09

local BANK_GAIN = 0.55
local BANK_TAU = 0.1

-- Hover: same ground raycast as wheel suspension, but the target holds a CLEARANCE gap
-- under the pod instead of planting a contact patch, and eases far slower so the kart
-- floats over ripples the wheels would have tracked.
local HOVER_ENABLED = true
local HOVER_DISABLE_ATTR = "Kart_NoThrusterHover"
-- Gap held under the pod mesh. Small: the pods are authored sitting where they should look
-- at rest, so hover only trims around that -- too much clearance jacks them up into the body.
-- Tune live in Studio via the attribute (raise to float higher, drop toward 0 to sit lower).
local HOVER_CLEARANCE = 0.2
local HOVER_CLEARANCE_ATTR = "Kart_ThrusterClearance"
local HOVER_TAU = 0.16
-- Rise is capped far tighter than drop: a pod hanging low over a dip reads fine, a pod
-- climbing into the chassis does not.
local HOVER_MAX_RISE = 0.5
local HOVER_MAX_DROP = 1.3
local HOVER_PROBE_UP = 2.0
local HOVER_DEADBAND = 0.05
local HOVER_MAX_RATE = 12.0
local HOVER_SAMPLE_INTERVAL = 1 / 30
local HOVER_LOD_DIST = 220
local HOVER_LOD_CHECK_INTERVAL = 0.2

-- Idle float + speed buzz, applied AFTER the hover spring so the smoothing can't eat
-- them. Phase is offset per pod so the four never pulse in lockstep.
local BOB_FREQ = 2.3
local BOB_AMP = 0.09
local BUZZ_FREQ = 27
local BUZZ_AMP = 0.022
local BUZZ_REF_SPEED = 90

-- Airborne: nothing to push against, so the pods droop and splay outward.
local AIR_DROOP = 0.55
local AIR_SPLAY = math.rad(7)
local AIR_TAU = 0.18

-- Held-rev burnout: the rears kick down and buzz hard, mirroring the wheel karts' spin-up.
local REV_KICK = math.rad(17)
local REV_BUZZ_GAIN = 3.0
local REV_FLOOR = 0.12

local STEER_WHEEL_RATIO = 4.0
local STEER_WHEEL_MAX = math.rad(150)
local STEER_WHEEL_SIGN = -1

export type Handle = {
	detach: () -> (),
}

type Pod = {
	joint: Motor6D,
	c0: CFrame,
	front: boolean,
	side: number,
	phase: number,
	part: BasePart?,
	-- Half the pod's vertical extent, so the hover gap sits under the mesh whatever its size.
	halfHeight: number,
	restInBody: CFrame,
	travel: number,
	targetTravel: number,
}

-- Any kart whose Body carries Motor6D_Thruster* joints animates as a hover kart. Suffix
-- names the corner: F/B (or R) for front/back, L/R for the side.
function ThrusterAnimator.hasThrusters(body: Instance): boolean
	for _, c in body:GetChildren() do
		if c:IsA("Motor6D") and string.sub(c.Name, 1, #JOINT_PREFIX) == JOINT_PREFIX then
			return true
		end
	end
	return false
end

function ThrusterAnimator.attach(
	kartModel: Model,
	state: Types.KartState,
	getInput: () -> Types.Input?,
	stats: KartConfigs.Stats
): Handle
	local noop: Handle = { detach = function() end }

	local body = kartModel:WaitForChild("Body", 5) :: BasePart?
	if not body then
		warn("[ThrusterAnimator] Body did not replicate in time; pod motion off")
		return noop
	end

	local pods: { Pod } = {}
	for _, c in body:GetChildren() do
		if not (c:IsA("Motor6D") and string.sub(c.Name, 1, #JOINT_PREFIX) == JOINT_PREFIX) then
			continue
		end
		local suffix = string.sub(c.Name, #JOINT_PREFIX + 1)
		local part = kartModel:FindFirstChild(PART_PREFIX .. suffix) :: BasePart?
		local lateral = string.sub(suffix, 2, 2)
		table.insert(pods, {
			joint = c,
			c0 = c.C0,
			front = string.sub(suffix, 1, 1) == "F",
			side = if lateral == "L" then 1 else -1,
			phase = #pods * (math.pi * 0.5),
			part = part,
			halfHeight = if part then part.Size.Y * 0.5 else 0.5,
			restInBody = if part then body.CFrame:ToObjectSpace(part.CFrame) else CFrame.identity,
			travel = 0,
			targetTravel = 0,
		})
	end
	if #pods == 0 then
		return noop
	end

	-- Same exclusions as wheel suspension: this kart, every character (a seated driver's
	-- animated limbs sit at pod height) and every other kart, leaving only the map.
	local hoverParams = RaycastParams.new()
	hoverParams.FilterType = Enum.RaycastFilterType.Exclude
	hoverParams.IgnoreWater = true
	local function rebuildFilter()
		local exclude: { Instance } = { kartModel }
		for _, plr in Players:GetPlayers() do
			if plr.Character then
				table.insert(exclude, plr.Character)
			end
		end
		for _, kart in MatchScene.eachKart() do
			table.insert(exclude, kart)
		end
		-- The drawn riders are not Characters (Kart_LocalRiders), so the loop above misses them.
		local riders = BotRiderController.ridersFolder()
		if riders then
			table.insert(exclude, riders)
		end
		hoverParams.FilterDescendantsInstances = exclude
	end
	rebuildFilter()

	local steerWheelJoint = body:FindFirstChild("Motor6D_SteeringWheel") :: Motor6D?
	local steerWheelAxis = Vector3.xAxis
	if steerWheelJoint then
		local a = steerWheelJoint:GetAttribute("SpinAxis")
		steerWheelAxis = if a == "Y" then Vector3.yAxis elseif a == "Z" then Vector3.zAxis else Vector3.xAxis
	end

	local attachScale = kartModel:GetScale()

	local steerAngle = 0
	local slideBias = 0
	local smoothSpeed = 0
	local smoothAccel = 0
	local boostRake = 0
	local bank = 0
	local airBlend = 0
	local lastHoverSampleAt = 0
	local hoverPhase = 0
	local lastLodCheckAt = 0
	local hoverLodOn = true
	local hoverDisabled = false
	local hoverClearance = HOVER_CLEARANCE
	local vectorGain = VECTOR_GAIN
	local rakeSign = RAKE_SIGN
	local alive = true
	local parented = kartModel.Parent ~= nil
	nextBindId += 1
	local trove = ModuleUtils.Trove.new()
	trove:Connect(kartModel.AncestryChanged, function()
		parented = kartModel.Parent ~= nil
	end)
	trove:Connect(Players.PlayerAdded, function(plr)
		trove:Connect(plr.CharacterAdded, rebuildFilter)
		rebuildFilter()
	end)
	for _, plr in Players:GetPlayers() do
		trove:Connect(plr.CharacterAdded, rebuildFilter)
	end
	trove:Add(MatchScene.observeKarts(rebuildFilter, rebuildFilter))

	trove:BindToRenderStep("KartThrusterStep_" .. nextBindId, Enum.RenderPriority.Camera.Value, function(dt)
		if not alive or not parented then return end
		local input = getInput()
		if not input then return end

		local rawSteer = math.clamp(input.steer, -1, 1)
		local biasTarget = 0
		if state.drift then
			local slip = MathUtil.shortestArcDelta(state.yaw, state.velDirAngle)
			biasTarget = math.clamp(slip / stats.DriftMaxSlipAngle, -1, 1)
		end
		slideBias += (biasTarget - slideBias) * MathUtil.expAlpha(dt, SLIDE_BIAS_TAU)
		local steerTarget = math.clamp(rawSteer + slideBias * SLIDE_BIAS_GAIN, -1, 1) * PEAK_STEER_RAD
		steerAngle += (steerTarget - steerAngle) * MathUtil.expAlpha(dt, STEER_SMOOTH_TAU)

		local bodyCF = body.CFrame

		-- Rake tracks acceleration, so it needs d(speed)/dt rather than speed. Airborne the
		-- sim stops updating state.velocity, so fall back to the air momentum like the wheels do.
		local rawSpeed: number
		if state.onGround then
			rawSpeed = state.velocity or 0
		else
			local av = state.airHorizontalVel
			if av then
				local mag = math.sqrt(av.X * av.X + av.Z * av.Z)
				local fwd = MathUtil.forwardFromYaw(state.yaw)
				rawSpeed = if (av.X * fwd.X + av.Z * fwd.Z) < 0 then -mag else mag
			else
				rawSpeed = state.velocity or 0
			end
		end
		local prevSpeed = smoothSpeed
		smoothSpeed += (rawSpeed - smoothSpeed) * MathUtil.expAlpha(dt, ACCEL_TAU)
		local instAccel = if dt > 1e-5 then (smoothSpeed - prevSpeed) / dt else 0
		smoothAccel += (instAccel - smoothAccel) * MathUtil.expAlpha(dt, ACCEL_TAU)

		local boostTarget = if (state.boostTimer or 0) > 0 then BOOST_RAKE else 0
		boostRake += (boostTarget - boostRake) * MathUtil.expAlpha(dt, BOOST_RAKE_TAU)

		local bankTarget = -steerAngle * BANK_GAIN
		bank += (bankTarget - bank) * MathUtil.expAlpha(dt, BANK_TAU)

		airBlend += ((if state.onGround then 0 else 1) - airBlend) * MathUtil.expAlpha(dt, AIR_TAU)

		local now = os.clock()
		if now - lastLodCheckAt >= HOVER_LOD_CHECK_INTERVAL then
			lastLodCheckAt = now
			local focus = getLocalFocusPosition()
			hoverLodOn = focus ~= nil and (state.position - focus).Magnitude <= HOVER_LOD_DIST
			hoverDisabled = workspace:GetAttribute(HOVER_DISABLE_ATTR) == true
			local c = workspace:GetAttribute(HOVER_CLEARANCE_ATTR)
			hoverClearance = if typeof(c) == "number" then c else HOVER_CLEARANCE
			local g = workspace:GetAttribute(VECTOR_GAIN_ATTR)
			vectorGain = if typeof(g) == "number" then g else VECTOR_GAIN
			local s = workspace:GetAttribute(RAKE_SIGN_ATTR)
			rakeSign = if typeof(s) == "number" then s else RAKE_SIGN
		end
		local hoverOn = HOVER_ENABLED and hoverLodOn and not hoverDisabled
		local doSample = hoverOn and (now - lastHoverSampleAt >= HOVER_SAMPLE_INTERVAL)
		local sampleFront = doSample and hoverPhase == 0
		local sampleBack = doSample and hoverPhase == 1
		if doSample then
			lastHoverSampleAt = now
			hoverPhase = 1 - hoverPhase
		end
		local sScale = kartModel:GetScale() / attachScale

		local rake = math.clamp(smoothAccel * RAKE_PER_ACCEL, -RAKE_MAX, RAKE_MAX) * rakeSign
			+ boostRake * rakeSign
		local frontYaw = -steerAngle * vectorGain
		local backYaw = -steerAngle * vectorGain * REAR_VECTOR_SHARE
		local speedFrac = math.clamp(math.abs(smoothSpeed) / BUZZ_REF_SPEED, 0, 1)
		local revCharge = if state.revActive then REV_FLOOR + (1 - REV_FLOOR) * (state.revCharge or 0) else 0

		for i, p in pods do
			local yaw = if p.front then frontYaw else backYaw
			yaw += airBlend * AIR_SPLAY * p.side * (if p.front then 1 else -1)

			local podRake = rake
			local buzzGain = speedFrac
			if revCharge > 0 and not p.front then
				podRake += REV_KICK * revCharge * rakeSign
				buzzGain = math.max(buzzGain, revCharge * REV_BUZZ_GAIN)
			end

			local sampleThis = if p.front then sampleFront else sampleBack
			if not hoverOn then
				p.targetTravel = 0
			elseif sampleThis and p.part then
				local restPos = (bodyCF * CFrame.new(p.restInBody.Position * sScale)).Position
				local gap = (p.halfHeight + hoverClearance) * sScale
				local maxDrop = HOVER_MAX_DROP * sScale
				local maxRise = HOVER_MAX_RISE * sScale
				local origin = Vector3.new(restPos.X, restPos.Y + HOVER_PROBE_UP * sScale, restPos.Z)
				local len = HOVER_PROBE_UP * sScale + maxDrop + gap + 2
				local hit = workspace:Raycast(origin, Vector3.new(0, -len, 0), hoverParams)
				-- Anchored-only, same as wheel suspension: moving geometry under the pod would
				-- otherwise shake the hover every frame.
				if hit and hit.Instance.Anchored then
					p.targetTravel = math.clamp((hit.Position.Y + gap) - restPos.Y, -maxDrop, maxRise)
				end
			end
			local target = p.targetTravel - airBlend * AIR_DROOP * sScale
			if math.abs(target - p.travel) > HOVER_DEADBAND * sScale then
				local step = (target - p.travel) * MathUtil.expAlpha(dt, HOVER_TAU)
				local maxStep = HOVER_MAX_RATE * sScale * dt
				p.travel += math.clamp(step, -maxStep, maxStep)
			end

			local wobble = math.sin(now * BOB_FREQ + p.phase) * BOB_AMP
				+ math.sin(now * BUZZ_FREQ + p.phase * 2) * BUZZ_AMP * buzzGain
			local lift = p.travel + wobble * sScale

			local rot = CFrame.Angles(0, yaw, 0)
				* CFrame.Angles(0, 0, podRake)
				* CFrame.Angles(bank, 0, 0)
			if math.abs(lift) > 1e-4 then
				local base = bodyCF * p.c0
				local localShift = base:VectorToObjectSpace(Vector3.new(0, lift, 0))
				p.joint.Transform = CFrame.new(localShift) * rot
			else
				p.joint.Transform = rot
			end
		end

		if steerWheelJoint then
			local ang = math.clamp(steerAngle * STEER_WHEEL_RATIO, -STEER_WHEEL_MAX, STEER_WHEEL_MAX)
				* STEER_WHEEL_SIGN
			steerWheelJoint.Transform = CFrame.fromAxisAngle(steerWheelAxis, ang)
		end
	end)

	return {
		detach = function()
			if not alive then return end
			alive = false
			trove:Clean()
		end,
	}
end

return ThrusterAnimator
