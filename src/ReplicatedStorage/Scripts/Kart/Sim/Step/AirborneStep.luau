--!strict
--!native
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AirborneStep
--[[@description: Integrator's airborne per-tick branch: air yaw + air-control, gravity, ramp launch, wall sweep/slide, wall-ride. ]]

local S = require(script.Parent.KartStepShared)
local Log = require(script.Parent.Parent.Parent.Parent.Log)
local LiveAttr = S.LiveAttr
local forwardFromYaw = S.forwardFromYaw
local Wallcast = S.Wallcast
local WallProbe = S.WallProbe
local pushDirFromContacts = S.pushDirFromContacts
local Steering = S.Steering
local CollectionService = S.CollectionService
local DebugFlags = S.DebugFlags
local ObstacleConfig = S.ObstacleConfig
local WALL_RIDE_TAG = S.WALL_RIDE_TAG
local WALL_RIDE_GRACE_TICKS = S.WALL_RIDE_GRACE_TICKS
local WALL_FOLLOW_ALPHA = S.WALL_FOLLOW_ALPHA
local groundDebugEnabled = S.groundDebugEnabled
local wallRideLogEnabled = S.wallRideLogEnabled

-- Mirror GroundedStep's depenetration thresholds so air and ground evict identically.
local WALL_EVICT_MIN_PEN = 0.02
local WALL_EVICT_SKIN = 0.03

local AirborneStep = {}

-- AIR_LOG helpers: world heading (deg) of a horizontal vector / yaw, matching
-- forwardFromYaw's (-cos, sin) convention, and a wrap-safe degree delta.
local function headingDeg(x: number, z: number): number
	return math.deg(math.atan2(z, -x))
end

local function angleDeltaDeg(a: number, b: number): number
	return ((a - b + 180) % 360) - 180
end

-- Heading change (deg) a single air tick may produce before AIR_LOG flags it
-- as a direction flip.
local FLIP_WARN_DEG = 25

-- Terminal fall speed. A kart that leaves the world falls until something recovers it, and
-- unbounded gravity eventually asks for a per-tick sweep longer than a shapecast accepts. Well
-- above the ~500 studs/s a real void plunge reaches, so nothing that lands is affected.
local TERMINAL_FALL = 1200

-- Landing anticipation: wheel-height above the surface at which the body starts squaring up to it,
-- how hard the blend is smoothed, and the flattest normal still treated as a landing surface (above
-- a wall face, so nosing past a barrier can't roll the kart).
local AIR_ANTICIPATE_DIST = 12
local AIR_ANTICIPATE_TAU = 0.1
local AIR_ANTICIPATE_MIN_NY = 0.2

-- Ticks the velDir->yaw ease keeps running after touchdown even while drifting (see Tick.run).
-- ~0.2s at 60Hz, which at DriftReleaseTau bleeds most of the landing misalignment before the
-- powerslide owns the motion — long enough to kill the lurch, short enough that a drift landing
-- still breaks into the slide immediately.
local LANDING_REGRIP_TICKS = 12

-- Held past the apex, so the switch to the loose air follow lands on the way DOWN.
local FOLLOW_AIR_MARGIN = 0.15

-- An authored ramp's own launch numbers, off the surface the kart just left. Read once per takeoff,
-- so no memo: the sim only asks at the instant the wheels leave the lip.
local function rampNum(inst: Instance?, attr: string, fallback: number): number
	local v = if inst then inst:GetAttribute(attr) else nil
	return if typeof(v) == "number" then v else fallback
end


local function rampAt(state, tick: number): Instance?
	local lip = state.lastGroundInstance
	if lip and lip:GetAttribute(ObstacleConfig.LAUNCH_ATTR) ~= nil then
		return lip
	end
	if state.rampSurface and tick - (state.rampSurfaceTick or -math.huge) <= S.RAMP_LATCH_TICKS then
		return state.rampSurface
	end
	return nil
end

-- Mutates `state` in place; returns wallStuck (an overlap loop exhausted its
-- budget) for the caller's anti-tunneling rollback. `ctx` = top-of-step locals.
function AirborneStep.run(state, input, surface, stats, dt, world, ctx): boolean
	local rcParams = ctx.rcParams
	local overlapParams = ctx.overlapParams
	local prevWallHitFlag = ctx.prevWallHitFlag
	local sizeScale = ctx.sizeScale
	local halfL = ctx.halfL
	local halfW = ctx.halfW
	local halfH = ctx.halfH
	local restingYOffset = ctx.restingYOffset
	local prevPosition = ctx.prevPosition
	local prevYaw = ctx.prevYaw
	local prevVelDirAngle = ctx.prevVelDirAngle
	local preTickVel = ctx.preTickVel
	local prevGrounded = ctx.prevGrounded
	local grounded = ctx.grounded
	local kartXPre = ctx.kartXPre
	local kartYPre = ctx.kartYPre
	local kartZPre = ctx.kartZPre
	local vYPre = ctx.vYPre
	local wallStuck = false
	local airLog = state.debugOwn == true and DebugFlags.read("AIR_LOG")
	if state.justLeftGround then
		-- Trajectory takeoff. The Integrator's ballistic test already put us here because the kart's own
		-- climb rate (groundVel3D.Y) cleared the surface, and seeded verticalVel with it. Split the last
		-- grounded 3D velocity into horizontal + vertical so the arc is real ballistics, no injected pop:
		-- horizontal keeps the along-ground component, vertical is the climb rate (scaled by
		-- RampLaunchVelocityScale, 1.0 = pure physics). max() never overrides a bigger ability launch.
		local launchVel = state.groundVel3D
			or forwardFromYaw(state.velDirAngle) * state.velocity -- fallback (flat, no vertical)
		state.airHorizontalVel = Vector3.new(launchVel.X, 0, launchVel.Z)
		-- An authored ramp adds its own pop and its own float on top of the ballistics; ordinary
		-- terrain carries neither attribute and launches exactly as before.
		local lip = rampAt(state, input.tick)
		-- A ramp PROMISES a launch, so an authored one takes its climb rate from the deck's own
		-- measured slope rather than from the sampled one. The sampled rate collapses exactly when it
		-- matters -- crossing the lip, or riding up with two wheels on the ramp and two on the road,
		-- the blended normal flattens and the kart drives off the end instead of leaving it.
		--
		-- Only when CLIMBING it, though: the slope is a magnitude, and a ramp can be authored as a hump
		-- whose far face descends. Leaving that one, the floor would fling a kart that is driving DOWN.
		-- The normal's horizontal part points downhill, so travelling with it is the descent.
		local climb = math.max(0, launchVel.Y)
		local slopeTan = rampNum(lip, ObstacleConfig.SLOPE_ATTR, 0)
		if slopeTan > 0 then
			local n = state.lastGroundNormal
			local downhill = if typeof(n) == "Vector3" then Vector3.new(n.X, 0, n.Z) else Vector3.zero
			local descending = downhill.Magnitude > 0.05
				and Vector3.new(launchVel.X, 0, launchVel.Z):Dot(downhill) > 0
			if not descending then
				climb = math.max(climb, math.abs(state.velocity) * slopeTan)
			end
		end
		local launchVY = climb
			* stats.RampLaunchVelocityScale
			* rampNum(lip, ObstacleConfig.LAUNCH_ATTR, 1)
		if launchVY > 0 then
			state.verticalVel = math.max(state.verticalVel or 0, launchVY)
		end
		-- A meaningful upward takeoff floats its whole arc (hang time); a flat/rolling crest keeps
		-- full gravity so it snaps back onto the descent.
		state.jumpArc = (state.verticalVel or 0) > 5
		state.jumpHangScale = if state.jumpArc then rampNum(lip, ObstacleConfig.HANG_ATTR, 1) else 1
		-- A ramp launch is a deliberate arc, exactly like an ability's, so it takes the same tight
		-- camera follow every ability sets: the loose air tau (6x the grounded one) lags a climbing
		-- kart, and at the lip that reads as the camera sinking while the kart flies out of frame.
		-- Sized to the CLIMB, so the loose follow returns for the descent where it belongs. Never
		-- shortens a window an ability opened.
		if state.jumpArc then
			local gUp = stats.Gravity
				* LiveAttr.num("Kart_JumpGravityScale", stats.JumpGravityScale)
				* (state.jumpHangScale or 1)
			if gUp > 1e-3 then
				local until_ = os.clock() + (state.verticalVel or 0) / gUp + FOLLOW_AIR_MARGIN
				if until_ > (state.cameraFollowAirUntil or 0) then
					state.cameraFollowAirUntil = until_
				end
			end
		end
		if airLog then
			local slip = angleDeltaDeg(math.deg(state.yaw), math.deg(state.velDirAngle))
			Log.printf(
				"[AIR] TAKEOFF tick=%d v=%.1f airHV=%.1f vY=%.1f launchVY=%.1f jumpArc=%s velDir=%.0f slip=%.0f",
				input.tick, state.velocity, (state.airHorizontalVel or Vector3.zero).Magnitude,
				state.verticalVel, launchVY, tostring(state.jumpArc), math.deg(state.velDirAngle), slip)
		end
		state.lastGroundNormal = Vector3.yAxis
		-- Reset the geometry collision normal too, so a long airtime can't leave a stale ramp
		-- normal biasing the collision box on the next landing (live leads on landing anyway).
		state.smoothNormal = Vector3.yAxis
		state.rampTickCount = 0
		-- Reset ramp-rollback persistence on takeoff so a stale high count can't
		-- fire rollback on the first grounded tick after landing elsewhere.
		state.rampSlopeTicks = 0
		state.lastGroundInstance = nil
	end

	-- Ease the body toward the surface it is about to land on, so it touches down PARALLEL to a ramp
	-- instead of dead level. Two reasons this is sim-side and not just a render flourish: the pose is
	-- what SurfaceFollow measures wheel reach against (upNormal), so arriving flat makes a steep ramp's
	-- downhill corners read as out-of-reach ledges and hands the landing a fabricated normal; and the
	-- spring seed on touchdown reads lastGroundNormal directly. Blend is proximity-based -- level far
	-- out, full surface normal at the ground -- so a high arc still reads as ballistic rather than
	-- magnetised to the terrain. smoothNormal is deliberately NOT touched: collision keeps its own
	-- geometry normal and must not be biased by ground the kart has not reached yet.
	if LiveAttr.bool("Kart_LandingAnticipation", true) then
		local wheelY = state.position.Y - restingYOffset
		local hit = workspace:Raycast(
			state.position,
			Vector3.new(0, -(restingYOffset + AIR_ANTICIPATE_DIST), 0),
			rcParams
		)
		local target = Vector3.yAxis
		if hit and hit.Normal.Y > AIR_ANTICIPATE_MIN_NY then
			local t = 1 - math.clamp((wheelY - hit.Position.Y) / AIR_ANTICIPATE_DIST, 0, 1)
			target = Vector3.yAxis:Lerp(hit.Normal, t)
		end
		local blended = state.lastGroundNormal:Lerp(target, 1 - math.exp(-dt / AIR_ANTICIPATE_TAU))
		state.lastGroundNormal = if blended.Magnitude > 1e-4 then blended.Unit else Vector3.yAxis
	end

	-- airControl raises the yaw multiplier toward 1.0 (ground feel) so steering
	-- isn't mushy mid-air (without it the kart turns at AirYawRateMultiplier ~0.4).
	local airCtrlForYaw = state.airControl or 0
	local yawMul = stats.AirYawRateMultiplier + (1 - stats.AirYawRateMultiplier) * airCtrlForYaw
	-- Steer speed feeds yawRateMagAt, which gates turn rate by speed. Airborne state.velocity is FROZEN
	-- at takeoff, so a balloon launched slow/standing froze at ~0 and was UNSTEERABLE regardless of A/D.
	-- Under ability air control, floor the steer speed to YawRateRampSpeed so you always keep (tight,
	-- low-speed) turn authority; a plain ramp jump (airControl 0) still uses real momentum. No
	-- reverse-steer inversion in the air (ignoreReverse), so A/D stays intuitive even if launched reversing.
	local airHV = state.airHorizontalVel or Vector3.zero
	local steerSpeed = math.max(math.abs(state.velocity), math.sqrt(airHV.X * airHV.X + airHV.Z * airHV.Z))
	if airCtrlForYaw > 0 then
		steerSpeed = math.max(steerSpeed, stats.YawRateRampSpeed)
	end
	local yawRate = state.steerSmoothed * Steering.yawRateMagAt(steerSpeed, stats) * yawMul
	state.yaw = state.yaw - yawRate * dt

	local gravMul = state.gravityScale or 1
	local falling = (state.verticalVel or 0) <= 0
	-- Descent-only extra weight (Jump's Anvil skin): floats up, then drops like a brick. Gated on
	-- verticalVel so the rise keeps whatever gravity it launched with.
	if state.fallGravityScale and falling then
		gravMul = gravMul * state.fallGravityScale
	end
	-- Wall-ride cuts gravity so a cling glides instead of plummeting. Sticky:
	-- applied BEFORE this tick's sweep re-confirms the wall, so the glide is
	-- already in effect on the tick we re-touch.
	if state.wallRideActive then
		gravMul = gravMul * stats.WallRideGravityScale
	else
		if state.jumpArc then
			-- Ramp jump arc: < 1 floats it (arcade hang time), 1 = real gravity (a natural kart arc). Live
			-- Kart_JumpGravityScale so the air feel can be dialed toward "real" without a resync.
			gravMul = gravMul * LiveAttr.num("Kart_JumpGravityScale", stats.JumpGravityScale)
				* (state.jumpHangScale or 1)
		end
		-- Asymmetric fall (see Tuning.FallGravityScale): a symmetric arc descends far too shallowly at
		-- race speed, so a crest reads as a straight glide over the downhill instead of a fall onto it.
		-- Skipped when an ability owns the arc (gravityScale set) -- Jump/DiveStomp/Balloon publish exact
		-- apex + airtime numbers off their own scales and must not be silently re-weighted.
		if falling and state.gravityScale == nil then
			gravMul = gravMul * LiveAttr.num("Kart_FallGravityScale", stats.FallGravityScale)
		end
	end
	state.verticalVel = math.max(state.verticalVel - stats.Gravity * gravMul * dt, -TERMINAL_FALL)

	-- Ability-driven air control: throttle thrusts forward along yaw and bends
	-- horizontal velocity toward yaw so steering re-aims the flight path. Capped
	-- at the top-speed envelope so you can't accelerate forever mid-air.
	local airCtrl = state.airControl
	if airCtrl and airCtrl > 0 then
		local airV0 = state.airHorizontalVel or Vector3.zero
		-- Speed the kart brought into the air, which this window must hand back on landing. Without
		-- it the cap below is bare BaseTopSpeed, so floating while boosted / drifting / sustaining
		-- threw the bonus away the moment you left the ground, and the idle bleed then ate most of
		-- what was left across a long float.
		local floorSpeed = state.airSpeedFloor or 0
		-- Overspeed bleed (BalloonBoost): walk the floor down to its target, and let it CAP the flight
		-- while it does -- otherwise the cap below stays at the top-speed envelope and the excess is
		-- never actually given up.
		local floorTarget = state.airSpeedFloorTarget
		if floorTarget and floorSpeed > floorTarget then
			floorSpeed = math.max(floorTarget, floorSpeed - (state.airSpeedFloorRate or 0) * dt)
			state.airSpeedFloor = floorSpeed
		end
		local fwd = forwardFromYaw(state.yaw)
		if input.throttle and not input.brake then
			local thrustAccel = stats.BaseAccel * 1.4 * airCtrl
			airV0 = airV0 + Vector3.new(fwd.X * thrustAccel * dt, 0, fwd.Z * thrustAccel * dt)
		elseif input.brake and not input.throttle then
			local decay = math.clamp(1 - 2.0 * airCtrl * dt, 0, 1)
			airV0 = airV0 * decay
		end
		-- Bend horizontal velocity toward yaw. Higher rate = snappier.
		local horzSpeed = math.sqrt(airV0.X * airV0.X + airV0.Z * airV0.Z)
		if horzSpeed > 0.1 then
			local bendRate = 12.0 * airCtrl
			local lerpT = math.clamp(bendRate * dt, 0, 1)
			local desired = Vector3.new(fwd.X * horzSpeed, 0, fwd.Z * horzSpeed)
			airV0 = airV0:Lerp(desired, lerpT)
		end
		-- Idle bleed so floating stops when you release throttle.
		if not input.throttle and not input.brake then
			local idleDecay = math.clamp(1 - 0.4 * airCtrl * dt, 0, 1)
			airV0 = airV0 * idleDecay
		end
		local cap = if floorTarget then floorSpeed else math.max((stats.BaseTopSpeed or 0) * 1.05, floorSpeed)
		local newSpeed = math.sqrt(airV0.X * airV0.X + airV0.Z * airV0.Z)
		if cap > 0 and newSpeed > cap then
			airV0 = airV0 * (cap / newSpeed)
		elseif floorSpeed > 0 and newSpeed > 1e-3 and newSpeed < floorSpeed and not input.brake then
			-- Braking is the player asking to slow down; everything else that shaved speed up there
			-- (the idle bleed, the yaw bend's chord loss) is the ability costing them the race.
			airV0 = airV0 * (floorSpeed / newSpeed)
		end
		state.airHorizontalVel = airV0
		if floorTarget then
			-- The speedometer reads state.velocity, which otherwise stays frozen at the launch value for the
			-- whole float -- the bleed has to be visible while it happens, not only on touchdown.
			state.velocity = math.sqrt(airV0.X * airV0.X + airV0.Z * airV0.Z)
		end
	end

	-- Headroom. A shapecast cannot see geometry it STARTS inside, so a kart whose roof is already
	-- grazing an overhead surface (sitting under a ramp) sweeps clean up through it -- and nothing
	-- recovers it, because both depenetration probes only push out of WALLS and an overhead ramp
	-- classifies as a ceiling. Ray from the chassis CENTRE, which stays below the surface even when
	-- the roof is embedded in it, and give up only the climb there is actually room for.
	if state.verticalVel > 0 and LiveAttr.bool("Kart_Headroom", true) then
		local halfH = stats.KartHalfHeight * (sizeScale or 1)
		local reach = halfH + state.verticalVel * dt
		local up = workspace:Raycast(state.position, Vector3.new(0, reach, 0), rcParams)
		if up and not CollectionService:HasTag(up.Instance, S.KART_PROBE_TAG) then
			local room = up.Position.Y - state.position.Y - halfH
			state.verticalVel = math.min(state.verticalVel, math.max(0, room) / dt)
		end
	end

	local airV = state.airHorizontalVel or Vector3.zero
	-- Along-wall ride speed: re-aims momentum after the slide and gates detach.
	local rideSpeed = math.sqrt(airV.X * airV.X + airV.Z * airV.Z)

	local motionVec = Vector3.new(airV.X * dt, state.verticalVel * dt, airV.Z * dt)

	-- Pre-sweep eviction (air twin of GroundedStep's). The collide-and-slide
	-- Blockcast IGNORES any wall the volume STARTS inside, so once an ability
	-- (jump/balloon) lifts the kart beside a wall and its box overlaps, the sweep
	-- reports "clear" and flies straight through -- self-reinforcing tunnel. Push
	-- out of real HORIZONTAL penetration first (keep Y so the vertical arc is
	-- untouched), every tick, so the sweep always starts clear. Probes at the
	-- kart's airborne height, so a wall it has cleared overhead never false-evicts.
	-- Skipped while wall-riding (the wall-follow owns position against that face).
	if not state.wallRideActive then
		local px, pz = state.position.X, state.position.Z
		local evicted = false
		for _ = 1, 4 do
			local contacts = WallProbe.probeAll(Vector3.new(px, state.position.Y, pz), state.yaw, stats, rcParams, overlapParams)
			local pen = WallProbe.maxPenetration(contacts)
			if #contacts == 0 or pen <= WALL_EVICT_MIN_PEN then
				break
			end
			local pushDir = pushDirFromContacts(contacts, Vector3.zero)
			if pushDir.Magnitude < 1e-3 then
				break
			end
			local step = math.min(pen + WALL_EVICT_SKIN, S.WALL_PUSH_MAX_PER_ITER)
			px += pushDir.X * step
			pz += pushDir.Z * step
			evicted = true
		end
		if evicted then
			state.position = Vector3.new(px, state.position.Y, pz)
			state.wallHitFlag = true
			state.wallSlideSource = "air-evict"
		end
	end

	-- Collide-and-slide over the full 3D motion: walls strip lateral momentum,
	-- ceilings stop a rise, drivable slopes glance along. While already riding a
	-- wall, the wall-follow snap below owns position against the face; skip the
	-- solver so the two can't fight (the upright collision box overlaps the wall
	-- the visual is rolled flat onto).
	local newX, newY, newZ
	local moveRes: Wallcast.MoveResult? = nil
	if state.wallRideActive then
		newX = state.position.X + motionVec.X
		newY = state.position.Y + motionVec.Y
		newZ = state.position.Z + motionVec.Z
	else
		-- Kart_AirFullVolume: drop the climb-height lift while airborne, so the sweep can see
		-- surfaces thinner than the band (thin ramps get jumped through otherwise). OFF by
		-- default -- it made landings catch on curbs and ledges the kart used to ride over.
		local fullHeight = LiveAttr.bool("Kart_AirFullVolume", false)
		local solvedPos, res = Wallcast.moveAndSlide(state.position, state.yaw, motionVec, stats, rcParams, nil, fullHeight)
		moveRes = res
		newX, newY, newZ = solvedPos.X, solvedPos.Y, solvedPos.Z
	end

	-- True once we slide along a tagged ride wall this tick; read by the detach check.
	local ridingThisTick = false
	if moveRes and moveRes.ceilingHit and state.verticalVel > 0 then
		state.verticalVel = 0
	end
	if moveRes and moveRes.wallHit then
		local n = moveRes.wallNormal :: Vector3
		local rideWall = stats.WallRideEnabled
			and moveRes.wallInstance ~= nil
			and CollectionService:HasTag(moveRes.wallInstance :: Instance, WALL_RIDE_TAG)
			and math.abs(n.Y) <= stats.WallRideMaxNormalY

		local horzSpeed = math.sqrt(airV.X * airV.X + airV.Z * airV.Z)
		local slideHorz = Vector3.new(newX - state.position.X, 0, newZ - state.position.Z)
		if slideHorz.Magnitude > 1e-4 and horzSpeed > 1e-4 then
			-- Start or continue a ride along this tagged wall. A glancing contact
			-- with enough along-wall speed grabs on; a head-on hit collapses the
			-- slide to ~0 and falls through, so it can't stick you facing the wall.
			if rideWall and not state.wallRideActive and rideSpeed >= stats.WallRideMinEntrySpeed then
				state.wallRideActive = true
				-- Grabbing the wall = landing on it: kill upward velocity so the kart
				-- doesn't coast its jump momentum up the face and fly off the top.
				state.verticalVel = math.min(state.verticalVel, 0)
				if wallRideLogEnabled() then
					Log.printf("[WallRide] START (air) v=%.1f wall=%s", rideSpeed, (moveRes.wallInstance :: Instance).Name)
				end
			end
			if rideWall and state.wallRideActive then
				ridingThisTick = true
				state.wallRideNormal = n
				state.airHorizontalVel = slideHorz.Unit * rideSpeed
			else
				state.airHorizontalVel = slideHorz.Unit * horzSpeed
			end
			if airLog then
				local oldH = headingDeg(airV.X, airV.Z)
				local newH = headingDeg(slideHorz.X, slideHorz.Z)
				Log.printf(
					"[AIR] WALL-REAIM tick=%d %s heading %.0f -> %.0f (d=%.0f) nY=%.2f wall=%s",
					input.tick, if rideWall then "ride" else "slide",
					oldH, newH, angleDeltaDeg(newH, oldH), n.Y,
					if moveRes.wallInstance then (moveRes.wallInstance :: BasePart).Name else "?")
			end
		elseif state.airControl and state.airControl > 0 and horzSpeed > 1e-4 then
			-- Head-on hit under air control: slide collapses to zero, but keep the
			-- horizontal magnitude along the current direction so the air-control
			-- bend can rotate it toward yaw as the player steers away (zeroing it
			-- pinned the kart against the wall mid-float).
			state.airHorizontalVel = Vector3.new(airV.X, 0, airV.Z).Unit * horzSpeed
		else
			state.airHorizontalVel = Vector3.zero
			if airLog then
				Log.printf("[AIR] WALL-STOP tick=%d head-on, momentum zeroed (wall=%s)",
					input.tick,
					if moveRes.wallInstance then (moveRes.wallInstance :: BasePart).Name else "?")
			end
		end
		state.wallHitFlag = true
		state.wallSlideSource = "air-sweep"
		if moveRes.wallInstance then
			state.wallContactPart = (moveRes.wallInstance :: BasePart).Name
		end
		state.wallContactNormal = moveRes.wallNormal
	end

	if surface.groundY ~= nil and state.verticalVel <= 0 then
		local restingY = (surface.groundY :: number) + restingYOffset
		-- Tolerance >= the solver's skin gap: moveAndSlide halts the body ~0.1
		-- studs above a walkable surface, so an exact <= restingY would never
		-- fire and the kart would hover-jitter instead of landing.
		if newY <= restingY + 0.3 then
			local correctionY = restingY - newY
			if groundDebugEnabled() then
				Log.printf(
					"[LANDING] tick=%d correctionY=%.3f newY=%.3f restingY=%.3f vY=%.3f surface=%s",
					input.tick,
					correctionY,
					newY,
					restingY,
					state.verticalVel,
					surface.surfaceName or "nil"
				)
			end
			-- Seed the chassis spring at the touchdown height, but NEVER below rest: a fast fall overshoots
			-- the ground, so newY lands the body buried -> next tick the spring sees a huge compression and
			-- fires near max force (~+63 studs/s in ONE tick) -> it relaunches -> lands buried -> relaunches
			-- = a self-sustaining bounce loop. Clamping to restingY makes a hard landing start AT rest
			-- (no slam); a soft touchdown above rest still eases down naturally. Unconditional: harmless
			-- when simSusp is off (hard-snap resyncs anyway), keeps it correct if toggled on mid-air.
			state.chassisY = math.max(newY, restingY)
			-- Absorb the impact so a jump lands soft: a push-only spring can't damp its own rebound, so
			-- bleed the descent velocity here instead of springing it back up (= the hop). See SuspLandingKeep.
			local landingKeep = LiveAttr.num("Kart_SuspLandingKeep", stats.SuspLandingKeep)
			state.chassisYVel = state.verticalVel * landingKeep -- negative = downward impact (bled)
			newY = restingY
			state.verticalVel = 0
			-- Re-seed the suspension SMOOTHING state to the landing ground. It froze while airborne
			-- (GroundedStep didn't run), so gsm still holds the pre-jump ground and restYVelSmooth/prevRestY
			-- still hold the ramp CLIMB rate (~28). Resuming the spring with those makes it read a phantom
			-- compression AND leaves the heave cap (= groundVel + margin) wide open -> it relaunches the body
			-- = the decaying post-ramp bounce train. Reset (as teleport-snap already does) so the spring
			-- restarts AT equilibrium with a tight cap and a landing settles instead of hopping.
			local gsm = state.wheelGroundSmooth
			if gsm then
				local wgy = surface.wheelGroundY
				for i = 1, 4 do
					local raw = if wgy then wgy[i] else nil
					gsm[i] = raw or surface.groundY or gsm[i]
				end
			end
			state.restYVelSmooth = 0
			state.prevRestY = nil
			-- Partial-support debounce is a count of CONSECUTIVE grounded ticks with a hanging wheel.
			-- GroundedStep only clears it on a full 4-wheel tick, and it never runs while airborne, so
			-- it survives the whole jump holding its takeoff value -- and a launch off a ramp lip ends
			-- with it well past the threshold. Left stale, partialActive is true on the first grounded
			-- tick and clamps the pitch seeded below to SuspPartialMaxTiltRad, so a kart landing on a
			-- slope sits flat instead of parallel to it. A fresh landing is a fresh measurement.
			state.partialTicks = 0
			state.landingRegripTicks = LANDING_REGRIP_TICKS
			state.lastGroundNormal = surface.groundNormal or Vector3.yAxis
			-- Seed the per-corner suspension tilt from the surface being landed on so the
			-- body starts parallel to it instead of snapping from flat. Inverse of the
			-- pitch/roll -> normal synthesis in GroundedStep.
			local landN = state.lastGroundNormal
			local fwdN = forwardFromYaw(state.yaw)
			local rightN = Vector3.new(-fwdN.Z, 0, fwdN.X)
			state.chassisPitch = if landN.Y > 1e-3 then -fwdN:Dot(landN) / landN.Y else 0
			state.chassisRoll = if landN.Y > 1e-3 then -rightN:Dot(landN) / landN.Y else 0
			state.chassisPitchVel = 0
			state.chassisRollVel = 0
			grounded = true
			-- Momentum-preserving landing (Mario Kart). Keep the FULL horizontal speed and land the kart
			-- travelling the way it was actually flying -- never project onto the steered yaw, which bled
			-- speed (cos of the air-rotation) or even reversed you. velDir then eases to yaw (grip), so
			-- steering mid-air just aims where you carve out of the landing, at no speed cost.
			local airVAfter = state.airHorizontalVel or Vector3.zero
			local horz = math.sqrt(airVAfter.X * airVAfter.X + airVAfter.Z * airVAfter.Z)
			state.velocity = horz
			if horz > 1e-3 then
				state.velDirAngle = math.atan2(airVAfter.Z, -airVAfter.X)
			end
			if airLog then
				local airH = if horz > 1e-3 then headingDeg(airVAfter.X, airVAfter.Z) else math.deg(state.yaw)
				local misalign = angleDeltaDeg(airH, math.deg(state.yaw))
				Log.printf(
					"[AIR] LAND tick=%d airV=%.1f@%.0f yaw=%.0f misalign=%.0f -> v=%.1f",
					input.tick, horz, airH, math.deg(state.yaw), misalign, state.velocity)
			end
			state.airHorizontalVel = nil
		end
	end

	-- Wall-follow hug (lateral SurfaceFollow): cast toward the wall from just
	-- outside it and ease the kart to a fixed standoff (the lateral twin of how
	-- SurfaceFollow pins above the ground). Casting from a point pushed out along
	-- the normal recovers even if the center already slipped inside the face;
	-- velocity is projected onto the wall plane so it can't accelerate into it.
	if state.wallRideActive and state.wallRideNormal and not grounded then
		local N = state.wallRideNormal
		local centerNow = Vector3.new(newX, newY, newZ)
		local backOff = math.max(halfL, halfW) + 2.0
		local standoff = restingYOffset
		local origin = centerNow + N * backOff
		local whit = workspace:Raycast(origin, -N * (backOff + standoff + 4.0), rcParams)
		if whit
			and CollectionService:HasTag(whit.Instance, WALL_RIDE_TAG)
			and math.abs(whit.Normal.Y) <= stats.WallRideMaxNormalY
		then
			local N2 = whit.Normal
			-- Ease center distance from the wall face toward the standoff (no
			-- overshoot, so it never punches through).
			local curDist = (centerNow - whit.Position):Dot(N2)
			local newDist = curDist + (standoff - curDist) * WALL_FOLLOW_ALPHA
			local snapped = whit.Position + N2 * newDist
			newX, newY, newZ = snapped.X, snapped.Y, snapped.Z
			-- Strip into/out-of-wall velocity so it stays glued + tangent. Horizontal
			-- only (Y is carried by verticalVel; downstream motion reads only X/Z).
			local v = state.airHorizontalVel or Vector3.zero
			local proj = v - N2 * v:Dot(N2)
			state.airHorizontalVel = Vector3.new(proj.X, 0, proj.Z)
			state.wallRideNormal = N2
			ridingThisTick = true
		end
	end

	-- Wall-ride detach (after the wall-follow so ridingThisTick is current).
	-- Refresh grace on contact, burn it down otherwise; peel off (full gravity
	-- returns) once grace runs out or ride speed bleeds too low.
	if state.wallRideActive then
		if ridingThisTick then
			state.wallRideGrace = WALL_RIDE_GRACE_TICKS
		else
			state.wallRideGrace = (state.wallRideGrace or 0) - 1
		end
		if grounded or state.wallRideGrace <= 0 or rideSpeed < stats.WallRideDetachSpeed then
			if wallRideLogEnabled() then
				local why = if grounded then "landed"
					elseif rideSpeed < stats.WallRideDetachSpeed then "slow"
					else "lost-wall"
				Log.printf("[WallRide] DETACH (%s) v=%.1f", why, rideSpeed)
			end
			state.wallRideActive = false
			state.wallRideNormal = nil
			state.wallRideGrace = 0
		end
	end

	-- Per-tick heading trace + flip detector. Compares this tick's horizontal
	-- momentum heading with last tick's; a jump past FLIP_WARN_DEG warns loudly
	-- with the state that could have caused it, so "the kart switched direction
	-- mid-air" is attributable to a specific line above.
	if airLog then
		local vNow = state.airHorizontalVel or Vector3.zero
		local mag = math.sqrt(vNow.X * vNow.X + vNow.Z * vNow.Z)
		local h: number? = if mag > 1e-3 then headingDeg(vNow.X, vNow.Z) else nil
		local prevH: number? = state.airDbgHeading
		if not grounded then
			Log.printf(
				"[AIR] tick=%d airV=%.1f@%s vY=%.1f yaw=%.0f steer=%.2f wall=%s ceil=%s ride=%s airCtrl=%.2f",
				input.tick, mag, if h then string.format("%.0f", h :: number) else "-",
				state.verticalVel, math.deg(state.yaw), input.steer,
				tostring(moveRes ~= nil and moveRes.wallHit),
				tostring(moveRes ~= nil and moveRes.ceilingHit),
				tostring(state.wallRideActive),
				state.airControl or 0)
		end
		if h and prevH then
			local d = angleDeltaDeg(h :: number, prevH :: number)
			if math.abs(d) > FLIP_WARN_DEG then
				warn(string.format(
					"[AIR-FLIP] tick=%d heading %.0f -> %.0f (d=%.0f) | wallHit=%s ride=%s airCtrl=%.2f steer=%.2f — culprit is whichever [AIR] line printed just above",
					input.tick, prevH :: number, h :: number, d,
					tostring(moveRes ~= nil and moveRes.wallHit),
					tostring(state.wallRideActive),
					state.airControl or 0, input.steer))
			end
		end
		state.airDbgHeading = if grounded then nil else h
	else
		state.airDbgHeading = nil
	end

	state.position = Vector3.new(newX, newY, newZ)
	return wallStuck
end

return AirborneStep
