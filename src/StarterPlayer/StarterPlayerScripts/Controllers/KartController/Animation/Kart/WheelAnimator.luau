--!strict
--@title: WheelAnimator
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Cosmetic wheel motion for one kart, run locally. Writes Motor6D.Transform on every
	Motor6D_Wheel<F|M|R><L|R> joint under Body from live state; nothing replicates.

	Mesh axis convention: axle is the wheel's local Z, steer axis is local Y -- front
	joints take a yaw then roll, rear joints a reduced yaw, middle joints only roll.

	Karts with thruster pods instead of wheels are handed to ThrusterAnimator; a turreted
	kart additionally gets TurretAnimator on top of its wheels.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local Utilities = Shared:WaitForChild("Utilities")
local KartController = script:FindFirstAncestor("KartController")

local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local getLocalFocusPosition = Import("RemoteKartView_FocusPosition")
local BotRiderController = Import("BotRiderController")
local Log = Import("Scripts/Log")
local ThrusterAnimator = require(script.Parent.ThrusterAnimator)
local TurretAnimator = require(script.Parent.TurretAnimator)
local SteeringMesh = require(KartController.Animation.Driver.SteeringMesh)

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
-- Handlebars (ATV/bike) are not a disc: they pivot about the steering column rather than a
-- disc normal, and turn well under the front wheels rather than multiplying them. Driven as a
-- wheel they barrel-roll about their own length. SteeringMesh decides which one a model is.
-- Live-tunable like the wheel ratio above: "Kart_HandlebarRatio" / "Kart_HandlebarMaxDeg".
--
-- The ceiling here is the DRIVER's arms, not taste: the ATV's hand attachments sit 5.23 studs
-- apart, so yawing the bar swings the outer grip away from its shoulder. Past ~12 deg it needs
-- more than an R15 arm's ~2.8 stud reach and DriverGripIK's solver snaps. Ratio is set so full
-- steer lands just under that instead of clamping into it (a clamp reads as a dead spot at full
-- lock). Raising either value without moving the grips inboard brings the hand popping back.
local HANDLEBAR_RATIO = 0.33
local HANDLEBAR_MAX_DEG = 11
local HANDLEBAR_RATIO_ATTR = "Kart_HandlebarRatio"
local HANDLEBAR_MAX_ATTR = "Kart_HandlebarMaxDeg"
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
-- real ground, or it clamps and the tyre floats/clips. Droop > compress here, opposite to a real
-- car: the sim rails the chassis against sinking (BodyClearance), so reaching a dropped-away
-- surface has to come from the wheel hanging down rather than the body following it into the road.
local SUSP_MAX_COMPRESS = 1.2    -- studs the wheel may rise toward the body
local SUSP_MAX_DROOP = 2.0       -- studs the wheel may hang below rest
local SUSP_PROBE_UP = 2.0        -- ray start above rest
-- Hold travel when the target moves less than this: the ground ray jitters a few
-- hundredths on tessellated/seamed parts, which the smoothing alone would chase into a
-- visible wheel buzz. Ignoring sub-deadband changes kills the vibration.
local SUSP_DEADBAND = 0.05
-- Hard cap on how fast a wheel may move (studs/sec), so one bad ray (a spike, a part
-- popping in) can never snap the wheel -- it eases at most this fast.
local SUSP_MAX_RATE = 14.0
-- Suspension ground-raycast throttle (the hot cost: 4/kart/frame). SUSP_TAU already
-- low-passes travel, so re-sampling the ground at 30Hz and easing every frame reads
-- identical up close -- matching the 30Hz ground-tilt sampling in RemoteKartView.
local SUSP_SAMPLE_INTERVAL = 1 / 30
-- Beyond this distance from the local viewer the wheels ride rigid (no ground raycast):
-- per-wheel suspension travel is imperceptible that far out. Re-checked a few times a sec.
local SUSP_LOD_DIST = 220
local SUSP_LOD_CHECK_INTERVAL = 0.2
-- Airborne (jump / balloon): ground-planting is meaningless up there. Near the ground it rails
-- the wheel to full droop, and high up the ray misses entirely and the last target sticks for the
-- whole float. Hang the wheels a touch below rest instead, like an unloaded spring.
local SUSP_AIR_DROOP = 0.25

export type Handle = {
	detach: () -> (),
}

type Wheel = {
	joint: Motor6D,
	-- Cached joint.C0 (constant — this module only writes Transform, never C0). Reading it per wheel
	-- per frame was pure property-access overhead. Only its ROTATION is used (VectorToObjectSpace), which
	-- a model rescale never changes, so the cache survives Mini/Giant.
	c0: CFrame,
	front: boolean,
	-- Which axle this wheel belongs to, compacted to 0..n-1 over the axles the model actually
	-- has. Drives the suspension raycast stagger (one axle samples per tick).
	axle: number,
	roll: number,
	-- Suspension: wheel part, its radius, and its rest CFrame relative to Body (so
	-- the no-suspension world position is bodyCF * restInBody each frame).
	part: BasePart?,
	radius: number,
	restInBody: CFrame,
	travel: number,
	-- Suspension target, refreshed only on a sample frame (SUSP_SAMPLE_INTERVAL) and eased
	-- toward every frame, so travel stays smooth between the throttled ground raycasts.
	targetTravel: number,
	-- Last pose actually written, so an unchanged wheel writes nothing at all. lastFlat records
	-- whether that write took the no-travel branch.
	lastRoll: number,
	lastYaw: number,
	lastFlat: boolean,
}

-- Wheel joints are discovered by scanning Body for "Motor6D_Wheel<axle><side>" rather than
-- matched against a fixed list of four, so a six-wheeler (Tank: F/M/R) poses every wheel
-- instead of leaving the middle pair frozen. Axle order is fixed here, not read off the model,
-- so the suspension stagger is deterministic whatever order GetChildren returns.
local JOINT_PREFIX = "Motor6D_Wheel"
-- B is REAR under another name, and it is what several karts are authored with (Motor6D_WheelBL/BR).
-- It used to fall through to the warning, which meant those karts drove on frozen rear wheels and no
-- rear suspension at all -- both key off this parse.
local AXLE_ORDER = { F = 1, M = 2, R = 3, B = 3 }
local AXLE_ALIAS = { B = "R" }

local function clampTurn(a: number): number
	return a - math.floor(a / FULL_TURN) * FULL_TURN
end

-- A turret rides ON TOP of whatever drives the chassis, so it composes with that handle rather
-- than replacing it the way the thruster dispatch does. Karts without Motor6D_Turret pay a
-- FindFirstChild and nothing else.
local function withTurret(
	kartModel: Model,
	state: Types.KartState,
	getInput: () -> Types.Input?,
	stats: KartConfigs.Stats,
	body: BasePart,
	base: Handle
): Handle
	if not TurretAnimator.hasTurret(body) then
		return base
	end
	local turret = TurretAnimator.attach(kartModel, state, getInput, stats)
	return {
		detach = function()
			base.detach()
			turret.detach()
		end,
	}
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

	-- Hover karts carry Motor6D_Thruster* joints and no wheels at all. Dispatch on the
	-- MODEL's joints rather than the kartId so a cosmetic skin swapping a wheeled body onto
	-- a thruster kart (or the reverse) animates as whatever is actually on screen.
	if ThrusterAnimator.hasThrusters(body) then
		return withTurret(kartModel, state, getInput, stats, body,
			ThrusterAnimator.attach(kartModel, state, getInput, stats))
	end

	type Found = { joint: Motor6D, part: BasePart?, rank: number, axleKey: string }
	local found: { Found } = {}
	for _, child in body:GetChildren() do
		if not child:IsA("Motor6D") or string.sub(child.Name, 1, #JOINT_PREFIX) ~= JOINT_PREFIX then
			continue
		end
		local axleKey, side = string.match(string.sub(child.Name, #JOINT_PREFIX + 1), "^([FMRB])([LR])$")
		local axleRank = if axleKey then AXLE_ORDER[axleKey] else nil
		if not axleRank then
			warn(string.format("[WheelAnimator] %s is not Motor6D_Wheel<F|M|R|B><L|R>; that wheel stays still", child.Name))
			continue
		end
		axleKey = AXLE_ALIAS[axleKey] or axleKey -- one axle, however the artist spelled it
		-- The wheel is whichever end of the joint isn't Body. Guessing the name ("Wheel"..axle..side)
		-- only held while every kart was a single shell with four parts called WheelFL..WheelRR; the
		-- multi-panel karts name theirs per-panel (Kart5: LeftFrontOuterWheel), and a miss here costs
		-- the roll rate AND the whole suspension, since both key off this part.
		local wheelPart = if child.Part0 == body then child.Part1 else child.Part0
		table.insert(found, {
			joint = child,
			part = wheelPart,
			rank = axleRank * 2 + (if side == "L" then 0 else 1),
			axleKey = axleKey,
		})
	end
	if #found == 0 then
		return noop
	end
	table.sort(found, function(a, b)
		return a.rank < b.rank
	end)

	-- Shared roll rate, taken off the front-most wheel present.
	local radius = 1.0
	local refWheel = found[1].part
	if refWheel then
		radius = refWheel.Size.X / 2
	else
		warn(string.format("[WheelAnimator] %s drives no part; roll rate defaulting to radius 1.0", found[1].joint.Name))
	end

	-- Axles compacted to 0..n-1 over the ones present, so a kart missing an axle entirely
	-- (Kart6_Hypercar has no rear wheels) doesn't leave a phase in the stagger that samples
	-- nothing while the wheels it does have wait an extra tick.
	local axleIndex: { [string]: number } = {}
	local axleCount = 0
	for _, f in found do
		if not axleIndex[f.axleKey] then
			axleIndex[f.axleKey] = axleCount
			axleCount += 1
		end
	end

	local wheels: { Wheel } = {}
	for _, f in found do
		-- Rest offset captured now (before we write any Transform), so bodyCF *
		-- restInBody reconstructs the wheel's no-suspension world pose each frame.
		local restInBody = if f.part then body.CFrame:ToObjectSpace(f.part.CFrame) else CFrame.identity
		table.insert(wheels, {
			joint = f.joint,
			c0 = f.joint.C0,
			front = f.axleKey == "F",
			axle = axleIndex[f.axleKey],
			roll = 0,
			part = f.part,
			radius = if f.part then f.part.Size.X / 2 else radius,
			restInBody = restInBody,
			travel = 0,
			targetTravel = 0,
			lastRoll = math.huge,
			lastYaw = math.huge,
			lastFlat = false,
		})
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
		-- The drawn riders are not Characters (Kart_LocalRiders), so the loop above misses them.
		local riders = BotRiderController.ridersFolder()
		if riders then
			table.insert(exclude, riders)
		end
		suspParams.FilterDescendantsInstances = exclude
	end
	rebuildSuspFilter()

	-- Optional in-cockpit steering wheel joint (Body -> SteeringWheel). Some karts
	-- (e.g. Kart8) have no cockpit wheel; it just stays nil and is skipped.
	local steering = SteeringMesh.resolve(body)
	local steerWheelJoint = if steering then steering.joint else nil
	local steerWheelAxis = if steering then steering.axis else Vector3.xAxis
	local steerIsBar = steering ~= nil and steering.isBar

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
	-- Suspension throttle + LOD state, plus cached live-tuning attributes (refreshed at
	-- SUSP_LOD_CHECK_INTERVAL, ~5Hz, so the per-frame path reads no workspace attributes).
	local lastSuspSampleAt = 0
	-- Which axle raycasts on this sample tick, cycling 0..axleCount-1. Staggering keeps the rays
	-- per tick down to one axle; each wheel still refreshes every axleCount'th 30Hz tick (~15Hz on
	-- a four-wheeler, ~10Hz on the six-wheeled tank), which SUSP_TAU smooths out.
	local suspPhase = 0
	local lastLodCheckAt = 0
	local suspLodOn = true
	local suspDisabled = false
	-- How far the model has scaled since attach (Mini/Giant). All suspension distances below are in
	-- attach-scale studs, so they are scaled to match the live geometry; refreshed on the LOD tick.
	local sScale = 1
	local steerWheelRatio = STEER_WHEEL_RATIO
	local steerWheelSign = STEER_WHEEL_SIGN
	local handlebarRatio = HANDLEBAR_RATIO
	local handlebarMax = math.rad(HANDLEBAR_MAX_DEG)
	local alive = true
	-- Liveness as a flag flipped by AncestryChanged, so the per-frame path reads no `.Parent`.
	local parented = kartModel.Parent ~= nil
	nextBindId += 1
	local bindName = "KartWheelStep_" .. nextBindId
	local trove = ModuleUtils.Trove.new()
	trove:Connect(kartModel.AncestryChanged, function()
		parented = kartModel.Parent ~= nil
	end)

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
		if not alive or not parented then return end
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

		if LOG_WHEELS and Log.isVerbose() then
			Log.printf("[WHEEL] in=%.4f target=%.4f cur=%.4f d=%.4f",
				rawSteer, steerTarget, steerAngle, steerAngle - prevSteerLogged)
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
		-- speed/radius is the honest rate, but a 0.22-stud skateboard wheel strobes at it. The scale
		-- is cosmetic and 1 for every kart that isn't a skin asking otherwise.
		local rollRate = (smoothRollSpeed / radius) * (stats.WheelSpinScale or 1)
		local frontYaw = -steerAngle
		local rearYaw = -steerAngle * REAR_STEER_SHARE

		-- Throttled (~5Hz): distance LOD + refresh cached live-tuning attributes, so the
		-- per-frame path below touches no workspace attributes.
		local now = os.clock()
		if now - lastLodCheckAt >= SUSP_LOD_CHECK_INTERVAL then
			lastLodCheckAt = now
			local focus = getLocalFocusPosition()
			suspLodOn = focus ~= nil and (state.position - focus).Magnitude <= SUSP_LOD_DIST
			-- Mini/Giant scale drift, refreshed here rather than per frame: GetScale is a model
			-- traversal, and the only thing that moves it is an ability firing. The cost of reading it
			-- at 5Hz is up to 200ms of attach-scale suspension distances right as one lands, against
			-- travel that SUSP_TAU smooths over a comparable window anyway.
			sScale = kartModel:GetScale() / attachScale
			suspDisabled = workspace:GetAttribute(SUSP_DISABLE_ATTR) == true
			local r = workspace:GetAttribute(STEER_WHEEL_RATIO_ATTR)
			steerWheelRatio = if typeof(r) == "number" then r else STEER_WHEEL_RATIO
			local s = workspace:GetAttribute(STEER_WHEEL_SIGN_ATTR)
			steerWheelSign = if typeof(s) == "number" then s else STEER_WHEEL_SIGN
			local hr = workspace:GetAttribute(HANDLEBAR_RATIO_ATTR)
			handlebarRatio = if typeof(hr) == "number" then hr else HANDLEBAR_RATIO
			local hm = workspace:GetAttribute(HANDLEBAR_MAX_ATTR)
			handlebarMax = math.rad(if typeof(hm) == "number" then hm else HANDLEBAR_MAX_DEG)
		end
		local suspOn = SUSP_ENABLED and suspLodOn and not suspDisabled
		local airborne = state.onGround == false
		-- Raycast the ground only on a sample frame (30Hz); travel eases toward the last
		-- sampled target every frame below.
		local doSuspSample = suspOn and not airborne and (now - lastSuspSampleAt >= SUSP_SAMPLE_INTERVAL)
		-- On a sample tick only one axle raycasts; the others hold their last target.
		local sampleAxle = if doSuspSample then suspPhase else -1
		if doSuspSample then
			lastSuspSampleAt = now
			suspPhase = (suspPhase + 1) % axleCount
		end
		for _, w in wheels do
			-- During a held rev the rear wheels burn out in place (fronts stay locked).
			local rate = rollRate
			if state.revActive and not w.front then
				local charge = state.revCharge or 0
				rate = REV_SPIN_RATE * (REV_SPIN_FLOOR + (1 - REV_SPIN_FLOOR) * charge)
			end
			w.roll = clampTurn(w.roll + rate * dt)
			-- A middle axle is the pivot the hull turns about, so it takes no steer at all --
			-- yawing it reads as the tank crabbing sideways.
			local yaw
			if w.front then
				yaw = frontYaw
			elseif w.axle == axleCount - 1 then
				yaw = rearYaw
			else
				yaw = 0
			end

			-- Suspension travel: where the wheel sits vs its rigid rest position. On a sample
			-- frame, raycast down from just above the rest point and plant the tyre on the hit
			-- (center = ground + radius).
			local sampleThis = w.axle == sampleAxle
			if not suspOn then
				w.targetTravel = 0  -- off / far: ease back to rigid rest
			elseif airborne then
				w.targetTravel = -SUSP_AIR_DROOP * sScale
			elseif sampleThis and w.part then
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
				-- those move every frame and were the source of the wheel vibration. No hit
				-- (airborne / over-a-gap / only-dynamic-stuff) holds the last target.
				if hit and hit.Instance.Anchored then
					w.targetTravel = math.clamp((hit.Position.Y + radius) - restPos.Y, -maxDroop, maxCompress)
				end
			end
			local targetTravel = w.targetTravel
			if math.abs(targetTravel - w.travel) > SUSP_DEADBAND * sScale then
				local step = (targetTravel - w.travel) * MathUtil.expAlpha(dt, SUSP_TAU)
				local maxStep = SUSP_MAX_RATE * sScale * dt
				w.travel += math.clamp(step, -maxStep, maxStep)
			end

			-- Vertical-world offset expressed in the joint's C0 frame, so it survives the body's
			-- tilt/yaw. Prepended to the steer + roll rotation. Skip the base/VectorToObjectSpace matrix
			-- work entirely when there's no travel (LOD-off / disabled / airborne) — the common far case.
			local riding = math.abs(w.travel) > 1e-4
			-- A wheel at rigid rest that didn't roll or steer this frame already holds the Transform
			-- we would rebuild. A parked kart (grid, lobby, training dummy) is every wheel, every
			-- frame. Only the flat branch can be skipped: the travel branch is measured against a
			-- body pose that keeps moving under it.
			if riding or not w.lastFlat or w.roll ~= w.lastRoll or yaw ~= w.lastYaw then
				local rot = CFrame.Angles(0, yaw, 0) * CFrame.Angles(0, 0, w.roll)
				if riding then
					local base = bodyCF * w.c0
					local localShift = base:VectorToObjectSpace(Vector3.new(0, w.travel, 0))
					w.joint.Transform = CFrame.new(localShift) * rot
				else
					w.joint.Transform = rot
				end
				w.lastFlat = not riding
				w.lastRoll = w.roll
				w.lastYaw = yaw
			end
		end

		-- In-cockpit steering: a wheel spins about its disc normal, amplified so it reads like
		-- a real wheel (ratio/sign live-tunable via attrs); handlebars turn 1:1 with the front
		-- wheels. Both off the same steerAngle the body/road wheels use.
		if steerWheelJoint then
			local ratio = if steerIsBar then handlebarRatio else steerWheelRatio
			local maxAngle = if steerIsBar then handlebarMax else STEER_WHEEL_MAX
			local ang = math.clamp(steerAngle * ratio, -maxAngle, maxAngle) * steerWheelSign
			steerWheelJoint.Transform = CFrame.fromAxisAngle(steerWheelAxis, ang)
		end
	end)

	return withTurret(kartModel, state, getInput, stats, body, {
		detach = function()
			if not alive then return end
			alive = false
			trove:Clean()
		end,
	})
end

return WheelAnimator
