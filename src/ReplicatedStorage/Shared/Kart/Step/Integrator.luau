--!strict
--@title: Integrator
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Pure kinematic integrator. Two branches per tick: GROUNDED and AIRBORNE.

	GROUNDED
	========
	Longitudinal velocity from throttle/brake/coast updates a scalar v.
	Motion direction is state.velDirAngle (= state.yaw outside drift and
	outside the wall snap). motionVec = forwardFromYaw(velDirAngle) * v * dt.

	Wall response (driven by two contact sources):
	  - sweep:       forward Blockcast against motionVec. Detects walls
	                 the kart is moving into. Yields an exact surface
	                 normal in sweep.planeNormal.
	  - WallProbe:   8 horizontal raycasts from kart center (kart-local
	                 forward/back/sides/diagonals) at body height, each
	                 reaching just past the kart envelope. Each hit with
	                 a wall-tilted normal is a Contact. Probe is run at
	                 the pre-motion pose (preContacts), at the post-move
	                 position (postContacts), and again after yaw rotation
	                 to drive the rotation-overlap loop. Replaces the
	                 old GetPartsInPart -> isWallPart -> wallNormalForPart
	                 chain that was fooled by MeshPart AABBs.
	The wall response then runs:
	  1. slideAlongWall(motionVec, wallNormal) projects motion onto the
	     wall plane, dropping the into-wall component.
	  2. Head-on collapse: if slide retained < WallSlideCollapseFraction
	     (0.4 default) of the original magnitude, totalMove := 0. The
	     kart stops dead instead of vibrating perpendicular to the wall.
	  3. Post-motion slide projects totalMove against any second wall
	     (tighter 5% collapse threshold for double-wall freeze).
	  4. velDirAngle snap: when a single-wall slide actually redirected
	     motion, velDirAngle := slide direction. Preserves slide
	     magnitude through the velocity projection at end-of-tick.
	     Skipped at corners (2+ walls) to keep player's intended
	     direction stable.
	  5. Wall-steer: when the player isn't actively steering, yaw
	     exponentially eases toward wall-parallel with WallSteerTau
	     (0.35s). Gated on motion attempted; idle karts don't oscillate.
	  6. Wall-pinned steer override: when wallHitFlag is set, the
	     player's steer input bypasses Steering.yawRateMagAt's speed
	     gate and uses LowSpeedYawRate. Without this, slide-induced low
	     velocity zeroes the speed-gated rampGate and player steer has
	     no authority.

	Yaw then integrates from player steer (rate * DriftYawMultiplier if
	drifting). DriftMaxSlipAngle bounds yaw - velDirAngle. Translation-
	overlap and rotation-clip overlap-and-push loops escape any
	penetration left by the slide. RAMP-tagged parts are filtered from
	the wall set so the kart drives over ramps regardless of angle.

	velocity at end of tick = horizMove . forwardFromYaw(velDirAngle) / dt.
	Combined with the snap above, this preserves glancing-hit speed and
	naturally zeroes head-on hits.

	AIRBORNE
	========
	Throttle/brake inert (preserves momentum). Yaw rate scaled by
	AirYawRateMultiplier. Horizontal velocity captured at takeoff in
	airHorizontalVel and decoupled from yaw -- rotating mid-air does NOT
	change trajectory. Gravity advances verticalVel each tick. Single
	Blockcast on combined horizontal + vertical motion. Wall hits
	(|n.Y| <= 0.7) slide horizontally and re-aim airHorizontalVel along
	the slide; floor/ceiling hits (|n.Y| > 0.7) cancel verticalVel and
	preserve horizontal remainder.

	justLeftGround set on grounded->airborne transition; consumed by the
	air branch this same tick to compute ramp launch verticalVel.
	Forward axis is the kart Body's local -X (mesh visual front).

	Debug flags read via DebugFlags ("Kart_<NAME>" workspace attributes):
	PHASE_LOG, SLOPE_LOG, STATE_LOG, OVERLAP_LOG, SLOPE_ENTRY, WALL_LOG.
	All default off. PHASE_LOG and ground/landing prints also fire when
	workspace.KartGroundDebug attribute is true. Toggle live e.g.:
	workspace:SetAttribute("Kart_WALL_LOG", true).
]]

local CollectionService = game:GetService("CollectionService")
local Types = require(script.Parent.Parent.Types)
local KartConfigs = require(script.Parent.Parent.KartConfigs)
local MathUtil = require(script.Parent.Parent.MathUtil)
local DebugFlags = require(script.Parent.Parent.DebugFlags)
local KartStepShared = require(script.Parent.KartStepShared)
local GroundedStep = require(script.Parent.GroundedStep)
local AirborneStep = require(script.Parent.AirborneStep)

local Integrator = {}

-- The grounded/airborne per-tick branches now live in GroundedStep / AirborneStep
-- (sharing constants + helpers via KartStepShared). This file keeps the top-of-step
-- bookkeeping, the branch dispatch, and the post-step finalize. These aliases are
-- the shared names the remaining top/post code still references.
local forwardFromYaw = MathUtil.forwardFromYaw
local STEER_RESPONSE_RATE = KartStepShared.STEER_RESPONSE_RATE
local WALL_RIDE_TAG = KartStepShared.WALL_RIDE_TAG
local WALL_RIDE_GRACE_TICKS = KartStepShared.WALL_RIDE_GRACE_TICKS
local groundDebugEnabled = KartStepShared.groundDebugEnabled
local wallRideLogEnabled = KartStepShared.wallRideLogEnabled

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
	-- Capture last tick's wall-contact bit before clearing -- used by the
	-- DEBUG_WALL_LOG filter so the [WALL] line continues firing on the tick
	-- after contact ends (useful for diagnosing "did the kart actually leave
	-- the wall this frame, or just stop registering").
	local prevWallHitFlag = state.wallHitFlag

	-- Ability-driven runtime size scale (Mini Mode etc). Auto-expires on
	-- timer so abilities don't need a separate "restore" RPC. When scale
	-- is in effect we also shrink RestingYOffset so the smaller kart sits
	-- ON the road instead of hovering at full-size ground clearance.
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
	if state.cameraFollowAirUntil and os.clock() > state.cameraFollowAirUntil then
		state.cameraFollowAirUntil = nil
	end
	local sizeScale = state.hitboxScale or 1
	local halfL = stats.KartHalfLength * sizeScale
	local halfW = stats.KartHalfWidth * sizeScale
	local halfH = stats.KartHalfHeight * sizeScale
	local restingYOffset = stats.RestingYOffset * sizeScale
	state.wallHitFlag = false
	state.wallSlideSource = nil
	state.wallPushSource = nil
	state.wallResponseAmount = 0
	state.wallContactPart = nil
	state.wallContactNormal = nil
	state.wallContactDist = nil
	state.pendingImpulse = Vector3.zero
	state.pendingSeparation = Vector3.zero
	state.collidedThisTick = false
	if state.bounceStunTicksRemaining > 0 then
		state.bounceStunTicksRemaining -= 1
	end

	-- Snapshot pre-step pose. Used by the air branch's wallStuck rollback
	-- (grounded no longer rolls back — see end-of-step block).
	local prevPosition = state.position
	local prevYaw = state.yaw
	local prevVelDirAngle = state.velDirAngle
	local preTickVel = state.velocity
	local wallStuck = false
	local prevGrounded = state.onGround
	local grounded = surface.onGround
	-- Ground-sticking: if we were grounded last tick and the surface query
	-- still finds ground close enough, force grounded this tick too. Prevents
	-- micro-airborne transitions over road bumps (where the kart's Y rises
	-- briefly past GroundContactEpsilon and the surface query says "airborne"
	-- — which then fires the air-branch ramp launch on landing = hop). Real
	-- jumps (positive verticalVel from intentional launch) bypass this.
	local STICK_GROUND_THRESHOLD = 3.0
	if not grounded and prevGrounded and surface.groundY ~= nil then
		local kartGroundDelta = state.position.Y - (surface.groundY + restingYOffset)
		local notLaunched = math.abs(state.verticalVel or 0) < 5.0
		if kartGroundDelta < STICK_GROUND_THRESHOLD and notLaunched then
			grounded = true
		end
	end
	state.justLeftGround = prevGrounded and not grounded
	if state.justLeftGround and groundDebugEnabled() then
		print(string.format(
			"[AIR-TRANSITION] tick=%d posY=%.3f vY=%.3f lastNormal=(%.3f,%.3f,%.3f) surface=%s",
			input.tick,
			state.position.Y,
			state.verticalVel or 0,
			state.lastGroundNormal.X, state.lastGroundNormal.Y, state.lastGroundNormal.Z,
			surface.surfaceName or "nil"
		))
	end

	local kartXPre = state.position.X
	local kartYPre = state.position.Y
	local kartZPre = state.position.Z
	local vYPre = state.verticalVel or 0

	if state.boostTimer > 0 then
		state.boostTimer = math.max(0, state.boostTimer - dt)
		if state.boostTimer == 0 then
			state.boostMagnitude = 0
		end
	end

	-- Direct, auto-centering steer (Rocket League feel): the smoothed steer eases
	-- toward the raw key and back to 0 the instant you release, so pressing A/D
	-- turns and letting go straightens the kart -- no held angle to counter-steer
	-- out of. Rate-limited so the onset isn't an instant snap. Raw input.steer is
	-- left as-is for drift-lock, side-FX, and the camera peek; only the yaw
	-- integration reads steerSmoothed.
	do
		local steerDelta = input.steer - state.steerSmoothed
		local maxStep = STEER_RESPONSE_RATE * dt
		if steerDelta > maxStep then
			steerDelta = maxStep
		elseif steerDelta < -maxStep then
			steerDelta = -maxStep
		end
		state.steerSmoothed = state.steerSmoothed + steerDelta
	end

	-- ── Wall-ride entry (grounded → cling) ────────────────────────────────
	-- Before committing to the grounded branch: if we're driving into a
	-- WallRide-tagged wall fast enough, convert to airborne THIS tick and seed
	-- the air-branch wall-ride. We do this here (not in the grounded wall
	-- response) so the existing, heavily-tuned grounded slide/stop logic is
	-- untouched — riding is purely additive. Inert unless the feature is on,
	-- a wall ahead is tagged, and it's steep enough. justLeftGround was already
	-- computed (as false, since we were grounded), so flipping grounded here
	-- does NOT trip the ramp-launch path — exactly what we want.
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
			-- Redirect momentum ALONG the wall (project out the into-wall part)
			-- and only commit if that along-wall speed clears the entry bar — so
			-- a glancing approach grabs on with its speed kept, while a dead
			-- head-on hit (along-wall ≈ 0) just does the normal wall stop. A
			-- small upward kick lifts the kart onto the face so it climbs the
			-- wall instead of skimming the floor and instantly re-landing.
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
					print(string.format("[WallRide] START (ground) v=%.1f along=%.1f wall=%s", state.velocity, alongSpeed, hit.Instance.Name))
				end
			end
		end
	end

	-- Dispatch the per-tick physics to the grounded or airborne branch module.
	-- ctx carries the top-of-step locals both branches read; each mutates state
	-- in place and returns wallStuck for the rollback below.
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

	if groundDebugEnabled() then
		local groundYStr = if surface.groundY then string.format("%.2f", surface.groundY) else "nil"
		print(string.format(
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
		))
	end

	-- Anti-tunneling rollback: if any overlap loop exhausted iterations
	-- without escape, the kart is jammed deeper than the push budget can
	-- recover. Revert position and yaw to pre-step values and kill velocity
	-- so the kart bonks the wall rather than tunneling through it; next
	-- tick's sweep can see the wall again because we're back outside it.
	if wallStuck then
		if grounded then
			-- Grounded: NO rollback. The overlap-push at end-of-step has
			-- already moved the kart outward along wall normals as far as the
			-- iteration budget allowed; committing that position is strictly
			-- safer than reverting to a prevPosition that may itself be
			-- inside a wall (= the "snap-back / teleport" feel). If the kart
			-- ends up briefly inside geometry, next tick's overlap-push
			-- continues escaping from there. Velocity untouched so the
			-- player's brake/reverse input compounds across ticks.
		else
			-- Airborne: revert X/Z so the kart doesn't tunnel, but KEEP Y and
			-- verticalVel so gravity still pulls it down. We do NOT revert yaw
			-- here -- the player's steer must land so they can rotate away from
			-- the wall.
			--
			-- Crucially we PRESERVE airHorizontalVel instead of zeroing it.
			-- Under air control (BalloonBoost) the bend block above re-aims
			-- horizontal velocity toward yaw, but only when horzSpeed > 0.1.
			-- Zeroing it left nothing to redirect, so a kart that flew into a
			-- wall mid-float was pinned forever -- gravity is cut, so it never
			-- descended past the wall, and every tick wiped the momentum the
			-- player was trying to build to fly out. Keeping the magnitude lets
			-- steering rotate the velocity off the wall over a few ticks until
			-- the sweep clears and the kart slides free.
			state.position = Vector3.new(prevPosition.X, state.position.Y, prevPosition.Z)
			state.velDirAngle = prevVelDirAngle
		end
		state.wallHitFlag = true
	end

	state.onGround = grounded
	-- Landing ends any active air-float modifiers (BalloonBoost / Jump) right
	-- away instead of lingering to their timers: the nose-down balloon tilt,
	-- cut gravity, air-control and air-camera all stop the instant we touch
	-- down. These fields are only set while airborne by those abilities
	-- (cameraFollowAir is shared with Jump, which also wants the camera back on
	-- landing), so clearing on the airborne->grounded edge is safe.
	if grounded and not prevGrounded then
		-- Jump trick is purely cosmetic -- NO landing boost. Just end the flip
		-- window so ChassisTilt settles upright the instant we touch down.
		state.jumpTrickUntil = nil
		state.gravityScale = nil
		state.gravityScaleUntil = nil
		state.airControl = nil
		state.airControlUntil = nil
		state.balloonTiltUntil = nil
		state.cameraFollowAirUntil = nil
	end
	state.surfaceName = surface.surfaceName

	-- Velocity-change diagnostic. Slide source (sweep/preOv/postOv/air-sweep)
	-- actually changes velocity -> blamed first. Push source is shown
	-- separately in the HUD so the user can see when push loops fired
	-- without conflating them with slowdown.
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
		print(string.format(
			"[STOP] tick=%d v=%.1f→%.1f dv=%+.2f reason=%s slide=%s push=%s part=%s d=%.1f%s wallN=(%.2f,%.2f,%.2f) yaw=%.0fdeg vDir=%.0fdeg",
			input.tick, preTickVel, postVel, dv, reason,
			state.wallSlideSource or "-",
			state.wallPushSource or "-",
			state.wallContactPart or "-",
			dist, farTag,
			n.X, n.Y, n.Z,
			math.deg(state.yaw), math.deg(state.velDirAngle)))
	end
end

return Integrator
