--!strict
--!native
--@title: Integrator
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Pure kinematic integrator: top-of-step bookkeeping, branch dispatch (GroundedStep
	/ AirborneStep), and post-step finalize; per-tick physics lives in the branches.
	justLeftGround is set on the grounded->airborne transition and consumed by the air
	branch the same tick. Forward axis is the Body's local -X. Debug flags read via
	DebugFlags ("Kart_<NAME>" workspace attributes).
]]

local CollectionService = game:GetService("CollectionService")
local Types = require(script.Parent.Parent.Parent.Types)
local KartConfigs = require(script.Parent.Parent.Parent.Config.KartConfigs)
local MathUtil = require(script.Parent.Parent.Parent.Util.MathUtil)
local DebugFlags = require(script.Parent.Parent.Parent.Util.DebugFlags)
local Log = require(script.Parent.Parent.Parent.Parent.Log)
local KartStepShared = require(script.Parent.KartStepShared)
local LiveAttr = KartStepShared.LiveAttr
local GroundedStep = require(script.Parent.GroundedStep)
local AirborneStep = require(script.Parent.AirborneStep)
local WallClassify = require(script.Parent.Parent.Wall.WallClassify)
local Engulf = require(script.Parent.Parent.Wall.Engulf)

local Integrator = {}

-- Aliases the remaining top/post-step code references (branches live in
-- GroundedStep / AirborneStep, sharing constants via KartStepShared).
local forwardFromYaw = MathUtil.forwardFromYaw
local STEER_RESPONSE_RATE = KartStepShared.STEER_RESPONSE_RATE
local KEY_STEER_ATTACK = KartStepShared.KEY_STEER_ATTACK
local KEY_STEER_RELEASE = KartStepShared.KEY_STEER_RELEASE
local WALL_RIDE_TAG = KartStepShared.WALL_RIDE_TAG
local WALL_RIDE_GRACE_TICKS = KartStepShared.WALL_RIDE_GRACE_TICKS
local groundDebugEnabled = KartStepShared.groundDebugEnabled
local wallRideLogEnabled = KartStepShared.wallRideLogEnabled

-- Ballistic detach gate (simSusp trajectory model): only leave the surface when the kart's own
-- upward climb rate would carry the body clear of the ground next tick. MIN_VY keeps slow roll-overs
-- and gentle crests (low ramp / low speed) ATTACHED -- the suspension smooths them instead of firing
-- a sub-stud micro-hop that chatters against the ground. SKIN is the clearance slack.
local BALLISTIC_MIN_VY = 6.0
-- How far the ground ahead may fall below the kart's climbing path before it counts as a
-- launch instead of a dip the suspension should just ride down. At the old clearance-slack
-- value (0.3) every crest on rolling terrain -- the underwater map's wave road -- fired a real
-- takeoff, so the kart hopped its way along it. Wider band = glued over humps; a genuine ramp
-- lip drops far more than this and still launches. Live knob: Kart_GroundStick.
local GROUND_STICK = 2.5

-- Climb rate of the engulf escape (studs/s). Fast enough to clear a thick block in a few
-- ticks, slow enough to read as being pushed out rather than a teleport.
local ENGULF_EJECT_SPEED = 55

function Integrator.step(
	state: Types.KartState,
	input: Types.Input,
	surface: Types.SurfaceInfo,
	stats: KartConfigs.Stats,
	dt: number,
	world: Types.World
): ()
	local rcParams = world.rcParams
	local overlapParams = world.overlapParams
	-- Last tick's wall-contact bit, captured before clearing so the WALL_LOG line
	-- keeps firing on the tick after contact ends.
	local prevWallHitFlag = state.wallHitFlag

	-- Ability-driven runtime size scale (Mini Mode etc), auto-expiring on timer so
	-- abilities need no "restore" RPC. While scaled we also shrink RestingYOffset so
	-- the smaller kart sits ON the road instead of hovering.
	if state.hitboxScaleUntil and os.clock() > state.hitboxScaleUntil then
		state.hitboxScale = nil
		state.hitboxScaleUntil = nil
	end
	if state.gravityScaleUntil and os.clock() > state.gravityScaleUntil then
		state.gravityScale = nil
		state.gravityScaleUntil = nil
	end
	if state.airControlUntil and os.clock() > state.airControlUntil then
		state.airControl = nil
		state.airControlUntil = nil
	end
	if state.airSpeedFloorUntil and os.clock() > state.airSpeedFloorUntil then
		state.airSpeedFloor = nil
		state.airSpeedFloorUntil = nil
		state.airSpeedFloorTarget = nil
		state.airSpeedFloorRate = nil
	end
	if state.cameraFollowAirUntil and os.clock() > state.cameraFollowAirUntil then
		state.cameraFollowAirUntil = nil
	end
	if state.cameraLookUpUntil and os.clock() > state.cameraLookUpUntil then
		state.cameraLookUpUntil = nil
	end
	local sizeScale = state.hitboxScale or 1
	local halfL = stats.KartHalfLength * sizeScale
	local halfW = stats.KartHalfWidth * sizeScale
	local halfH = stats.KartHalfHeight * sizeScale
	-- Slope-compensated so the tilted chassis (ChassisTilt) rides on the surface
	-- instead of sinking its wheels into an up-ramp. Same normal the surface query
	-- used for its contact test, so placement and onGround agree.
	local rideNormalY = if surface.groundNormal then surface.groundNormal.Y else state.smoothNormal.Y
	local restingYOffset = MathUtil.slopeRideOffset(stats.RestingYOffset * sizeScale, rideNormalY)
	state.wallHitFlag = false
	state.wallImpactSpeed = 0
	state.wallSlideSource = nil
	state.wallPushSource = nil
	state.wallResponseAmount = 0
	state.wallContactPart = nil
	state.wallContactNormal = nil
	state.wallContactDist = nil
	state.pendingImpulse = Vector3.zero
	state.pendingSeparation = Vector3.zero
	state.collidedThisTick = false
	state.collisionImpactSpeed = 0
	state.rubIntensity = 0
	if state.bounceStunTicksRemaining > 0 then
		state.bounceStunTicksRemaining -= 1
	end
	if state.wallBounceCooldown and state.wallBounceCooldown > 0 then
		state.wallBounceCooldown -= 1
	end
	if state.wallTouchGraceTicks and state.wallTouchGraceTicks > 0 then
		state.wallTouchGraceTicks -= 1
	end

	-- Snapshot pre-step pose for the air branch's wallStuck rollback.
	local prevPosition = state.position
	local prevYaw = state.yaw
	local prevVelDirAngle = state.velDirAngle
	local preTickVel = state.velocity
	local wallStuck = false
	local prevGrounded = state.onGround
	local grounded
	if state.simSusp then
		-- PHYSICAL attach/detach (Mario-Kart trajectory). groundVel3D.Y is the kart's REAL vertical
		-- velocity while grounded (climb rate = v*sin(slope) on a ramp, 0 on flat). To decide takeoff we
		-- LOOK AHEAD one motion step and ask "will the ground still be under my climbing path there?":
		-- probe the ground at the XZ the kart is moving toward and compare its rest height to where the
		-- kart's climb carries it next tick. On a steady ramp the ground ahead rises exactly as fast as
		-- the climb (both = v*sin(slope)*dt), so they stay level -> NO detach mid-climb, no flicker. Only
		-- when the ramp flattens/ends does the ahead-ground fall below the arc -> detach and inherit the
		-- climb velocity for a real gravity arc. No held momentum, no launch formula, frame-consistent.
		if prevGrounded then
			local climbVY = (state.groundVel3D and state.groundVel3D.Y) or 0
			local detach = false
			if surface.footprintGroundY == nil then
				detach = true -- no ground under the wheels this tick: drove off an edge/gap
			elseif climbVY > BALLISTIC_MIN_VY then
				local gv = state.groundVel3D or Vector3.zero
				local horiz = Vector3.new(gv.X, 0, gv.Z)
				local hmag = horiz.Magnitude
				local dir = if hmag > 1e-3 then horiz / hmag else forwardFromYaw(state.velDirAngle)
				local lookDist = math.max(hmag * dt, 2.5)
				local lookX = state.position.X + dir.X * lookDist
				local lookZ = state.position.Z + dir.Z * lookDist
				local origin = Vector3.new(lookX, state.position.Y + 4, lookZ)
				local ahead = WallClassify.rayPastKarts(origin, Vector3.new(0, -(8 + restingYOffset), 0), rcParams)
				local predictedY = state.position.Y + climbVY * dt
				if ahead == nil then
					detach = true -- nothing under the path ahead: launching off the lip
				elseif not WallClassify.isWall(ahead.Normal, ahead.Instance) then
					local nY = math.max(ahead.Normal.Y, 0.3)
					local aheadRestY = ahead.Position.Y + restingYOffset / nY
					local stick = LiveAttr.num("Kart_GroundStick", GROUND_STICK)
					detach = predictedY > aheadRestY + stick
				end
				-- else: a wall is ahead -> the collision sweep handles it; stay grounded.
			end
			if detach then
				grounded = false
				-- Carry the real vertical rate into the arc, DOWN as well as up. Keeping only the
				-- upward half left a kart that detached mid-descent hanging at vY=0 while the road
				-- fell away beneath it (measured: DETACH climbVY=-48.1 -> TAKEOFF vY=0.0), which from
				-- the seat looks exactly like the kart leaping upward off a downhill.
				state.verticalVel = climbVY
				if state.debugOwn == true and DebugFlags.read("AIR_LOG") then
					Log.printf("[AIR] DETACH tick=%d climbVY=%.1f posY=%.2f v=%.1f",
						input.tick, climbVY, state.position.Y, state.velocity)
				end
			else
				grounded = true
			end
		else
			grounded = surface.onGround
			-- Anti-recapture: a touch test is true for ~1.5 studs off the surface, so a weak launch (kart
			-- barely above the ramp, still rising) would re-ground MID-ARC the moment gravity bled its
			-- climb rate down -- then the crest detaches it again = the low-ramp up-down-up zitter. Commit
			-- to the arc: stay airborne while the kart is rising AT ALL. Once it crests the apex
			-- (verticalVel <= 0) the descent re-grounds normally (mirrors AirborneStep's landing gate), so
			-- a real hop still lands exactly once and a big launch is unaffected.
			if grounded and (state.verticalVel or 0) > 0 then
				grounded = false
			end
		end
	else
		grounded = surface.onGround
		-- Legacy hard-snap stick (Kart_SimSusp=false fallback).
		local STICK_GROUND_THRESHOLD = 3.0
		if not grounded and prevGrounded and surface.groundY ~= nil then
			local kartGroundDelta = state.position.Y - (surface.groundY + restingYOffset)
			local notLaunched = math.abs(state.verticalVel or 0) < 5.0
			if kartGroundDelta < STICK_GROUND_THRESHOLD and notLaunched then
				grounded = true
			end
		end
	end
	state.justLeftGround = prevGrounded and not grounded
	if state.justLeftGround and groundDebugEnabled() then
		Log.printf(
			"[AIR-TRANSITION] tick=%d posY=%.3f vY=%.3f lastNormal=(%.3f,%.3f,%.3f) surface=%s",
			input.tick,
			state.position.Y,
			state.verticalVel or 0,
			state.lastGroundNormal.X, state.lastGroundNormal.Y, state.lastGroundNormal.Z,
			surface.surfaceName or "nil"
		)
	end

	local kartXPre = state.position.X
	local kartYPre = state.position.Y
	local kartZPre = state.position.Z
	local vYPre = state.verticalVel or 0

	if (state.boostAttack or 0) > 0 then
		if state.boostMagnitude ~= state.boostRampMag then
			state.boostAttack = 0
			state.boostRamp = 1
		else
			state.boostRamp = math.min(1, (state.boostRamp or 1) + dt / state.boostAttack)
			if state.boostRamp >= 1 then
				state.boostAttack = 0
			end
		end
	end
	if state.boostTimer > 0 then
		-- GroundedStep owns boostActive, and in the air it never runs -- a nitro cast off a ramp would
		-- have shown no flames until the wheels touched down. Nothing on the ground can be braking or
		-- coasting a boost away up here, so airtime is unconditionally active.
		if not state.onGround then
			state.boostActive = true
		end
		state.boostTimer = math.max(0, state.boostTimer - dt)
		if state.boostTimer == 0 then
			state.boostMagnitude = 0
			state.boostRamp = 1
			state.boostCapOnly = false
			state.boostActive = false
			state.driftBoostHeld = 0
			state.boostAttack = 0
			state.boostRampMag = 0
			-- Or the surrendered drift bonus would go on propping up the next panel boost's cap.
			state.boostFloor = 0
		end
	end

	-- Direct, auto-centering steer: steerSmoothed eases toward the raw key and back
	-- to 0 on release (press A/D to turn, let go to straighten — no held angle to
	-- counter-steer out of), rate-limited so the onset isn't an instant snap. Raw
	-- input.steer stays as-is for drift-lock, side-FX, and the camera peek.
	do
		local current = state.steerSmoothed
		local rate = STEER_RESPONSE_RATE
		if input.keyboardSteer then
			-- Reversing a key starts the new turn from centre instead of unwinding the old one first.
			if input.steer * current < 0 then
				current = 0
			end
			rate = if math.abs(input.steer) > math.abs(current)
				then LiveAttr.num("Kart_KeySteerAttack", KEY_STEER_ATTACK)
				else LiveAttr.num("Kart_KeySteerRelease", KEY_STEER_RELEASE)
		end
		local steerDelta = input.steer - current
		local maxStep = rate * dt
		if steerDelta > maxStep then
			steerDelta = maxStep
		elseif steerDelta < -maxStep then
			steerDelta = -maxStep
		end
		state.steerSmoothed = current + steerDelta
	end

	-- Wall-ride entry (grounded -> cling): driving into a tagged wall fast enough
	-- converts to airborne THIS tick and seeds the air-branch wall-ride. Done here
	-- (not in the grounded wall response) so the tuned grounded slide/stop logic is
	-- untouched — riding is purely additive. justLeftGround was already computed as
	-- false, so flipping grounded here does NOT trip the ramp-launch path.
	if stats.WallRideEnabled and grounded and not state.wallRideActive
		and state.velocity >= stats.WallRideMinEntrySpeed
	then
		local fdir = forwardFromYaw(state.velDirAngle)
		local reach = halfL + 2.0
		local origin = Vector3.new(state.position.X, state.position.Y, state.position.Z)
		local hit = workspace:Raycast(origin, fdir * reach, rcParams)
		if hit
			and CollectionService:HasTag(hit.Instance, WALL_RIDE_TAG)
			and math.abs(hit.Normal.Y) <= stats.WallRideMaxNormalY
		then
			-- Redirect momentum along the wall and only commit if that along-wall
			-- speed clears the entry bar — a glancing approach grabs on with its
			-- speed kept, a head-on hit (along-wall ≈ 0) does the normal wall stop.
			-- A small upward kick lifts the kart onto the face so it climbs instead
			-- of skimming the floor and instantly re-landing.
			local n = hit.Normal
			local along = fdir - n * fdir:Dot(n)
			local alongMag = along.Magnitude
			local alongSpeed = state.velocity * alongMag
			if alongMag > 1e-3 and alongSpeed >= stats.WallRideMinEntrySpeed then
				local alongDir = along / alongMag
				grounded = false
				state.onGround = false
				state.verticalVel = stats.WallRideEntryLift
				state.airHorizontalVel = alongDir * state.velocity
				state.wallRideActive = true
				state.wallRideNormal = n
				state.wallRideGrace = WALL_RIDE_GRACE_TICKS
				if wallRideLogEnabled() then
					Log.printf("[WallRide] START (ground) v=%.1f along=%.1f wall=%s", state.velocity, alongSpeed, hit.Instance.Name)
				end
			end
		end
	end

	-- ctx carries the top-of-step locals both branches read; each mutates state in
	-- place and returns wallStuck for the rollback below.
	local ctx = {
		rcParams = rcParams,
		overlapParams = overlapParams,
		prevWallHitFlag = prevWallHitFlag,
		sizeScale = sizeScale,
		halfL = halfL,
		halfW = halfW,
		halfH = halfH,
		restingYOffset = restingYOffset,
		prevPosition = prevPosition,
		prevYaw = prevYaw,
		prevVelDirAngle = prevVelDirAngle,
		preTickVel = preTickVel,
		prevGrounded = prevGrounded,
		grounded = grounded,
		kartXPre = kartXPre,
		kartYPre = kartYPre,
		kartZPre = kartZPre,
		vYPre = vYPre,
	}
	if grounded then
		wallStuck = GroundedStep.run(state, input, surface, stats, dt, world, ctx)
	else
		wallStuck = AirborneStep.run(state, input, surface, stats, dt, world, ctx)
	end

	-- Engulf escape. The horizontal depenetration probes need a face to push off, and
	-- neither a ray nor a shapecast ever reports the part it STARTS inside -- so a kart
	-- whose centre is buried in a solid (teleport, a part closing over it, a deep tunnel)
	-- reads as clear and sits there forever. Push it UP instead: no contact normal needed,
	-- and open air is always above. Runs after the branch so it owns Y for the tick, and
	-- forces the air branch next tick so the grounded surface-sit can't drag it back in.
	if LiveAttr.bool("Kart_EngulfEject", true) then
		local lift, engulfPart = Engulf.liftOut(state.position, halfH, overlapParams)
		if lift then
			state.position += Vector3.new(0, math.min(lift, ENGULF_EJECT_SPEED * dt), 0)
			-- Cancel any downward velocity rather than launching: the positional climb above
			-- IS the escape, so the kart drops onto whatever it cleared instead of popping.
			state.verticalVel = math.max(state.verticalVel or 0, 0)
			if state.airHorizontalVel == nil then
				local fwd = forwardFromYaw(state.velDirAngle)
				state.airHorizontalVel = Vector3.new(fwd.X, 0, fwd.Z) * state.velocity
			end
			grounded = false
			state.wallPushSource = "engulf"
			if DebugFlags.read("WALL_LOG") then
				Log.printf("[ENGULF] tick=%d inside=%s lift=%.2f posY=%.2f",
					input.tick, engulfPart and engulfPart.Name or "?", lift, state.position.Y)
			end
		end
	end

	if groundDebugEnabled() then
		local groundYStr = if surface.groundY then string.format("%.2f", surface.groundY) else "nil"
		Log.printf(
			"[STATE] tick=%d onGround=%s prevGrounded=%s surface=%s groundY=%s queryPos=(%.2f,%.2f,%.2f) vY=%.2f predicted=(%.2f,%.2f,%.2f) normal=(%.3f,%.3f,%.3f)",
			input.tick,
			tostring(grounded),
			tostring(prevGrounded),
			surface.surfaceName or "nil",
			groundYStr,
			kartXPre, kartYPre, kartZPre,
			vYPre,
			state.position.X, state.position.Y, state.position.Z,
			state.lastGroundNormal.X, state.lastGroundNormal.Y, state.lastGroundNormal.Z
		)
	end

	-- Anti-tunneling rollback when an overlap loop exhausted its budget.
	if wallStuck then
		if grounded then
			-- Grounded: NO rollback. The end-of-step overlap-push already moved the
			-- kart outward as far as the budget allowed; committing that is safer than
			-- reverting to a prevPosition that may itself be inside a wall (snap-back
			-- feel). Next tick's push continues escaping. Velocity untouched so
			-- brake/reverse compounds across ticks.
		else
			-- Airborne: revert X/Z so the kart doesn't tunnel, but keep Y/verticalVel
			-- (gravity still pulls down) and yaw (steer must land to rotate away).
			-- PRESERVE airHorizontalVel: the air-control bend only re-aims when
			-- horzSpeed > 0.1, so zeroing it pinned a kart that flew into a wall
			-- mid-float forever (gravity cut, momentum wiped every tick). Keeping the
			-- magnitude lets steering rotate off the wall until the sweep clears.
			state.position = Vector3.new(prevPosition.X, state.position.Y, prevPosition.Z)
			state.velDirAngle = prevVelDirAngle
		end
		state.wallHitFlag = true
	end

	state.onGround = grounded
	if grounded then
		state.lastGroundedAt = os.clock()
	end
	-- Landing ends any active air-float modifiers (BalloonBoost / Jump) immediately
	-- instead of lingering to their timers: balloon tilt, cut gravity, air-control
	-- and air-camera all stop on touchdown. Those fields are only set while airborne,
	-- so clearing on the airborne->grounded edge is safe.
	if grounded and not prevGrounded then
		state.jumpTrickUntil = nil -- a bouncing skin must not spin through the whole chain
		-- `simSusp` gate: the re-bounce depends on the anti-recapture gate above (rising = airborne) to
		-- lift off next tick, and that gate only exists on the suspension path. On the legacy fallback
		-- the kart re-grounds immediately and burns the whole chain in three ticks of flicker.
		if
			state.simSusp
			and (state.jumpBouncesLeft or 0) > 0
			and (state.jumpBounceImpulse or 0) > BALLISTIC_MIN_VY
		then
			-- Pogo: touchdown RE-LAUNCHES instead of ending the hop, each bounce weaker than the last.
			-- GroundedStep just nil'd airHorizontalVel (grounded, velocity lives as the scalar pair), so
			-- the air branch would re-launch with ZERO horizontal momentum and then re-derive a heading
			-- from noise — which is how a bounce ended up going BACKWARDS. Rebuild the vector from the
			-- scalar pair GroundedStep just finalised, so the bounce keeps travelling the way the kart
			-- actually is. Signed: a genuinely reversing kart keeps reversing.
			--
			-- The impulse guard matters: bouncing below the ballistic threshold leaves the kart with no
			-- lift, so it re-grounds next tick and burns another bounce — the whole chain in 3 ticks of
			-- onGround flicker and no visible hop.
			state.jumpBouncesLeft = (state.jumpBouncesLeft :: number) - 1
			-- groundVel3D is the ramp-TILTED vector GroundedStep just stored, and the same source a
			-- normal takeoff seeds from — so the two launch paths can't drift apart. A flat
			-- re-derivation over-injects horizontal speed by 1/cos(slope) on a ramp.
			local gv = state.groundVel3D or (forwardFromYaw(state.velDirAngle) * state.velocity)
			state.airHorizontalVel = Vector3.new(gv.X, 0, gv.Z)
			state.verticalVel = math.max(state.verticalVel or 0, state.jumpBounceImpulse :: number)
			state.jumpBounceImpulse = (state.jumpBounceImpulse :: number) * (state.jumpBounceDecay or 0.6)
			state.onGround = false
			-- NOT justLeftGround: line 177 recomputes it to false next tick anyway (prevGrounded is now
			-- false), and if it did survive, AirborneStep's takeoff block would overwrite the seed above
			-- from groundVel3D and reset the ramp/normal tracking mid-chain.
		else
			-- Jump trick is cosmetic, no landing boost; the flip window was already ended above so
			-- ChassisTilt settles upright on touchdown.
			state.gravityScale = nil
			state.gravityScaleUntil = nil
			state.airControl = nil
			state.airControlUntil = nil
			state.airSpeedFloor = nil
			state.airSpeedFloorUntil = nil
			state.airSpeedFloorTarget = nil
			state.airSpeedFloorRate = nil
			state.balloonTiltUntil = nil
			state.cameraFollowAirUntil = nil
			state.fallGravityScale = nil
			state.jumpBouncesLeft = nil
			state.jumpBounceImpulse = nil
			state.jumpBounceDecay = nil
		end
	end
	state.surfaceName = surface.surfaceName

	-- Velocity-change diagnostic. Slide source actually changes velocity so it's
	-- blamed first; push source is shown separately so push loops aren't conflated
	-- with slowdown.
	local postVel = state.velocity
	local dv = postVel - preTickVel
	state.velocityDelta = dv
	local reason: string? = nil
	if dv < -0.5 then
		if state.wallSlideSource ~= nil then
			reason = "wall:" .. (state.wallSlideSource :: string)
		elseif state.collidedThisTick or state.bounceStunTicksRemaining > 0 then
			reason = "kart-hit"
		elseif input.brake then
			reason = "brake"
		elseif (surface.speedMult or 1) < 1 or (surface.accelMult or 1) < 1 then
			reason = string.format("offroad(sp=%.2f,acc=%.2f)",
				surface.speedMult or 1, surface.accelMult or 1)
		elseif not input.throttle then
			reason = "coast"
		else
			reason = "drag"
		end
	end
	state.stopReason = reason

	if reason and DebugFlags.read("STOP_LOG") then
		local n = state.wallContactNormal or Vector3.zero
		local dist = state.wallContactDist or 0
		local farTag = if dist > 6 then string.format(" **FAR(%.1f)**", dist) else ""
		Log.printf(
			"[STOP] tick=%d v=%.1f→%.1f dv=%+.2f reason=%s slide=%s push=%s part=%s d=%.1f%s wallN=(%.2f,%.2f,%.2f) yaw=%.0fdeg vDir=%.0fdeg",
			input.tick, preTickVel, postVel, dv, reason,
			state.wallSlideSource or "-",
			state.wallPushSource or "-",
			state.wallContactPart or "-",
			dist, farTag,
			n.X, n.Y, n.Z,
			math.deg(state.yaw), math.deg(state.velDirAngle))
	end
end

return Integrator
