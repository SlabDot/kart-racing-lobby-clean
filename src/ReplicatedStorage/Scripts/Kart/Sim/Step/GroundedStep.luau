--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: GroundedStep
--[[@description: Integrator's grounded per-tick branch: throttle/brake, drift yaw, collide-and-slide motion + wall-steer + depenetration, wall-bounce + kart-contact, surface sit. ]]

local S = require(script.Parent.KartStepShared)
local Log = require(script.Parent.Parent.Parent.Parent.Log)
local forwardFromYaw = S.forwardFromYaw
local MathUtil = S.MathUtil
local Wallcast = S.Wallcast
local WallProbe = S.WallProbe
local Steering = S.Steering
local DebugFlags = S.DebugFlags
local LiveAttr = S.LiveAttr
local DriftTune = S.DriftTune
local SPIN_STEER_MULT = S.SPIN_STEER_MULT
local ACCEL_LAUNCH_MULT = S.ACCEL_LAUNCH_MULT
local ACCEL_TOP_MULT = S.ACCEL_TOP_MULT
local pushDirFromContacts = S.pushDirFromContacts
local WallBounce = require(script.Parent.WallBounce)
local KartContact = require(script.Parent.KartContact)

-- Depenetration feel. Only correct penetration deeper than MIN_PEN (below is FP noise
-- / just resting against a wall), and push JUST clear of the surface (+SKIN) rather
-- than a fixed floor: a fixed min push overshoots a shallow contact and pops the kart
-- off the wall every tick, which reads as stutter while you lean on it. MIN_PEN is
-- kept small so a wall crept into at a corner is corrected before it can tunnel.
local WALL_EVICT_MIN_PEN = 0.02
local WALL_EVICT_SKIN = 0.03

-- Wheel-mount inset for the suspension legs. MUST match SurfaceFollow's WHEEL_RATIO so the
-- spring lever arms line up with the wheels surface.wheelGroundY was sampled at (else the
-- synthesized tilt wouldn't match the real ramp slope).
local SUSP_WHEEL_RATIO = 0.7

-- Ease rate (seconds) for state.smoothNormal, the GEOMETRY collision normal that the wall sweep
-- and ramp-rollback steer off. Decoupled from the cosmetic body tilt so a laggy/overshooting
-- visual spring can't move the collision volume. The lag also rejects single-tick seam spikes
-- and holds the box ramp-tilted across a crest seam. Tune via Kart_SuspNormalTau.
local NORMAL_SMOOTH_TAU = 0.08

-- The spring may never fling the body UP faster than the ground is rising + this margin. On flat
-- ground (groundVel~0) that caps upward heave near zero, so a landing/curb/wall-base slam can't
-- launch the kart airborne (the "lands, goes up, lands, goes up, then loses it" bounce). On a climb
-- the cap is the ground's rise rate, so ramp tracking is unaffected; ramp LAUNCHES use the separate
-- ramp-launch velocity, not this. Downward motion (settling) is never capped. Kept UNDER the
-- takeoff/stick-band threshold (5) so the mirrored verticalVel can't trip jumpArc on flat ground.
local HEAVE_UP_MARGIN = 3

-- Surface speed caps ease DOWN, snap UP (multiplier units per second). A raw switch
-- drops the cap the tick a wheel crosses onto grass and OverspeedDecay then hauls the
-- kart down to it in half a second, which reads as a brake tap rather than a surface.
-- Rises apply instantly so boost surfaces stay punchy and leaving the grass doesn't
-- gate the recovery -- climbing back is already accel-limited. Tune via
-- Kart_SurfaceMultFallRate.
local SURFACE_MULT_FALL_RATE = 0.15

-- Live suspension tuning override (per-authority: own kart reads the client's attr, bots read
-- the server's). Absent -> the frozen stat. Same pattern as Kart_SuspGroundTau.
local function readSuspNum(attr: string, default: number): number
	return LiveAttr.num(attr, default)
end

local GroundedStep = {}

-- Mutates `state` in place; returns wallStuck (an overlap loop exhausted its
-- budget) for the caller's anti-tunneling rollback. `ctx` = top-of-step locals.
function GroundedStep.run(state, input, surface, stats, dt, world, ctx): boolean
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
	-- Genuinely grounded = not wall-riding. Clear stale ride state so a ride that
	-- touched down doesn't block re-entry on the next wall. (A fresh grounded→ride
	-- entry runs before this branch and flips grounded=false, never reaching here.)
	if state.wallRideActive then
		state.wallRideActive = false
		state.wallRideNormal = nil
		state.wallRideGrace = 0
	end

	-- Geometry-driven collision normal, eased from the LIVE footprint normal (the wheel raycasts)
	-- and decoupled from the cosmetic body tilt (lastGroundNormal = the pitch/roll spring). The
	-- wall sweep and ramp-rollback below steer off THIS, so the springy visual tilt -- laggy or
	-- overshooting while climbing -- never moves the collision volume. Hold on a partial/absent
	-- sample so a spike can't swing it; the ease lag is also the crest-seam ramp-tilt hold.
	do
		local liveNormal = if surface.groundNormal and not surface.partialHit then surface.groundNormal else nil
		if liveNormal then
			local tau = readSuspNum("Kart_SuspNormalTau", NORMAL_SMOOTH_TAU)
			local a = if tau > 0 then 1 - math.exp(-dt / tau) else 1
			local blended = state.smoothNormal + (liveNormal - state.smoothNormal) * a
			state.smoothNormal = if blended.Magnitude > 1e-4 then blended.Unit else liveNormal
		end
	end
	if DebugFlags.read("SLOPE_ENTRY") then
		local prevGNY = state.lastGroundNormal.Y
		local currGNY = if surface.groundNormal then surface.groundNormal.Y else 1
		if prevGNY < 0.999 or currGNY < 0.999 then
			local marker
			if prevGNY >= 0.999 and currGNY < 0.999 then
				marker = " ENTRY"
			elseif prevGNY < 0.999 and currGNY >= 0.999 then
				marker = " EXIT"
			else
				marker = ""
			end
			Log.printf(
				"[SLOPE-DBG] tick=%d v=%.2f currGnY=%.4f prevGnY=%.4f groundY=%.3f posY=%.3f surface=%s speedMult=%.2f accelMult=%.2f%s",
				input.tick, state.velocity, currGNY, prevGNY,
				surface.groundY or 0, state.position.Y,
				surface.surfaceName or "?",
				surface.speedMult, surface.accelMult, marker
			)
		end
	end

	local targetSpeedMult = surface.speedMult
	local speedMult = state.surfaceSpeedMult or targetSpeedMult
	if targetSpeedMult >= speedMult then
		speedMult = targetSpeedMult
	else
		local rate = readSuspNum("Kart_SurfaceMultFallRate", SURFACE_MULT_FALL_RATE)
		speedMult = math.max(targetSpeedMult, speedMult - rate * dt)
	end
	state.surfaceSpeedMult = speedMult
	local accelMult = surface.accelMult
	local coinFactor = 1 + state.coins * stats.CoinTopSpeedBonusPerCoin
	local boostBonus = if state.boostTimer > 0
		then math.max(state.boostMagnitude * (state.boostRamp or 1), state.boostFloor or 0)
		else 0
	-- A nitro or panel boost propels the kart forward on its own (routed through the throttle
	-- accelerate branch toward the boosted topSpeed). A DRIFT RELEASE does not -- it only raises the
	-- cap; see the accel curve below.
	local boosting = state.boostTimer > 0
	-- Sustain-boost eligibility uses the non-boosted cap so a panel boost can't move
	-- the threshold and fail an already-qualified driver. Gate (forward throttle, no
	-- drift, speed >= threshold) counts sustainTimer up; past SustainBoostHoldTime the
	-- bonus ramps up toward SustainBoostMagnitude. Any gate break resets the timer and
	-- ramps the bonus down (faster than up). Skipped in air so brief hops freeze rather
	-- than reset both.
	local naturalTopSpeed = stats.BaseTopSpeed * coinFactor * speedMult
	local sustainHold = stats.SustainBoostEnabled
		and state.bounceStunTicksRemaining == 0
		and input.throttle and not input.brake
		and not state.drift
		and state.velocity >= stats.SustainBoostSpeedThreshold * naturalTopSpeed
	if sustainHold then
		state.sustainTimer = state.sustainTimer + dt
		if state.sustainTimer >= stats.SustainBoostHoldTime then
			state.sustainBonus = math.min(
				stats.SustainBoostMagnitude,
				state.sustainBonus + stats.SustainBoostRampUpRate * dt
			)
		end
	elseif not state.drift then
		state.sustainTimer = 0
		state.sustainBonus = math.max(0, state.sustainBonus - stats.SustainBoostRampDownRate * dt)
	end
	-- Drifting is the fast line, not a tax on it: the slide holds its earned sustain
	-- (frozen above, like airtime) and stacks a tier-scaled bonus on top. Mirrored in
	-- Kart/TopSpeed for the speedometer and the bots.
	local driftBonus = if state.drift
		then DriftTune.num(stats, "DriftTopSpeedBonus") + DriftTune.num(stats, "DriftTopSpeedBonusPerTier") * state.driftTier
		else 0
	local topSpeed = (stats.BaseTopSpeed + boostBonus + driftBonus + state.sustainBonus + state.catchupBonus) * coinFactor * speedMult
	local v = state.velocity
	-- Surface grip: scales how fast the kart bleeds/brakes to a stop. < 1 on loose
	-- surfaces (sand/ice) so you slide and take longer to stop; 1 on road.
	local surfFric = surface.frictionMult or 1
	-- Throttle curve: punchy at low speed, easing toward the cap.
	local speedFrac = if topSpeed > 1e-3 then math.clamp(math.abs(v) / topSpeed, 0, 1) else 0
	local accelCurve = ACCEL_LAUNCH_MULT + (ACCEL_TOP_MULT - ACCEL_LAUNCH_MULT) * speedFrac
	-- A DRIFT RELEASE (state.boostCapOnly) takes only DriftReleaseAccelBlend of the boost curve, and
	-- only with the gas held: a full swap made the shove continuous for anyone chaining corners --
	-- a second accelerator rather than a reward -- but none of it left a ceiling the kart could not
	-- climb to inside the boost's own duration, which is a reward on paper only. Nitro, panels and
	-- the rev launch still take the whole curve, throttle or not.
	local boostCurveShare = if not boosting
		then 0
		elseif not state.boostCapOnly then 1
		elseif input.throttle then DriftTune.num(stats, "DriftReleaseAccelBlend")
		else 0
	if boostCurveShare > 0 then
		-- A boost that only raises the cap is invisible from a standstill -- the kart
		-- climbs on the same curve, just further. Swap in the boost curve so nitro is a
		-- shove at any speed.
		local launch = stats.BoostAccelLaunchMult or ACCEL_LAUNCH_MULT
		local top = stats.BoostAccelTopMult or ACCEL_TOP_MULT
		-- Eased in on the SAME envelope as the cap. Raising the cap gently while snapping the shove on
		-- whole was only ever half a ramp: at racing speed the multiplier stepped 0.3 -> 1.8 in one
		-- frame, which is the "sudden" in a drift release. boostRamp is 1 for every other boost, so
		-- nitro and panels still land as a kick.
		accelCurve += (launch + (top - launch) * speedFrac - accelCurve) * (state.boostRamp or 1) * boostCurveShare
	end
	local accel = stats.BaseAccel * accelMult * accelCurve * (1 + state.catchupAccel)
	if state.drift then
		accel = accel * DriftTune.num(stats, "DriftAccelMult")
	end

	-- CutTheBrakes: while brakesCut is set, brake input is dead -- the kart only
	-- coasts down via rolling friction, never hard-brakes or reverses. Throttle
	-- still wins if both held.
	local braking = input.brake and not state.brakesCut
	-- Mirrors the accelerate branch below: a boost that isn't being applied this tick shouldn't be
	-- advertised either. Stun, Space, S and (for a cap-only release) being off the gas all mean the
	-- kart is coasting or reversing, and flames out the back of a reversing kart is the complaint.
	state.boostActive = boosting
		and state.bounceStunTicksRemaining == 0
		and not input.slow
		and not braking
		and (input.throttle or not state.boostCapOnly)

	if state.bounceStunTicksRemaining > 0 then
		-- Throttle/brake muted during post-collision stun so the knockback is visible.
		if v > 0 then
			v = math.max(0, v - stats.RollingFriction * surfFric * dt)
		elseif v < 0 then
			v = math.min(0, v + stats.RollingFriction * surfFric * dt)
		end
	elseif input.slow then
		-- Space = brake with PRIORITY over throttle: ease to 0 and hold (no reverse).
		-- Winning over W means holding W + Space at a stop is a burnout (gas fights
		-- the held brake; kart stays planted and revs via state.revActive).
		if v > 0 then
			v = math.max(0, v - stats.BrakeAccel * surfFric * dt)
		elseif v < 0 then
			v = math.min(0, v + stats.BrakeAccel * surfFric * dt)
		end
	-- `boosting` opens this branch with no throttle held, so a nitro or a panel carries you even off
	-- the gas -- that is what makes them a shove. A DRIFT RELEASE must not: it is a ceiling, and a
	-- ceiling that drives the kart by itself is the same free acceleration by another name. Off the
	-- throttle a released drift now coasts exactly like no boost at all; the raised cap only means
	-- there is room left when you get back on it.
	elseif (input.throttle or (boosting and not state.boostCapOnly)) and not braking then
		if math.abs(v) < 1e-3 then
			state.velDirAngle = state.yaw
		end
		local fwdYaw = forwardFromYaw(state.yaw)
		local fwdMotion = forwardFromYaw(state.velDirAngle)
		local cosSlip = fwdYaw.X * fwdMotion.X + fwdYaw.Z * fwdMotion.Z
		if v < -1e-3 then
			-- Throttle out of a reverse is a turn-around, not engine accel: at BaseAccel the kart
			-- keeps travelling backwards for the best part of two seconds with W held. Coming out
			-- of a reverse pivot (revPivotUntil) it bites far harder still. v crosses zero on its
			-- own from here -- no clamp, no snap -- so the kart rolls through the reversal.
			local turnAround = if state.revPivotUntil ~= nil and os.clock() < (state.revPivotUntil :: number)
				then DriftTune.num(stats, "ReversePivotExitAccel")
				else stats.BrakeAccel * surfFric
			v = v + turnAround * dt
		elseif v > 1e-3 and cosSlip < 0 then
			-- Motion is backward of yaw (post-bounce): throttle decelerates v toward 0
			-- instead of adding speed in the bounce direction. At v=0 the block above
			-- snaps velDirAngle to yaw so the next tick accelerates forward.
			v = math.max(0, v - accel * dt)
		elseif v < topSpeed then
			v = math.min(topSpeed, v + accel * dt)
		elseif v > topSpeed then
			v = math.max(topSpeed, v - stats.OverspeedDecay * dt)
		end
	elseif braking and not input.throttle then
		if v > 0 then
			v = math.max(0, v - stats.BrakeAccel * surfFric * dt)
		else
			v = math.max(-DriftTune.num(stats, "ReverseTopSpeed"), v - stats.ReverseAccel * dt)
		end
	elseif input.throttle and braking then
		if v > 0 then
			v = math.max(0, v - stats.BrakeAccel * surfFric * dt)
		else
			v = math.min(0, v + stats.BrakeAccel * surfFric * dt)
		end
	else
		if v > 0 then
			v = math.max(0, v - stats.RollingFriction * surfFric * dt)
		elseif v < 0 then
			v = math.min(0, v + stats.RollingFriction * surfFric * dt)
		end
		-- Ramp rollback: gravity along the slope (g*sin(theta)) projected onto
		-- velDirAngle (the 1D axis velocity lives on). The angle threshold gates
		-- micro-geometry false-positives so a stopped kart doesn't seismograph.
		-- Under sim-suspension, read the geometry collision normal (smoothNormal, eased from
		-- the raycasts -- a single seam-spike can't inject velocity, and it's the REAL slope
		-- not the springy body tilt) and require the slope to persist RampSlopePersistTicks.
		local gn = if state.simSusp then state.smoothNormal else surface.groundNormal
		local persistOk = (not state.simSusp) or (state.rampSlopeTicks >= stats.RampSlopePersistTicks)
		if gn and persistOk then
			local slopeAngle = math.acos(math.clamp(gn.Y, -1, 1))
			if slopeAngle > stats.RampRollbackMinAngle then
				local horizN = Vector3.new(gn.X, 0, gn.Z)
				if horizN.Magnitude > 1e-3 then
					local downSlope = horizN.Unit
					local motionDir = forwardFromYaw(state.velDirAngle)
					local along = downSlope.X * motionDir.X + downSlope.Z * motionDir.Z
					-- Multiplier 1.0 is a FRICTIONLESS slope: pull = g*sin(theta) with nothing opposing
					-- it. At g=175 that is 109 studs/s^2 on a 39deg ramp against ~26 of engine accel,
					-- so anything past ~8.5deg is unclimbable and the kart just slides back down. Real
					-- tyres hold far more than that. Live Kart_RampRollbackMult so it can be dialed
					-- without a resync; 0 = no rollback, 1 = the old frictionless pull.
					local rbMult = LiveAttr.num("Kart_RampRollbackMult", stats.RampRollbackMultiplier)
					local accel = stats.Gravity * math.sin(slopeAngle) * rbMult
					v = v + accel * along * dt
				end
			end
		end
	end

	-- Motion direction is velDirAngle (= yaw outside drift, lags yaw during drift).
	-- The solver's cframe stays at yaw because the BODY box is yaw-aligned
	-- regardless of slip; only the sweep direction shifts.
	-- Drive ALONG the ground plane, not flat-horizontal: a horizontal motion vector on a
	-- ramp has an into-surface component the collide-and-slide absorbs every tick (a silent
	-- walkable slide, wallHit=false), bleeding speed until the kart stalls and can't climb.
	-- Tilting onto the ground normal removes that component so the kart climbs at full speed;
	-- final Y is still set by the ground-resting snap, so this only steers the sweep.
	-- Tilt the box to the STEEPER (lower Y) of the live footprint normal and the eased GEOMETRY
	-- normal (smoothNormal) -- NOT the cosmetic body tilt, so the collision volume never follows
	-- the springy visual tilt. At a ramp BASE the live normal leads (steeper), so the box hugs the
	-- incline the instant the front wheels touch it instead of punching its flat leading face
	-- into the rise. At a CREST (ramp -> separate flat part) the live normal flattens early;
	-- keeping the lagging smoothed (still ramp-steep) normal holds the box ramp-tilted so its
	-- step-lifted bottom rides OVER the seam between the two parts instead of dropping onto it
	-- and reading it as a wall. Live is skipped when the sample is partial/absent (jitter guard).
	local smoothN = state.smoothNormal
	local liveN = if surface.groundNormal and not surface.partialHit then surface.groundNormal else nil
	local driveNormal = if liveN and liveN.Y < smoothN.Y then liveN else smoothN
	local forwardPre = forwardFromYaw(state.velDirAngle)
	local gnDrive = driveNormal
	local surfForward = forwardPre - gnDrive * forwardPre:Dot(gnDrive)
	surfForward = if surfForward.Magnitude > 1e-4 then surfForward.Unit else forwardPre
	local motionVec = surfForward * v * dt

	-- Pre-sweep eviction. The collide-and-slide Blockcast IGNORES any wall the volume
	-- STARTS inside, so once the kart has crept a hair into a wall (slow W-nudging, a
	-- rotated corner) the sweep reports "clear" and drives straight through -- and since
	-- it found no hit, wallHitFlag stays false and the post-move push never fires to
	-- correct it. Self-reinforcing => a clean tunnel. Push out of any real penetration
	-- HERE first, every tick, so the sweep always starts clear. Gated on actual
	-- penetration (not a graze) so hugging/wall-steer along a wall is left untouched;
	-- a no-op in open air (WallProbe hits nothing).
	-- Server bots (stats.SimLiteWalls): this 8-ray probe every tick is most of what open-road driving
	-- costs, and it exists to catch slow creep INTO a wall -- a state that develops over many ticks.
	-- Away from any recent wall contact a bot probes every 4th tick instead; contact (this tick's
	-- grace or last tick's flag) restores the full-rate eviction the sweep depends on.
	local liteEvictSkip = stats.SimLiteWalls == true
		and not prevWallHitFlag
		and not state.wallHitFlag
		and (state.wallTouchGraceTicks or 0) <= 0
		and (input.tick or 0) % 4 ~= 0
	if not liteEvictSkip then
		local px, pz = state.position.X, state.position.Z
		local evicted = false
		for _ = 1, 4 do
			local contacts = WallProbe.probeAll(Vector3.new(px, state.position.Y, pz), state.yaw, stats, rcParams, overlapParams)
			local pen = WallProbe.maxPenetration(contacts)
			if #contacts == 0 or pen <= WALL_EVICT_MIN_PEN then
				break
			end
			-- Sum of ALL contact normals: at an inside corner this is the diagonal out
			-- of BOTH faces, so pushing along it clears the side wall too (no ping-pong).
			local pushDir = pushDirFromContacts(contacts, Vector3.zero)
			if pushDir.Magnitude < 1e-3 then
				break
			end
			local step = math.min(pen + WALL_EVICT_SKIN, S.WALL_PUSH_MAX_PER_ITER)
			px += pushDir.X * step
			pz += pushDir.Z * step
			evicted = true
			state.wallPushSource = "pre-sweep"
			state.wallResponseAmount = (state.wallResponseAmount or 0) + step
		end
		-- Don't raise wallHitFlag here: a quiet un-embed shouldn't trip wall-steer /
		-- velocity re-projection (that jitters yaw); the sweep below flags a real hit.
		if evicted then
			state.position = Vector3.new(px, state.position.Y, pz)
		end
	end

	-- Collide-and-slide: sweep the body along the motion; leftover motion slides
	-- along whatever it hits. Ramps redirect uphill (walkable normals), walls
	-- strip the into-wall component, sub-climb geometry sits below the volume.
	-- Vertical stays owned by the surface follow below (motionVec.Y == 0).
	-- driveNormal tilts the swept volume to the slope the kart rides (the LIVE
	-- footprint normal, so at a ramp seam the box pitches WITH the kart the instant
	-- the front wheels touch it, instead of digging its leading face into the incline).
	local solvedPos, moveRes = Wallcast.moveAndSlide(state.position, state.yaw, motionVec, stats, rcParams, driveNormal)
	local totalMove = solvedPos - state.position
	local wallNormal = moveRes.wallNormal

	if wallNormal then
		state.wallHitFlag = true
		state.wallSlideSource = "sweep-slide"
		if moveRes.wallInstance then
			state.wallContactPart = moveRes.wallInstance.Name
		end
		state.wallContactNormal = wallNormal
		state.wallResponseAmount = (state.wallResponseAmount or 0) + (totalMove - motionVec).Magnitude
		-- Closing speed into the wall = pre-tick velocity projected onto the (outward)
		-- wall normal. A head-on ram is large; a glancing scrape along the wall is ~0.
		-- Presentational only -- the impact FX/sound threshold reads it so a graze
		-- stays silent while a real slam thuds.
		local preFwd = forwardFromYaw(prevVelDirAngle)
		local approach = -(preFwd.X * wallNormal.X + preFwd.Z * wallNormal.Z) * preTickVel
		state.wallImpactSpeed = math.max(0, approach)
		-- ~0.3s of steer authority after contact (see the pinned-steer override below):
		-- the contact flag itself only exists on ticks the sweep touches, which needs a
		-- motion attempt — a kart sitting nose-in with no throttle would never get it.
		state.wallTouchGraceTicks = 18
	end

	-- velDirAngle snap to the slide direction: preserves slide magnitude through
	-- the end-of-tick velocity projection (else velocity drops to v*sin^2(angle)
	-- on glancing hits). Forward motion only — for v<0, atan2(move) is
	-- velDir+180, which sign-flips the (velDir, v) encoding and wedges.
	local horizMoveVec = Vector3.new(totalMove.X, 0, totalMove.Z)
	if wallNormal and v > 0 and horizMoveVec.Magnitude > 1e-3
		and (horizMoveVec - Vector3.new(motionVec.X, 0, motionVec.Z)).Magnitude > 1e-3
	then
		state.velDirAngle = math.atan2(horizMoveVec.Z, -horizMoveVec.X)
	end

	-- No auto wall-steer: walls redirect MOTION (the slide + WallBounce), never yaw.
	-- Facing stays the player's through every contact; the wall-pinned override below
	-- only amplifies the player's OWN steer so a pinned kart can still turn away.

	local newX = state.position.X + totalMove.X
	local newZ = state.position.Z + totalMove.Z

	local yawRateBase = Steering.computeYawRate(state, input, stats)
	local yawRate = yawRateBase
	-- Drift+Nitro spinning boost is controllable: steers freely (not drift-locked)
	-- with extra authority. velDirAngle is NOT snapped to yaw, so the surge keeps
	-- going where you were moving and curves toward where you point.
	local spinControl = state.driftSpinUntil ~= nil
		and os.clock() < (state.driftSpinUntil :: number)
	if spinControl then
		yawRate = yawRateBase * SPIN_STEER_MULT
	elseif state.drift then
		-- Drift yaw: rate sign is driftDir (locked at hop), not input.steer. Live
		-- steer modulates magnitude via DriftSteer{Inward,Neutral,Outward}Mul to
		-- tighten/widen/straighten the arc without flipping the drift direction.
		local mag = Steering.yawRateMagAt(state.velocity, stats) * DriftTune.num(stats, "DriftYawMultiplier")
		-- Blend scales with steer MAGNITUDE, not just its sign: an analog stick (touch
		-- joystick, gamepad) held part-way has to land between neutral and full lock or
		-- a 10% tilt rotates as hard as a keyboard's ±1 and the slide is uncontrollable
		-- on a phone. Digital steer is already ±1, so desktop feel is unchanged.
		local amount = math.min(math.abs(input.steer), 1)
		local blend = DriftTune.num(stats, "DriftSteerNeutralMul")
		if amount >= 0.1 then
			local target = if input.steer * state.driftDir > 0
				then DriftTune.num(stats, "DriftSteerInwardMul")
				else DriftTune.num(stats, "DriftSteerOutwardMul")
			blend = blend + (target - blend) * amount
		end
		-- Reversing swaps which way the nose swings for a given key (Steering applies the
		-- same inversion outside drift), so a reverse slide has to follow it.
		local reverseSign = if state.velocity < -0.01 then -1 else 1
		yawRate = state.driftDir * mag * blend * reverseSign
	end
	-- Wall-pinned steer override. Head-on contact collapses velocity to ~0, which
	-- would zero Steering.yawRateMagAt's speed gate and leave no yaw authority, so
	-- force LowSpeedYawRate while in (or shortly after — wallTouchGraceTicks) wall
	-- contact + actively steering, letting the player pivot to reposition. Skipped in
	-- drift so DriftYawMultiplier stays the source of truth.
	local wallOverrideFired = false
	local wallPinned = state.wallHitFlag or (state.wallTouchGraceTicks or 0) > 0
	if wallPinned and not state.drift and math.abs(input.steer) > 0.05 then
		local pinnedRate = input.steer * stats.LowSpeedYawRate
		if math.abs(pinnedRate) > math.abs(yawRate) then
			yawRate = pinnedRate
			if DebugFlags.read("WALL_LOG") then
				wallOverrideFired = true
			end
		end
	end
	state.yaw = state.yaw - yawRate * dt

	-- Drift slip cap: if yaw amplification pushed slip past the cap, drag
	-- velDirAngle forward just enough to maintain it. (Outside drift, Tick.run
	-- keeps velDirAngle locked to yaw.)
	if state.drift then
		local slip = MathUtil.shortestArcDelta(state.yaw, state.velDirAngle)
		if math.abs(slip) > DriftTune.num(stats, "DriftMaxSlipAngle") then
			local sign = if slip > 0 then 1 else -1
			state.velDirAngle = state.yaw - sign * DriftTune.num(stats, "DriftMaxSlipAngle")
		end
	end

	-- Depenetration: sweeps can't see geometry they START inside (a rotation can
	-- embed a corner; abilities can teleport into walls). While in wall contact,
	-- push out along the slim probe's contact normals. Enough passes to fully evict a
	-- deep embed in one tick -- residual penetration would make NEXT tick's sweep start
	-- inside the wall and slide straight through it (the repeated-ram clip-through).
	if state.wallHitFlag or prevWallHitFlag then
		for _ = 1, 4 do
			local contacts = WallProbe.probeAll(Vector3.new(newX, state.position.Y, newZ), state.yaw, stats, rcParams, overlapParams)
			local pen = WallProbe.maxPenetration(contacts)
			-- Only correct genuine penetration; resting against the wall (pen ~ 0) is
			-- left alone so it doesn't get popped off every tick (stutter).
			if #contacts == 0 or pen <= WALL_EVICT_MIN_PEN then
				break
			end
			local pushDir = pushDirFromContacts(contacts, wallNormal or Vector3.zero)
			if pushDir.Magnitude < 1e-3 then
				break
			end
			local step = math.min(pen + WALL_EVICT_SKIN, S.WALL_PUSH_MAX_PER_ITER)
			newX += pushDir.X * step
			newZ += pushDir.Z * step
			state.wallPushSource = "depenetrate"
			state.wallResponseAmount = (state.wallResponseAmount or 0) + step
		end
	end

	if DebugFlags.read("WALL_LOG") and (state.wallHitFlag or prevWallHitFlag) then
		local wn = wallNormal or Vector3.zero
		Log.printf(
			"[WALL] tick=%d prevFlag=%s wallHit=%s ceiling=%s wallN=(%.2f,%.2f) thr=%s steer=%.2f v=%.2f motionMag=%.3f totalMoveMag=%.3f yawBase=%.3f yawRate=%.3f override=%s yaw(deg)=%.2f velDir(deg)=%.2f",
			input.tick,
			tostring(prevWallHitFlag),
			tostring(moveRes.wallHit),
			tostring(moveRes.ceilingHit),
			wn.X, wn.Z,
			tostring(input.throttle),
			input.steer,
			state.velocity,
			motionVec.Magnitude,
			math.sqrt(totalMove.X * totalMove.X + totalMove.Z * totalMove.Z),
			yawRateBase,
			yawRate,
			tostring(wallOverrideFired),
			math.deg(state.yaw),
			math.deg(state.velDirAngle)
		)
	end

	-- Velocity = motion projected onto the live velDirAngle. The slide snap above
	-- preserves slide magnitude; a head-on hit leaves near-zero displacement so velocity
	-- dies naturally; a clean tick is identity. Project onto the GROUND-PLANE forward
	-- (velDir tilted onto lastGroundNormal), not the flat horizontal, so climbing a ramp
	-- measures along-slope speed — the uphill part isn't dropped, which otherwise bled the
	-- scalar (felt like braking on ramps). Lateral drift is still projected out.
	local forwardForVelocity = forwardFromYaw(state.velDirAngle)
	local gn = driveNormal
	local rampForward = forwardForVelocity - gn * forwardForVelocity:Dot(gn)
	rampForward = if rampForward.Magnitude > 1e-4 then rampForward.Unit else forwardForVelocity
	state.velocity = totalMove:Dot(rampForward) / dt
	-- True 3D along-surface velocity for a physical ramp launch: velocity along the ramp-tilted
	-- motion dir, whose Y is the real climb rate. Captured every grounded tick so the takeoff uses
	-- the last SOLID on-ramp value (a tick before the ambiguous crest), not the transition normal.
	state.groundVel3D = rampForward * state.velocity
	state.verticalVel = 0
	state.airHorizontalVel = nil

	-- Own-kart ramp trace (shares the AIR_LOG flag): while on a ramp, show speed + slope +
	-- Y so the climb speed and the seam Y-follow are visible. Fires EVERY tick over the
	-- flat->ramp transition (rampTicks 1..8) to catch the "dips then readjusts" glitch,
	-- else every 6th tick to keep the mid-climb readable.
	if state.debugOwn == true and state.rampTickCount > 0 and DebugFlags.read("AIR_LOG")
		and (state.rampTickCount <= 8 or input.tick % 6 == 0)
	then
		local slopeDeg = math.deg(math.acos(math.clamp((state.lastGroundNormal or Vector3.yAxis).Y, -1, 1)))
		local restTarget = (surface.footprintGroundY or surface.groundY or 0) + stats.RestingYOffset
		Log.printf("[AIR] ON-RAMP v=%.1f slope=%.0f rampTicks=%d posY=%.2f gndY=%.2f restTarget=%.2f dY=%.2f wallHit=%s",
			state.velocity, slopeDeg, state.rampTickCount, state.position.Y,
			surface.footprintGroundY or surface.groundY or 0, restTarget, state.position.Y - restTarget,
			tostring(state.wallHitFlag))
	end

	-- Wall bounce: reflective kick when pre-tick velocity had a real approach into
	-- the wall (slide alone gives no rebound on head-on). Reflection
	-- v' = v - (1 + R) * boost * (v · n) * n, wall treated as infinite mass.
	WallBounce.apply(state, wallNormal, prevVelDirAngle, preTickVel, prevYaw, stats)

	-- Two-pass kart contact (order-independent): accumulate impulse + separation
	-- against pre-tick velocity, then apply.
	newX, newZ = KartContact.resolve(state, newX, newZ, prevVelDirAngle, preTickVel, prevYaw, halfL, halfW,
		stats, world, surface, overlapParams, rcParams, driveNormal)

	if state.simSusp then
		-- === MKW-style emergent suspension (perpendicular wheel springs -> heave + pitch/roll wrench) ===
		-- Kinoko (KartSuspensionPhysics + KartDynamics): each wheel is a spring measured ALONG the
		-- body's down-axis (perpendicular to the chassis). Its force is applied as a wrench -- the
		-- vertical part lifts the body (heave), arm x force becomes pitch/roll torque. Tilt is
		-- EMERGENT (four wheels pushing unequally), not a plane-fit spring. Measuring perpendicular is
		-- why slope-comp, edge/gap handling and tilt all fall out of ONE mechanism: no slopeRideOffset,
		-- no separate tilt target. A wheel with no ground (or beyond maxTravel) just hangs. Yaw torque
		-- is omitted (yaw is gameplay-owned) -- same as MKW's torque.y = 0.
		local wheelGY = surface.wheelGroundY

		-- Wheel lever arms + mass-normalized inertia. Unscaled half-extents (NOT ctx.halfL/halfW) so the
		-- levers line up with SurfaceFollow's raycast offsets -- it samples wheels at the unscaled spread.
		local fwdW = forwardFromYaw(state.yaw)
		local rightW = Vector3.new(-fwdW.Z, 0, fwdW.X)
		local rightDir = Vector3.new(fwdW.Z, 0, -fwdW.X) -- SurfaceFollow's wheel-inset axis
		local hlw = stats.KartHalfLength * SUSP_WHEEL_RATIO
		local hww = stats.KartHalfWidth * SUSP_WHEEL_RATIO
		local offs = {
			fwdW * hlw - rightDir * hww, -- FL
			fwdW * hlw + rightDir * hww, -- FR
			-fwdW * hlw - rightDir * hww, -- BL
			-fwdW * hlw + rightDir * hww, -- BR
		}
		local Lx, Wz = { 0, 0, 0, 0 }, { 0, 0, 0, 0 }
		local Ipitch, Iroll = 0, 0
		for i = 1, 4 do
			Lx[i] = offs[i]:Dot(fwdW)
			Wz[i] = offs[i]:Dot(rightW)
			Ipitch += Lx[i] * Lx[i]
			Iroll += Wz[i] * Wz[i]
		end

		-- Per-wheel ground low-pass (Kart_SuspGroundTau) so seam jitter goes into wheel travel and the
		-- body glides. SurfaceFollow already nil'd any wheel past its reach (Sag), so g is the on-
		-- surface wheels only -- edge handling lives in one place, consistent with footprintGroundY.
		local groundTau = readSuspNum("Kart_SuspGroundTau", stats.SuspGroundTau)
		local gAlpha = if groundTau > 0 then 1 - math.exp(-dt / groundTau) else 1
		local gsm = state.wheelGroundSmooth
		local g: { number? } = { nil, nil, nil, nil }
		for i = 1, 4 do
			local raw = if wheelGY then wheelGY[i] else nil
			if raw ~= nil then
				local prev = gsm[i]
				local sm = if prev then prev + (raw - prev) * gAlpha else raw
				gsm[i] = sm
				g[i] = sm
			end
		end

		-- Spring constants (mass-normalized: forces ARE accelerations). One frequency drives BOTH heave
		-- and tilt (same spring). maxTravel = rest + Sag; a wheel droops Sag below rest before it hangs,
		-- and loadG = k*Sag is the weight the four springs hold at that rest compression.
		local freq = readSuspNum("Kart_SuspFrequency", stats.SuspFrequency)
		local zeta = readSuspNum("Kart_SuspDampRatio", stats.SuspDampRatio)
		local sag = readSuspNum("Kart_SuspSag", stats.SuspSag) * (sizeScale or 1)
		local stiff = (2 * math.pi * freq) ^ 2
		local damp = 2 * zeta * math.sqrt(stiff)
		local restFlat = stats.RestingYOffset * (sizeScale or 1) -- PERPENDICULAR rest (measure handles slope; no /cos)
		local maxTravel = restFlat + sag
		local loadG = stiff * sag
		-- MKW maxNormalAcceleration: hard cap per wheel so a wheel that suddenly finds ground far
		-- below (a step under a nosed-up body) can't detonate the body upward. See Kart_SuspMaxForceMult.
		local maxForce = loadG * readSuspNum("Kart_SuspMaxForceMult", stats.SuspMaxForceMult)
		-- cos(tilt): vertical component of the body up-axis, for the perpendicular projection + rest.
		local bodyUpY = 1 / math.sqrt(1 + state.chassisPitch * state.chassisPitch + state.chassisRoll * state.chassisRoll)

		-- Rest reference (footprint = on-surface wheels; matches onGround/stick) for the teleport-snap
		-- detector and the floor/ceiling safety rails only -- the springs themselves use per-wheel g.
		local refGroundY = surface.footprintGroundY or (surface.groundY :: number)
		local restYRaw = refGroundY + restFlat

		-- Damper ground reference (feed-forward) so a steady ramp climb has no standing sag: the wheel
		-- damper measures mount velocity RELATIVE to the rising ground, not vs the world.
		local justLanded = ctx.prevGrounded == false
		local rawRate = if (state.prevRestY and not justLanded) then (restYRaw - state.prevRestY) / dt else 0
		rawRate = math.clamp(rawRate, -80, 80)
		state.prevRestY = restYRaw
		-- Short tau: this rate drives the POSITION feed-forward (chassisY += groundVel*dt), so it must
		-- react to a ramp within a couple ticks or the body sinks to the floor rail at speed before it
		-- catches up (footprint rises ~28 studs/s on a fast climb). Was 0.14 = ~2.5-stud entry sink.
		local ffAlpha = 1 - math.exp(-dt / 0.05)
		state.restYVelSmooth = (state.restYVelSmooth or 0) + (rawRate - (state.restYVelSmooth or 0)) * ffAlpha
		local groundVel = state.restYVelSmooth or 0

		if math.abs(restYRaw - state.chassisY) > stats.SuspTeleportSnap then
			-- Teleport/unstuck/respawn: snap heave + reset tilt instead of springing across the warp.
			state.chassisY = restYRaw
			state.chassisYVel = 0
			state.restYVelSmooth = 0
			state.chassisPitch = 0
			state.chassisPitchVel = 0
			state.chassisRoll = 0
			state.chassisRollVel = 0
			-- Snap the geometry collision normal to the destination surface so it doesn't ease
			-- across the warp (a stale normal would mis-tilt the box for a few ticks after).
			state.smoothNormal = if surface.groundNormal and not surface.partialHit then surface.groundNormal else Vector3.yAxis
			for i = 1, 4 do if g[i] then gsm[i] = g[i] :: number end end
		else
			-- Constants (freq/damp/sag/loadG/maxTravel/bodyUpY) and the feed-forward groundVel were
			-- computed above; here we build the per-wheel wrench and integrate heave + tilt.
			local sumFy, pitchTorque, rollTorque = 0, 0, 0
			local nSup = 0
			local maxTravelSeen, maxFmagSeen = 0, 0 -- diagnostics only
			local dbgTravel: { number } = { 0, 0, 0, 0 } -- [WHEEL] log capture
			local dbgForce: { number } = { 0, 0, 0, 0 }
			for i = 1, 4 do
				local gi = g[i]
				if gi ~= nil then
					-- Undo the ground low-pass's ramp lag: a low-pass trails a steady climb by
					-- groundVel*groundTau (~1.9 studs on a fast climb), leaving the spring measuring against
					-- a ground ~2 studs low -> travel goes negative, wheels phantom-extend (n=0 flicker) and
					-- the body sinks/floats. Adding it back makes the spring see the TRUE ground, lag-free,
					-- while the smoothing still rejects single-tick seam spikes (those aren't a steady rate).
					gi += groundVel * groundTau
					-- Perpendicular compression: how far the mount sits above the ground ALONG bodyDown.
					-- On a ramp the body tilts parallel, so this stays ~restFlat for every wheel -> the
					-- vertical ride height becomes restFlat/cos(slope) with no explicit slope term.
					local mountY = state.chassisY + state.chassisPitch * Lx[i] + state.chassisRoll * Wz[i]
					local yDown = bodyUpY * (mountY - gi)
					local travel = maxTravel - yDown -- + = compressed; <= 0 -> wheel hangs, no force
					dbgTravel[i] = travel
					if travel > maxTravelSeen then maxTravelSeen = travel end
					if travel > 0 then
						local mountVelY = state.chassisYVel + state.chassisPitchVel * Lx[i]
							+ state.chassisRollVel * Wz[i] - groundVel
						local fMag = math.max(0, stiff * travel - damp * bodyUpY * mountVelY) -- push-only
						fMag = math.min(fMag, maxForce) -- MKW clamp: no detonation off a far/step contact
						dbgForce[i] = fMag
						if fMag > maxFmagSeen then maxFmagSeen = fMag end
						if fMag > 0 then
							sumFy += fMag * bodyUpY -- vertical component -> heave
							pitchTorque += fMag * Lx[i] -- front wheel up -> nose up
							rollTorque += fMag * Wz[i]
							nSup += 1
						end
					end
				end
			end

			-- The emergent wrench needs >= 2 wheels to define a stable attitude. With fewer, a single
			-- grazing wheel has NO opposing wheel: the tilt torque noses the body over (tumble) and the
			-- -loadG heave keeps sinking chassisY -- the "runs away off a ramp edge" case in the logs. So
			-- gate the whole wrench (heave + tilt + rails) on support: full model at nSup>=2, else the
			-- suspension goes inert and eases the tilt back to level, letting the airborne step own the fall.
			-- Debounce partial support: only treat a hanging wheel as a real edge after it PERSISTS, so brief
			-- ramp-entry / descent wheel-lifts (a few ticks of nSup<4) don't toggle the cap = the corner jitter.
			if nSup < 4 then state.partialTicks = (state.partialTicks or 0) + 1 else state.partialTicks = 0 end
			local partialActive = (state.partialTicks or 0) >= readSuspNum("Kart_SuspPartialHoldTicks", 6)
			-- Fires on ANY change of support state, not just partialActive edges -- a kart frozen on one
			-- wheel never toggles partialActive and never reaches the 2-wheel synth, so the earlier
			-- probes were blind to exactly the case that needed watching.
			if state.debugOwn == true and LiveAttr.bool("Kart_TiltLog", false) then
				local src = surface.normalSource or "?"
				local sig = string.format("%d|%d|%s|%s", nSup, surface.liveCount or -1, src, tostring(partialActive))
				if sig ~= state.dbgTiltSig then
					state.dbgTiltSig = sig
					local gn = surface.groundNormal
					Log.printf(
						"[TILT] live=%d nSup=%d src=%-6s partial=%-5s onGround=%-5s pitch=%.1f roll=%.1f groundN=%s",
						surface.liveCount or -1, nSup, src, tostring(partialActive), tostring(surface.onGround),
						math.deg(math.atan(state.chassisPitch or 0)), math.deg(math.atan(state.chassisRoll or 0)),
						if gn then string.format("%.3f", gn.Y) else "NIL")
				end
			end
			local stabilize = readSuspNum("Kart_SuspStabilize", stats.SuspStabilize)
			-- Rigid-kart leveling: while a corner hangs (nSup < 4) the tilt toward the gap is a soft-spring
			-- artifact -- a real kart on 3 wheels sits ~level on the supported plane. Left alone the body
			-- rolls so far into the drop it PIVOTS on the edge and lifts the opposite wheels off. Pull the
			-- attitude hard toward level while unsupported so a dropped wheel is a slight dip, the far wheels
			-- stay planted, and it only tips once it truly falls (nSup < 2). Full 4-wheel support is untouched.
			if partialActive then
				stabilize = stabilize * readSuspNum("Kart_SuspPartialLevelGain", 6.0)
			end
			local angDamp = readSuspNum("Kart_SuspAngVelDamp", stats.SuspAngVelDamp)
			local angClamp = readSuspNum("Kart_SuspAngVelClamp", stats.SuspAngVelClamp)
			-- Ground attitude as pitch/roll gradients (0 on the flat) -- the attitude the body SHOULD
			-- rest at. Used as the settle target and the clamp anchor below.
			local groundPitch, groundRoll = 0, 0
			do
				local gn = surface.groundNormal
				if gn and gn.Y > 1e-3 then
					local f = forwardFromYaw(state.yaw)
					local r = Vector3.new(-f.Z, 0, f.X)
					groundPitch = -f:Dot(gn) / gn.Y
					groundRoll = -r:Dot(gn) / gn.Y
				end
			end
			-- Partial-support SETTLE. While a corner hangs, nothing else rotates the body: attitude comes
			-- only from the wheel wrench, authority is cut to 0.3, and the documented "pull toward level"
			-- at SuspStabilize * SuspPartialLevelGain is 0 * 6 = 0 -- dead since it was written. A kart that
			-- lands on two wheels therefore keeps whatever attitude it landed with (logged: 15+ ticks frozen
			-- at 7.1deg with FL/FR missing). Pull it toward the MEASURED ground, not world zero, which would
			-- fight every legitimate slope.
			local settle = if partialActive then readSuspNum("Kart_SuspPartialSettle", 8.0) else 0
			local restVertical = refGroundY + restFlat / bodyUpY
			local floorClamped, ceilClamped = false, false
			if nSup >= 2 then
				-- HEAVE: mean vertical lift over the nominal 4 wheels vs body weight. The weight term is
				-- scaled by bodyUpY (=cos tilt) because the perpendicular springs only carry the
				-- perpendicular component of gravity -- WITHOUT it each wheel over-compresses by sag/cos^2
				-- on a slope and the body sinks sag*(1-cos)/cos^2 into the ramp (grew visible when Sag rose).
				-- With it the equilibrium holds yDown=restFlat, so the vertical ride is restFlat/cos on any
				-- slope, independent of Sag. Fewer supported wheels each compress more to hold the sum.
				state.chassisYVel += (sumFy / 4 - loadG * bodyUpY) * dt
				-- Cap UPWARD heave at the ground's rise rate + margin so the spring can't fling the kart
				-- airborne on flat/near-flat ground (a landing, curb, or wall-base slam). Ramp climbs rise
				-- WITH groundVel so they're unaffected; downward settling is never capped. See HEAVE_UP_MARGIN.
				-- CATCH-UP: on a fast ramp ENTRY the footprint outruns the body, which sits sunk ~2 studs below
				-- rest; a fixed +3 cap claws that back at only 3 studs/s (~0.6s of wheels-in-the-ramp -- the
				-- entry "sink"). While the ground is genuinely RISING (groundVel > 5 = a climb, not a flat-ground
				-- landing) relax the cap by the sink gap so the already-near-max spring can pull the body up to
				-- rest fast. Rising toward rest can't fling (you're below it) and the term vanishes as the gap
				-- closes -> no overshoot; the groundVel gate leaves the flat-ground/landing anti-fling cap intact.
				local catchUp = 0
				if groundVel > 5 then
					catchUp = math.max(0, restVertical - state.chassisY)
						* readSuspNum("Kart_SuspCatchUpGain", stats.SuspCatchUpGain)
				end
				local heaveUpCap = math.max(0, groundVel) + HEAVE_UP_MARGIN + catchUp
				if state.chassisYVel > heaveUpCap then
					state.chassisYVel = heaveUpCap
				end
				-- DESCENT mirror of that catch-up. Gravity is the only thing pulling the body down, and
				-- a fast drop outruns it: measured at -48 studs/s the body lagged 5+ studs ABOVE rest
				-- within 12 ticks, every wheel fell out of reach, footprintGroundY went nil and the
				-- Integrator detached -- a "launch" off a DOWNHILL, which reads as the kart flying up as
				-- the road drops away. While the body is above rest and the ground is falling, follow it
				-- down at its own rate; gravity then closes the residual gap. Gated on being above rest
				-- so a legitimate spring rebound (body at/below rest) is never rammed back into the road.
				local aboveRest = state.chassisY - restVertical > 0
				if groundVel < 0 and aboveRest and state.chassisYVel > groundVel
					and LiveAttr.bool("Kart_DownhillStick", true)
				then
					state.chassisYVel = groundVel
				end
				state.chassisY += state.chassisYVel * dt
				-- (No position feed-forward here: the spring already tracks the ramp lag-free now that g is
				-- lag-compensated and the damper measures velocity vs groundVel. Adding one on top double-fed
				-- and floated the body ~2 studs high on a climb -> wheels barely touched -> jitter.)

				-- TILT: emergent torque / inertia + MKW taming (weak upright stabilize, angVel decay + clamp).
				-- Rigid-kart partial support: the moment a corner loses ground (edge/drop) the remaining
				-- wheels' torque is unbalanced and would SNAP the body toward the gap in one tick -- unlike a
				-- stiff kart, which stays level on 3 wheels and only tips once it truly falls off. Scale the
				-- tilt torque down while any wheel hangs (nSup < 4) so the attitude eases into the drop instead
				-- of snapping; full 4-wheel support (ramp climbs, cross-slopes) is authority 1.0, untouched.
				local tiltAuthority = if not partialActive then 1 else readSuspNum("Kart_SuspPartialTiltScale", 0.3)
				local pitchAcc = (if Ipitch > 1e-6 then pitchTorque / Ipitch else 0) * tiltAuthority
				local rollAcc = (if Iroll > 1e-6 then rollTorque / Iroll else 0) * tiltAuthority
				state.chassisPitchVel = (state.chassisPitchVel + pitchAcc * dt) * angDamp
					- stabilize * state.chassisPitch * dt
					- settle * (state.chassisPitch - groundPitch) * dt
				state.chassisRollVel = (state.chassisRollVel + rollAcc * dt) * angDamp
					- stabilize * state.chassisRoll * dt
					- settle * (state.chassisRoll - groundRoll) * dt
				state.chassisPitchVel = math.clamp(state.chassisPitchVel, -angClamp, angClamp)
				state.chassisRollVel = math.clamp(state.chassisRollVel, -angClamp, angClamp)
				state.chassisPitch += state.chassisPitchVel * dt
				state.chassisRoll += state.chassisRollVel * dt
				-- Tilt clamps (gradients = tan of the max angle); zero the rate at the limit.
				local maxPitch = math.tan(stats.SuspMaxPitchRad)
				local maxRoll = math.tan(stats.SuspMaxRollRad)
				-- Partial-support tilt cap: with a wheel hanging (nSup < 4) the remaining springs are wildly
				-- asymmetric (evidence: F=2527/0/551/1975 -> rollTorque pins the body at the 24deg clamp,
				-- tilted diagonally into the missing corner). A real 3-wheel kart on flat ground stays ~level,
				-- so hard-bound the tilt to a small angle while unsupported -- a slight dip, not a full roll into
				-- the gap. Ramps/cross-slopes are nSup=4 and keep the full clamp.
				if partialActive then
					local pm = math.tan(readSuspNum("Kart_SuspPartialMaxTiltRad", math.rad(5)))
					-- Bound the tilt around the SURFACE, not world zero. "A real 3-wheel kart stays
					-- level" means level WITH ITS GROUND; anchored at zero the cap also fights a steep
					-- slope, where 20-40deg IS the correct attitude. On a ~39deg hill the wheels sit
					-- past SuspSag, nSup drops to 2, and this clamp then flattens a correctly-pitched
					-- body to 5deg -- the kart rides the hill looking level. Flat ground is unchanged
					-- (ground gradient 0 -> the old +/-pm bound).
					if LiveAttr.bool("Kart_PartialTiltRelative", true) then
						pm += math.max(math.abs(groundPitch), math.abs(groundRoll))
					end
					maxPitch = math.min(maxPitch, pm)
					maxRoll = math.min(maxRoll, pm)
				end
				if math.abs(state.chassisPitch) > maxPitch then
					state.chassisPitch = math.clamp(state.chassisPitch, -maxPitch, maxPitch)
					state.chassisPitchVel = 0
				end
				if math.abs(state.chassisRoll) > maxRoll then
					state.chassisRoll = math.clamp(state.chassisRoll, -maxRoll, maxRoll)
					state.chassisRollVel = 0
				end

				-- Heave floor/ceiling rails around the slope-aware rest (loose +/- Sag+penetration) so they
				-- only catch a pathological fling/tunnel, never fight the spring. The DESCENT half is
				-- additionally capped at the kart's own body clearance: Sag+penetration is 2.5 studs but
				-- no kart has more than ~1.5 studs under its chassis (Kart4: 0.24), so the unclamped rail
				-- let the solver drive short bodies straight through the road.
				local clearance = (stats.BodyClearance or math.huge) * (sizeScale or 1)
				local maxSink = math.min(sag + stats.SuspMaxPenetration, clearance)
				local floorY = restVertical - maxSink
				local ceilY = restVertical + sag + stats.SuspMaxPenetration
				if state.chassisY < floorY then
					state.chassisY = floorY
					if state.chassisYVel < 0 then state.chassisYVel = 0 end
					floorClamped = true
				end
				if state.chassisY > ceilY then
					state.chassisY = ceilY
					if state.chassisYVel > 0 then state.chassisYVel = 0 end
					ceilClamped = true
				end
			else
				-- < 2 wheels = no real support: attitude undetermined and nothing holds the body up.
				-- FREEZING it here made it HOP (a wheel would catch and the spring shoved the still-high
				-- body back up), so instead let it FALL under gravity -- it settles down and the spring
				-- absorbs the drop when >=2 wheels catch again (verticalVel is mirrored so the airborne
				-- step continues the same fall if onGround flips). Sync to the actual position first so
				-- re-grounding never pops; ease pitch/roll to level so a graze can't tumble it.
				state.chassisY = state.position.Y
				state.chassisYVel -= stats.Gravity * dt
				-- Same downhill follow as the supported branch. This is the branch a road that drops
				-- away steeply lands in (wheels found it but past spring travel, so no force): gravity
				-- alone can't match the surface, so the body separates and the gap keeps growing until
				-- the wheels lose it entirely. Fall with the road instead.
				if groundVel < 0 and state.chassisY - restVertical > 0 and state.chassisYVel > groundVel
					and LiveAttr.bool("Kart_DownhillStick", true)
				then
					state.chassisYVel = groundVel
				end
				state.chassisY += state.chassisYVel * dt
				state.verticalVel = state.chassisYVel
				local ease = 1 - math.exp(-dt / 0.2)
				state.chassisPitchVel *= 0.5
				state.chassisRollVel *= 0.5
				state.chassisPitch -= state.chassisPitch * ease
				state.chassisRoll -= state.chassisRoll * ease
			end

			-- Ramp-jitter diagnostic (OWN kart). Auto-on while on a ramp (rampTicks>0) or when the vertical
			-- velocity spikes, so "kart jumps/jitters going up" self-captures with NO attribute needed; set
			-- Kart_SUSP_LOG=true to force it every tick anywhere. What to read for the infighting:
			--   * nSup flicker (4->2->4)  = wheels shedding at the Sag reach (raise Kart_SuspSag)
			--   * maxF huge / chYVel spike = spring slam on ramp entry (missing force clamp)
			--   * ceilC/floorC = true      = a safety rail is fighting the spring
			--   * chYVel oscillating sign  = under-damped ring (raise Kart_SuspDampRatio)
			-- Pair with Kart_AIR_LOG=true: repeated [AIR] TAKEOFF/LAND on the ramp = grounded<->air hop.
			-- [WHEEL] per-corner contact trace: enable with workspace attr Kart_WHEEL_LOG=true. Shows each
			-- wheel FL/FR/BL/BR as L(ive raycast) / H(eld stale height, still counts as support for up to
			-- WheelHoldMaxTicks) / -(miss), its ground Y, spring travel, force, then nSup + torques + the
			-- resulting body pitch/roll. Reveals WHY a kart over an edge tilts (held wheels keeping nSup=4).
			if state.debugOwn == true and LiveAttr.bool("Kart_WHEEL_LOG", false) then
				local wl = surface.wheelLive
				local wgy = surface.wheelGroundY
				local names = { "FL", "FR", "BL", "BR" }
				local parts = { "", "", "", "" }
				for i = 1, 4 do
					local status = if wl and wl[i] then "L" elseif wgy and wgy[i] ~= nil then "H" else "-"
					local gyStr = if wgy and wgy[i] ~= nil then string.format("%.2f", wgy[i]) else "nil"
					parts[i] = string.format("%s:%s gY=%s trav=%+.2f F=%.0f", names[i], status, gyStr, dbgTravel[i], dbgForce[i])
				end
				Log.printf("[WHEEL] t=%d nSup=%d | %s | pitchT=%+.0f rollT=%+.0f -> pitch=%+.3f roll=%+.3f chY=%.2f chYVel=%+.2f",
					input.tick, nSup, table.concat(parts, "  "), pitchTorque, rollTorque, state.chassisPitch, state.chassisRoll, state.chassisY, state.chassisYVel)
			end
			local forceLog = LiveAttr.bool("Kart_SUSP_LOG", false)
			if forceLog and state.debugOwn == true
				and (state.rampTickCount <= 12 or input.tick % 3 == 0)
			then
				local function f(v: number?): string
					return if v ~= nil then string.format("%6.2f", v) else "  --  "
				end
				Log.printf(
					"[SUSP] t=%d rampT=%d n=%d chY=%.2f chYVel=%+.2f pitch=%+.3f roll=%+.3f | maxTrav=%.2f maxF=%.0f loadG=%.0f | floorC=%s ceilC=%s | footY=%.2f restV=%.2f | raw[%s %s %s %s]",
					input.tick, state.rampTickCount, nSup, state.chassisY, state.chassisYVel,
					state.chassisPitch, state.chassisRoll, maxTravelSeen, maxFmagSeen, loadG,
					tostring(floorClamped), tostring(ceilClamped), refGroundY, restVertical,
					f(wheelGY and wheelGY[1]), f(wheelGY and wheelGY[2]), f(wheelGY and wheelGY[3]), f(wheelGY and wheelGY[4]))
			end
		end
		state.position = Vector3.new(newX, state.chassisY, newZ)
		-- Synthesize the COSMETIC ground normal from the body plane's gradient (pitch, roll). This
		-- IS the plane the body rests parallel to, so on a ramp it equals the real ramp normal
		-- (round-trips ChassisTilt's asin decode); over a gap it barely tilts. This drives the
		-- VISUAL tilt only -- collision/rollback use the geometry smoothNormal instead.
		local fwdN = forwardFromYaw(state.yaw)
		local rightN = Vector3.new(-fwdN.Z, 0, fwdN.X)
		local synthN = Vector3.yAxis - fwdN * state.chassisPitch - rightN * state.chassisRoll
		state.lastGroundNormal = if synthN.Magnitude > 1e-4 then synthN.Unit else Vector3.yAxis
		-- Ramp-rollback persistence off the geometry normal (matches what the rollback reads).
		local slopeA = math.acos(math.clamp(state.smoothNormal.Y, -1, 1))
		state.rampSlopeTicks = if slopeA > stats.RampRollbackMinAngle then state.rampSlopeTicks + 1 else 0
	else
		-- Hard-snap to ground + offset; render layer smooths (OwnKartView).
		local groundY = surface.groundY :: number
		state.position = Vector3.new(newX, groundY + restingYOffset, newZ)
		state.lastGroundNormal = surface.groundNormal or Vector3.yAxis
		-- Keep spring state synced so toggling Kart_SimSusp on mid-drive starts the 3-DOF
		-- spring at the current pose + tilt (no jump). Decompose the ground normal into the
		-- pitch/roll gradients (inverse of the synthesis above).
		state.chassisY = state.position.Y
		state.chassisYVel = 0
		local n = state.lastGroundNormal
		local fwdN = forwardFromYaw(state.yaw)
		local rightN = Vector3.new(-fwdN.Z, 0, fwdN.X)
		state.chassisPitch = if n.Y > 1e-3 then -fwdN:Dot(n) / n.Y else 0
		state.chassisRoll = if n.Y > 1e-3 then -rightN:Dot(n) / n.Y else 0
		state.chassisPitchVel = 0
		state.chassisRollVel = 0
	end
	state.lastGroundInstance = surface.instance
	state.jumpArc = false -- landed; next takeoff re-decides whether it's a floaty jump
	-- Tick-count consecutive ticks on a ramp so the air-branch ramp-launch refuses single-tick
	-- blips. A ramp is any surface steep enough to be one (slope >= MinRampAngle) — purely
	-- geometric, no tags. Read the geometry normal (smoothNormal), not the springy body tilt,
	-- so a lagging visual tilt can't mis-time the launch.
	local slopeNow = math.acos(math.clamp((state.smoothNormal or Vector3.yAxis).Y, -1, 1))
	local onRamp = slopeNow >= stats.MinRampAngle
	if onRamp then
		state.rampTickCount = state.rampTickCount + 1
	else
		state.rampTickCount = 0
	end
	if DebugFlags.read("STATE_LOG") then
		local slip = MathUtil.shortestArcDelta(state.yaw, state.velDirAngle)
		Log.printf(
			"[STATE] drift=%s slipDeg=%.1f v=%.1f boostT=%.2f vV=%.1f airHV=%s",
			tostring(state.drift),
			math.deg(slip),
			state.velocity or 0,
			state.boostTimer or 0,
			state.verticalVel or 0,
			state.airHorizontalVel and string.format("(%.1f,%.1f)", state.airHorizontalVel.X, state.airHorizontalVel.Z) or "nil"
		)
	end
	return wallStuck
end

return GroundedStep
