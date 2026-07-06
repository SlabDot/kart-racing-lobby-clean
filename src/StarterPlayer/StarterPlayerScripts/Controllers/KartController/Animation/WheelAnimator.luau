--!strict
--@title: WheelAnimator
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Cosmetic wheel motion for one kart, run locally. Writes Motor6D.Transform on the
	four wheel joints from live state; nothing replicates.

	Mesh axis convention: axle is the wheel's local Z, steer axis is local Y -- front
	joints take a yaw then roll, rear joints take only roll.
]]

local RunService = game:GetService("RunService")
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

local WheelAnimator = {}

-- Unique RenderStep bind name per attached kart.
local nextBindId = 0

local LOG_WHEELS = false

local PEAK_STEER_RAD = math.rad(30)
-- In-cockpit steering wheel (the mesh the driver's hands grip): driven off the same
-- smoothed steer as the road wheels but turned harder so it reads like a real wheel.
-- RATIO/SIGN are live-tunable in Studio via the workspace attributes below (no re-sync):
-- bump "Kart_SteerWheelRatio" to turn it more; flip "Kart_SteerWheelSign" to -1/1 if it
-- spins the wrong way for a given mesh.
local STEER_WHEEL_RATIO = 4.0
local STEER_WHEEL_MAX = math.rad(150)
local STEER_WHEEL_SIGN = -1
local STEER_WHEEL_RATIO_ATTR = "Kart_SteerWheelRatio"
local STEER_WHEEL_SIGN_ATTR = "Kart_SteerWheelSign"
local REAR_STEER_SHARE = 0.3
local STEER_SMOOTH_TAU = 0.05
-- Wheel-spin speed smoothing: rides out a single interp-stalled frame (no body delta
-- between sim ticks) so the spin never momentarily freezes, and reads like coasting.
local ROLL_SPEED_TAU = 0.08
local SLIDE_BIAS_TAU = 0.15
local SLIDE_BIAS_GAIN = 0.5
local REV_SPIN_RATE = 48 -- rad/s for the stationary rear-wheel burnout
local REV_SPIN_FLOOR = 0.12 -- intensity at zero charge
local FULL_TURN = math.pi * 2

-- Per-wheel cosmetic suspension: each wheel raycasts to the ground from its rest
-- position and the joint is offset vertically so the tyre stays planted while the
-- chassis bobs (render suspension) or tilts (ChassisTilt). Without it the wheels ride
-- rigidly with the body and lift off the road. Cosmetic + local, like the rest of this
-- module. Disable live in Studio via the workspace attribute.
local SUSP_ENABLED = true
local SUSP_DISABLE_ATTR = "Kart_NoWheelSuspension"
local SUSP_TAU = 0.08            -- per-wheel travel smoothing
-- Travel range. The chassis spring now low-passes its target (Kart_SuspGroundTau), so on a bump
-- the body stays put and the WHEEL takes up the whole gap — it needs enough travel to reach the
-- real ground, or it clamps and the tyre floats/clips. Compress (bump) > droop, like a real car.
local SUSP_MAX_COMPRESS = 1.2    -- studs the wheel may rise toward the body
local SUSP_MAX_DROOP = 1.0       -- studs the wheel may hang below rest
local SUSP_PROBE_UP = 2.0        -- ray start above rest
-- Hold travel when the target moves less than this: the ground ray jitters a few
-- hundredths on tessellated/seamed parts, which the smoothing alone would chase into a
-- visible wheel buzz. Ignoring sub-deadband changes kills the vibration.
local SUSP_DEADBAND = 0.05
-- Hard cap on how fast a wheel may move (studs/sec), so one bad ray (a spike, a part
-- popping in) can never snap the wheel -- it eases at most this fast.
local SUSP_MAX_RATE = 14.0

export type Handle = {
	detach: () -> (),
}

type Wheel = {
	joint: Motor6D,
	front: boolean,
	roll: number,
	-- Suspension: wheel part, its radius, and its rest CFrame relative to Body (so
	-- the no-suspension world position is bodyCF * restInBody each frame).
	part: BasePart?,
	radius: number,
	restInBody: CFrame,
	travel: number,
}

-- Joint name + matching wheel part name + is it a front (steering) wheel.
local WHEEL_JOINTS = {
	{ name = "Motor6D_WheelFL", part = "WheelFL", front = true },
	{ name = "Motor6D_WheelFR", part = "WheelFR", front = true },
	{ name = "Motor6D_WheelRL", part = "WheelRL", front = false },
	{ name = "Motor6D_WheelRR", part = "WheelRR", front = false },
}

local function clampTurn(a: number): number
	return a - math.floor(a / FULL_TURN) * FULL_TURN
end

function WheelAnimator.attach(
	kartModel: Model,
	state: Types.KartState,
	getInput: () -> Types.Input?,
	stats: KartConfigs.Stats
): Handle
	local noop: Handle = { detach = function() end }

	-- Spectators may see the model before Body/joints replicate; wait, don't FindFirstChild.
	local body = kartModel:WaitForChild("Body", 5) :: BasePart?
	if not body then
		warn("[WheelAnimator] Body did not replicate in time; wheel motion off")
		return noop
	end

	-- Radius drives the roll rate; fall back to 1 stud if the reference wheel is missing.
	-- FindFirstChild (not WaitForChild): Body already replicated above, so blocking here
	-- just stalls the kart for seconds when a model has no wheels.
	local refWheel = kartModel:FindFirstChild("WheelFL") :: BasePart?
	local radius = if refWheel then refWheel.Size.X / 2 else 1.0
	if not refWheel then
		warn("[WheelAnimator] WheelFL missing; roll rate defaulting to radius 1.0")
	end

	local wheels: { Wheel } = {}
	for _, def in WHEEL_JOINTS do
		local joint = body:FindFirstChild(def.name) :: Motor6D?
		if joint then
			local part = kartModel:FindFirstChild(def.part) :: BasePart?
			-- Rest offset captured now (before we write any Transform), so bodyCF *
			-- restInBody reconstructs the wheel's no-suspension world pose each frame.
			local restInBody = if part then body.CFrame:ToObjectSpace(part.CFrame) else CFrame.identity
			local wheelRadius = if part then part.Size.X / 2 else radius
			table.insert(wheels, {
				joint = joint,
				front = def.front,
				roll = 0,
				part = part,
				radius = wheelRadius,
				restInBody = restInBody,
				travel = 0,
			})
		else
			warn(string.format("[WheelAnimator] %s missing under Body; that wheel stays still", def.name))
		end
	end
	if #wheels == 0 then
		return noop
	end

	-- Ground probe for wheel suspension. Exclude this kart AND every player character
	-- (the seated driver's legs sit at wheel height and animate each frame, which the
	-- ray would otherwise hit and shake the wheels) AND every other kart, so only the
	-- map is left to land on. Rebuilt when characters/karts come and go.
	local suspParams = RaycastParams.new()
	suspParams.FilterType = Enum.RaycastFilterType.Exclude
	suspParams.IgnoreWater = true
	local function rebuildSuspFilter()
		local exclude: { Instance } = { kartModel }
		for _, plr in Players:GetPlayers() do
			if plr.Character then
				table.insert(exclude, plr.Character)
			end
		end
		for _, kart in MatchScene.eachKart() do
			table.insert(exclude, kart)
		end
		suspParams.FilterDescendantsInstances = exclude
	end
	rebuildSuspFilter()

	-- Optional in-cockpit steering wheel joint (Body -> SteeringWheel). Some karts
	-- (e.g. Kart8) have no cockpit wheel; it just stays nil and is skipped.
	local steerWheelJoint = body:FindFirstChild("Motor6D_SteeringWheel") :: Motor6D?
	local steerWheelAxis = Vector3.xAxis
	if steerWheelJoint then
		local a = steerWheelJoint:GetAttribute("SpinAxis")
		steerWheelAxis = if a == "Y" then Vector3.yAxis elseif a == "Z" then Vector3.zAxis else Vector3.xAxis
	end

	-- restInBody/radius are captured at THIS scale; a scale ability (Mini/Giant) shrinks
	-- or grows the model live, so every suspension distance is divided/multiplied by how
	-- far the current scale has drifted from attach. Without it a mini kart's suspension
	-- used the full-size rest+radius, mis-planted the tyres and jacked the wheels up ~0.6
	-- studs — the body looked sunk.
	local attachScale = kartModel:GetScale()

	local steerAngle = 0
	local slideBias = 0
	local prevSteerLogged = 0
	local smoothRollSpeed = 0
	local alive = true
	nextBindId += 1
	local bindName = "KartWheelStep_" .. nextBindId
	local trove = ModuleUtils.Trove.new()

	-- Keep the suspension ray's exclude list fresh as drivers spawn/despawn and karts
	-- join/leave, so a newly-seated driver's limbs never start shaking the wheels.
	trove:Connect(Players.PlayerAdded, function(plr)
		trove:Connect(plr.CharacterAdded, rebuildSuspFilter)
		rebuildSuspFilter()
	end)
	for _, plr in Players:GetPlayers() do
		trove:Connect(plr.CharacterAdded, rebuildSuspFilter)
	end
	trove:Add(MatchScene.observeKarts(rebuildSuspFilter, rebuildSuspFilter))

	-- RenderStep (after the pose bind at Camera-2 and ChassisTilt at Camera-1) so the
	-- wheels are computed against the SAME final body pose they render with. On Heartbeat
	-- they ran a frame out of phase with the body, which is what made them vibrate.
	trove:BindToRenderStep(bindName, Enum.RenderPriority.Camera.Value, function(dt)
		if not alive or not kartModel.Parent then return end
		local input = getInput()
		if not input then return end

		-- Steer target: drift slide-bias eases toward normalized slide depth, nudging raw steer.
		local rawSteer = math.clamp(input.steer, -1, 1)
		local biasTarget = 0
		if state.drift then
			local slip = MathUtil.shortestArcDelta(state.yaw, state.velDirAngle)
			biasTarget = math.clamp(slip / stats.DriftMaxSlipAngle, -1, 1)
		end
		slideBias += (biasTarget - slideBias) * MathUtil.expAlpha(dt, SLIDE_BIAS_TAU)
		local steerTarget = math.clamp(rawSteer + slideBias * SLIDE_BIAS_GAIN, -1, 1) * PEAK_STEER_RAD
		steerAngle += (steerTarget - steerAngle) * MathUtil.expAlpha(dt, STEER_SMOOTH_TAU)

		if LOG_WHEELS then
			print(string.format("[WHEEL] in=%.4f target=%.4f cur=%.4f d=%.4f",
				rawSteer, steerTarget, steerAngle, steerAngle - prevSteerLogged))
			prevSteerLogged = steerAngle
		end

		local bodyCF = body.CFrame
		-- Wheel spin from the SIM speed, NOT the rendered position delta. The interpolated
		-- body can sit still for a frame between sim ticks, which made the spin go-stop-go
		-- even cruising straight. state.velocity is the clean per-tick travel speed (full
		-- during a drift, responds to throttle); in the air it isn't updated, so fall back
		-- to airHorizontalVel. Lightly smoothed across the ground<->air handoff.
		local rollSpeed: number
		if state.onGround then
			rollSpeed = state.velocity or 0
		else
			local av = state.airHorizontalVel
			if av then
				local mag = math.sqrt(av.X * av.X + av.Z * av.Z)
				local fwd = MathUtil.forwardFromYaw(state.yaw)
				rollSpeed = if (av.X * fwd.X + av.Z * fwd.Z) < 0 then -mag else mag
			else
				rollSpeed = state.velocity or 0
			end
		end
		smoothRollSpeed += (rollSpeed - smoothRollSpeed) * MathUtil.expAlpha(dt, ROLL_SPEED_TAU)
		local rollRate = smoothRollSpeed / radius
		local frontYaw = -steerAngle
		local rearYaw = -steerAngle * REAR_STEER_SHARE

		local suspOn = SUSP_ENABLED and workspace:GetAttribute(SUSP_DISABLE_ATTR) ~= true
		-- How far the model has scaled since attach (Mini/Giant). All suspension distances
		-- below are in attach-scale studs, so scale them to match the live geometry.
		local sScale = kartModel:GetScale() / attachScale

		for _, w in wheels do
			-- During a held rev the rear wheels burn out in place (fronts stay locked).
			local rate = rollRate
			if state.revActive and not w.front then
				local charge = state.revCharge or 0
				rate = REV_SPIN_RATE * (REV_SPIN_FLOOR + (1 - REV_SPIN_FLOOR) * charge)
			end
			w.roll = clampTurn(w.roll + rate * dt)
			local yaw = if w.front then frontYaw else rearYaw

			-- Suspension travel: where the wheel sits vs its rigid rest position. Raycast
			-- straight down from just above the rest point; plant the tyre on the hit
			-- (center = ground + radius). No hit (airborne) -> hang to full droop.
			-- Default: hold current travel. Only a clean static-ground hit moves it, so
			-- airborne / over-a-gap / only-dynamic-stuff never yanks the wheel.
			local targetTravel = if suspOn then w.travel else 0
			if suspOn and w.part then
				-- rest offset + radius were captured at attach scale; bring them to live scale.
				local restPos = (bodyCF * CFrame.new(w.restInBody.Position * sScale)).Position
				local radius = w.radius * sScale
				local maxDroop = SUSP_MAX_DROOP * sScale
				local maxCompress = SUSP_MAX_COMPRESS * sScale
				local origin = Vector3.new(restPos.X, restPos.Y + SUSP_PROBE_UP * sScale, restPos.Z)
				local len = SUSP_PROBE_UP * sScale + maxDroop + radius + 2
				local hit = workspace:Raycast(origin, Vector3.new(0, -len, 0), suspParams)
				-- Plant ONLY on anchored (static map) geometry. This rejects the seated
				-- driver's limbs, other karts and debris even if the filter misses them --
				-- those move every frame and were the source of the wheel vibration.
				if hit and hit.Instance.Anchored then
					targetTravel = math.clamp((hit.Position.Y + radius) - restPos.Y, -maxDroop, maxCompress)
				end
			end
			if math.abs(targetTravel - w.travel) > SUSP_DEADBAND * sScale then
				local step = (targetTravel - w.travel) * MathUtil.expAlpha(dt, SUSP_TAU)
				local maxStep = SUSP_MAX_RATE * sScale * dt
				w.travel += math.clamp(step, -maxStep, maxStep)
			end

			-- Vertical-world offset expressed in the joint's C0 frame, so it survives the
			-- body's tilt/yaw. Prepended to the existing steer + roll rotation.
			local base = bodyCF * w.joint.C0
			local localShift = base:VectorToObjectSpace(Vector3.new(0, w.travel, 0))
			w.joint.Transform = CFrame.new(localShift) * CFrame.Angles(0, yaw, 0) * CFrame.Angles(0, 0, w.roll)
		end

		-- In-cockpit steering wheel: spin about its disc normal by the steer angle,
		-- amplified so it reads like a real wheel. Mirrors the driver's hand turn (same
		-- steerAngle the body/road wheels use). Ratio/sign are live-tunable via attrs.
		if steerWheelJoint and steerWheelJoint.Parent then
			local ratio = workspace:GetAttribute(STEER_WHEEL_RATIO_ATTR)
			ratio = if typeof(ratio) == "number" then ratio else STEER_WHEEL_RATIO
			local sign = workspace:GetAttribute(STEER_WHEEL_SIGN_ATTR)
			sign = if typeof(sign) == "number" then sign else STEER_WHEEL_SIGN
			local ang = math.clamp(steerAngle * ratio, -STEER_WHEEL_MAX, STEER_WHEEL_MAX) * sign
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

return WheelAnimator
