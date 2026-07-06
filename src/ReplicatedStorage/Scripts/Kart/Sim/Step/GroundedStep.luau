--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: GroundedStep
--[[@description: Integrator's grounded per-tick branch: throttle/brake, drift yaw, collide-and-slide motion + wall-steer + depenetration, wall-bounce + kart-contact, surface sit. ]]

local S = require(script.Parent.KartStepShared)
local forwardFromYaw = S.forwardFromYaw
local MathUtil = S.MathUtil
local Wallcast = S.Wallcast
local WallProbe = S.WallProbe
local Steering = S.Steering
local CollectionService = S.CollectionService
local DebugFlags = S.DebugFlags
local RAMP_TAG = S.RAMP_TAG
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
			print(string.format(
				"[SLOPE-DBG] tick=%d v=%.2f currGnY=%.4f prevGnY=%.4f groundY=%.3f posY=%.3f surface=%s speedMult=%.2f accelMult=%.2f%s",
				input.tick, state.velocity, currGNY, prevGNY,
				surface.groundY or 0, state.position.Y,
				surface.surfaceName or "?",
				surface.speedMult, surface.accelMult, marker
			))
		end
	end

	local speedMult = surface.speedMult
	local accelMult = surface.accelMult
	local coinFactor = 1 + state.coins * stats.CoinTopSpeedBonusPerCoin
	local boostBonus = if state.boostTimer > 0 then state.boostMagnitude else 0
	-- A live boost propels the kart forward on its own (routed through the throttle
	-- accelerate branch toward the boosted topSpeed), not just raising the cap.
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
	else
		state.sustainTimer = 0
		state.sustainBonus = math.max(0, state.sustainBonus - stats.SustainBoostRampDownRate * dt)
	end
	local topSpeed = (stats.BaseTopSpeed + boostBonus + state.sustainBonus + state.catchupBonus) * coinFactor * speedMult
	local v = state.velocity
	-- Surface grip: scales how fast the kart bleeds/brakes to a stop. < 1 on loose
	-- surfaces (sand/ice) so you slide and take longer to stop; 1 on road.
	local surfFric = surface.frictionMult or 1
	-- Throttle curve: punchy at low speed, easing toward the cap.
	local speedFrac = if topSpeed > 1e-3 then math.clamp(math.abs(v) / topSpeed, 0, 1) else 0
	local accelCurve = ACCEL_LAUNCH_MULT + (ACCEL_TOP_MULT - ACCEL_LAUNCH_MULT) * speedFrac
	local accel = stats.BaseAccel * accelMult * accelCurve

	-- CutTheBrakes: while brakesCut is set, brake input is dead -- the kart only
	-- coasts down via rolling friction, never hard-brakes or reverses. Throttle
	-- still wins if both held.
	local braking = input.brake and not state.brakesCut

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
	elseif (input.throttle or boosting) and not braking then
		if v < 1e-3 then
			state.velDirAngle = state.yaw
		end
		local fwdYaw = forwardFromYaw(state.yaw)
		local fwdMotion = forwardFromYaw(state.velDirAngle)
		local cosSlip = fwdYaw.X * fwdMotion.X + fwdYaw.Z * fwdMotion.Z
		if v > 1e-3 and cosSlip < 0 then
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
			v = math.max(-stats.ReverseTopSpeed, v - stats.ReverseAccel * dt)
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
		-- Under sim-suspension, read the smoothed normal (a single seam-spike can't
		-- inject velocity) and require the slope to persist RampSlopePersistTicks.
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
					local accel = stats.Gravity * math.sin(slopeAngle) * stats.RampRollbackMultiplier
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
	-- Tilting onto lastGroundNormal removes that component so the kart climbs at full speed;
	-- final Y is still set by the ground-resting snap, so this only steers the sweep.
	local forwardPre = forwardFromYaw(state.velDirAngle)
	local gnDrive = state.lastGroundNormal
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
	do
		local px, pz = state.position.X, state.position.Z
		local evicted = false
		for _ = 1, 4 do
			local contacts = WallProbe.probe(Vector3.new(px, state.position.Y, pz), state.yaw, stats, rcParams)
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
	-- lastGroundNormal tilts the swept volume to the slope the kart rides
	-- (smoothed under SimSusp), so on a ramp the box pitches WITH the kart
	-- instead of digging its leading corner into the incline.
	local solvedPos, moveRes = Wallcast.moveAndSlide(state.position, state.yaw, motionVec, stats, rcParams, state.lastGroundNormal)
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

	-- Wall-steer: exponential ease of yaw toward wall-parallel (WallSteerTau, dt-
	-- independent). Always fires in wall contact while moving — even under active
	-- steer — so on a curved wall the kart follows the tangent instead of staying
	-- nose-into-it. Scaled by input alignment so the player can still leave:
	--   * no input           → full wall lock (eases to parallel)
	--   * input matches wall  → strong, snappy follow through curves
	--   * input fights wall   → very weak
	if wallNormal and motionVec.Magnitude > 1e-3 then
		local fwdYaw = forwardFromYaw(state.yaw)
		local nDotFwd = fwdYaw.X * wallNormal.X + fwdYaw.Z * wallNormal.Z
		local tangentX = fwdYaw.X - wallNormal.X * nDotFwd
		local tangentZ = fwdYaw.Z - wallNormal.Z * nDotFwd
		local tMag = math.sqrt(tangentX * tangentX + tangentZ * tangentZ)
		-- Exact head-on: tangent projection collapses to zero. Pick one of the wall's
		-- two valid tangents (left-hand perpendicular) so the kart still rotates out.
		if tMag < 1e-3 then
			tangentX = wallNormal.Z
			tangentZ = -wallNormal.X
			tMag = math.sqrt(tangentX * tangentX + tangentZ * tangentZ)
		end
		if tMag > 1e-3 then
			local wallSteerAngle = math.atan2(tangentZ / tMag, -(tangentX / tMag))
			local wallSteerDelta = MathUtil.shortestArcDelta(wallSteerAngle, state.yaw)
			-- Fast enough that an angled hit visibly deflects the NOSE along the wall
			-- (like a real glancing collision) instead of scraping along nose-first.
			local wallSteerTau = stats.WallSteerTau or 0.18

			-- Scale wall-steer by input alignment. Since positive steer DECREASES
			-- yaw (state.yaw -= yawRate*dt), a wallSteerDelta with sign opposite to
			-- input.steer means the two agree in world direction.
			local steer = input.steer
			local scale: number
			if math.abs(steer) < 0.1 then
				scale = 1.0                      -- no input: full lock
			elseif steer * wallSteerDelta < 0 then
				scale = 1.5                      -- input matches: snappier
			else
				-- Input fights (steering into the wall): the wall still channels you
				-- along it -- you can't hold your angle into a real wall -- but weaker so
				-- you keep some authority to peel off.
				scale = 0.6
			end
			local alpha = MathUtil.expAlpha(dt, wallSteerTau) * scale
			if alpha > 1 then alpha = 1 end       -- clamp so single tick doesn't overshoot
			state.yaw = state.yaw + wallSteerDelta * alpha
		end
	end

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
		local mag = Steering.yawRateMagAt(state.velocity, stats) * stats.DriftYawMultiplier
		local blend
		if math.abs(input.steer) < 0.1 then
			blend = stats.DriftSteerNeutralMul
		elseif input.steer * state.driftDir > 0 then
			blend = stats.DriftSteerInwardMul
		else
			blend = stats.DriftSteerOutwardMul
		end
		yawRate = state.driftDir * mag * blend
	end
	-- Wall-pinned steer override. Head-on contact collapses velocity to ~0, which
	-- would zero Steering.yawRateMagAt's speed gate and leave no yaw authority, so
	-- force LowSpeedYawRate while in wall contact + actively steering. Skipped in
	-- drift so DriftYawMultiplier stays the source of truth.
	local wallOverrideFired = false
	if state.wallHitFlag and not state.drift and math.abs(input.steer) > 0.05 then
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
		if math.abs(slip) > stats.DriftMaxSlipAngle then
			local sign = if slip > 0 then 1 else -1
			state.velDirAngle = state.yaw - sign * stats.DriftMaxSlipAngle
		end
	end

	-- Depenetration: sweeps can't see geometry they START inside (a rotation can
	-- embed a corner; abilities can teleport into walls). While in wall contact,
	-- push out along the slim probe's contact normals. Enough passes to fully evict a
	-- deep embed in one tick -- residual penetration would make NEXT tick's sweep start
	-- inside the wall and slide straight through it (the repeated-ram clip-through).
	if state.wallHitFlag or prevWallHitFlag then
		for _ = 1, 4 do
			local contacts = WallProbe.probe(Vector3.new(newX, state.position.Y, newZ), state.yaw, stats, rcParams)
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
		print(string.format(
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
		))
	end

	-- Velocity = motion projected onto the live velDirAngle. The slide snap above
	-- preserves slide magnitude; a head-on hit leaves near-zero displacement so velocity
	-- dies naturally; a clean tick is identity. Project onto the GROUND-PLANE forward
	-- (velDir tilted onto lastGroundNormal), not the flat horizontal, so climbing a ramp
	-- measures along-slope speed — the uphill part isn't dropped, which otherwise bled the
	-- scalar (felt like braking on ramps). Lateral drift is still projected out.
	local forwardForVelocity = forwardFromYaw(state.velDirAngle)
	local gn = state.lastGroundNormal
	local rampForward = forwardForVelocity - gn * forwardForVelocity:Dot(gn)
	rampForward = if rampForward.Magnitude > 1e-4 then rampForward.Unit else forwardForVelocity
	state.velocity = totalMove:Dot(rampForward) / dt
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
		print(string.format("[AIR] ON-RAMP v=%.1f slope=%.0f rampTicks=%d posY=%.2f gndY=%.2f restTarget=%.2f dY=%.2f wallHit=%s",
			state.velocity, slopeDeg, state.rampTickCount, state.position.Y,
			surface.footprintGroundY or surface.groundY or 0, restTarget, state.position.Y - restTarget,
			tostring(state.wallHitFlag)))
	end

	-- Wall bounce: reflective kick when pre-tick velocity had a real approach into
	-- the wall (slide alone gives no rebound on head-on). Reflection
	-- v' = v - (1 + R) * boost * (v · n) * n, wall treated as infinite mass.
	WallBounce.apply(state, wallNormal, prevVelDirAngle, preTickVel, prevYaw, stats)

	-- Two-pass kart contact (order-independent): accumulate impulse + separation
	-- against pre-tick velocity, then apply.
	newX, newZ = KartContact.resolve(state, newX, newZ, prevVelDirAngle, preTickVel, prevYaw, halfL, halfW, stats, world, surface, overlapParams)

	if state.simSusp then
		-- chassisY follows the wheel-supported rest height via a critically-damped
		-- spring (zeta=1: fastest settle, no overshoot/chatter) at fixed dt, so the
		-- authoritative Body.CFrame.Y is already smooth and spectators inherit it. A
		-- stud step is absorbed by the spring instead of teleporting Y.
		local restYRaw = (surface.footprintGroundY or (surface.groundY :: number)) + restingYOffset
		local justLanded = ctx.prevGrounded == false
		-- Trend velocity of the ground target: the rate of the RAW sample, HEAVILY smoothed so a
		-- steady ramp's climb rate survives but a one-tick bump/seam spike does not. Doubles as the
		-- spring feed-forward below, so the spring tracks a MOVING equilibrium (steady climb = no lag,
		-- was ~0.5-1 stud dip-on-climb). Clamped so a stale/seam spike can't kick it.
		local rawRate = if (state.prevRestY and not justLanded) then (restYRaw - state.prevRestY) / dt else 0
		rawRate = math.clamp(rawRate, -80, 80)
		state.prevRestY = restYRaw
		local ffAlpha = 1 - math.exp(-dt / 0.14)
		state.restYVelSmooth = (state.restYVelSmooth or 0) + (rawRate - (state.restYVelSmooth or 0)) * ffAlpha
		-- Complementary-filtered spring TARGET — the fix for "body + camera bob up/down on uneven
		-- ground or a quick collision change". INTEGRATE the trend velocity (a ramp/hill is tracked
		-- with NO lag, so the body never sinks into the climb) while only SLOWLY correcting toward the
		-- raw sample, so a high-frequency bump / collision-edge Y jump is REJECTED instead of chased
		-- into the chassis. The widened visual wheels (WheelAnimator) take up the rejected difference
		-- = real suspension: wheels compress, body glides. SuspGroundTau is the correction time
		-- constant (live: workspace "Kart_SuspGroundTau"); higher = stronger bump rejection, and
		-- because the trend is integrated separately, ramps stay lag-free at any tau. 0 = old raw feel.
		local groundTau = stats.SuspGroundTau
		local tauOverride = workspace:GetAttribute("Kart_SuspGroundTau")
		if typeof(tauOverride) == "number" then
			groundTau = tauOverride
		end
		if justLanded or state.restYSmooth == nil or groundTau <= 0 then
			state.restYSmooth = restYRaw
		else
			local correctAlpha = 1 - math.exp(-dt / groundTau)
			local s = state.restYSmooth :: number
			state.restYSmooth = s + (state.restYVelSmooth or 0) * dt + (restYRaw - s) * correctAlpha
		end
		local restY = state.restYSmooth :: number
		-- Teleport check on the RAW rest so a respawn/unstuck snaps instantly (the smoothed
		-- target would lag and mask the jump).
		if math.abs(restYRaw - state.chassisY) > stats.SuspTeleportSnap then
			-- Big delta = teleport/unstuck/respawn — snap, don't spring across it.
			state.chassisY = restYRaw
			state.chassisYVel = 0
			state.restYVelSmooth = 0
			state.restYSmooth = restYRaw
		else
			local omega = 2 * math.pi * stats.SuspFreq
			local k = omega * omega
			local c = 2 * omega -- zeta = 1 (critical)
			-- Semi-implicit Euler (stable for stiff springs at fixed dt). Damp against the
			-- chassis velocity MINUS the rest-height velocity so the tracked equilibrium is a
			-- moving target, not a static one.
			local a = -k * (state.chassisY - restY) - c * (state.chassisYVel - (state.restYVelSmooth or 0))
			state.chassisYVel = state.chassisYVel + a * dt
			state.chassisY = state.chassisY + state.chassisYVel * dt
			-- Hard floor: never sink more than SuspMaxPenetration below rest.
			local floorY = restY - stats.SuspMaxPenetration
			if state.chassisY < floorY then
				state.chassisY = floorY
				if state.chassisYVel < 0 then state.chassisYVel = 0 end
			end
			-- Hard ceiling on how far the chassis may lag ABOVE the dropping rest height
			-- on a fast descent. Capped just under GroundContactEpsilon so the touch test
			-- keeps reporting grounded -- otherwise the lag crosses the contact threshold,
			-- the kart flips airborne mid-descent, arcs, and re-lands at the bottom (the
			-- "bounces up going fast down a ramp" bug). Staying grounded also keeps the
			-- body glued to the ramp instead of floating up then dropping. Well under
			-- SuspTeleportSnap, so the teleport escape it originally guarded is untouched.
			local ceilLag = math.min(stats.GroundContactEpsilon - 0.2, stats.SuspTeleportSnap - 1)
			local ceilY = restY + ceilLag
			if state.chassisY > ceilY then
				state.chassisY = ceilY
				if state.chassisYVel > 0 then state.chassisYVel = 0 end
			end
		end
		state.position = Vector3.new(newX, state.chassisY, newZ)
		-- Deterministic ground-normal smoothing (skip on a partial/absent plane: hold
		-- the previous smoothNormal rather than snapping to a noisy one).
		local rawN = surface.groundNormal
		if rawN and not surface.partialHit then
			local cosA = math.clamp(state.smoothNormal:Dot(rawN), -1, 1)
			if math.acos(cosA) > stats.NormalDeadbandRad then
				local alpha = 1 - math.exp(-dt / stats.NormalTau)
				local lerped = state.smoothNormal:Lerp(rawN, alpha)
				-- Guard the degenerate lerp (near-opposite normals -> ~0 length -> .Unit
				-- is NaN and poisons tilt/rollback). Cheap insurance.
				state.smoothNormal = if lerped.Magnitude > 1e-6 then lerped.Unit else rawN
			end
		end
		state.lastGroundNormal = state.smoothNormal
		-- Advance the ramp-rollback persistence counter off the SMOOTHED slope.
		local slopeA = math.acos(math.clamp(state.smoothNormal.Y, -1, 1))
		state.rampSlopeTicks = if slopeA > stats.RampRollbackMinAngle then state.rampSlopeTicks + 1 else 0
	else
		-- Hard-snap to ground + offset; render layer smooths (OwnKartView).
		local groundY = surface.groundY :: number
		state.position = Vector3.new(newX, groundY + restingYOffset, newZ)
		state.lastGroundNormal = surface.groundNormal or Vector3.yAxis
		-- Keep spring state synced so toggling Kart_SimSusp on mid-drive starts the
		-- spring at the current pose (no jump).
		state.chassisY = state.position.Y
		state.chassisYVel = 0
	end
	state.lastGroundInstance = surface.instance
	state.jumpArc = false -- landed; next takeoff re-decides whether it's a floaty jump
	-- Tick-count consecutive ticks on a ramp so the air-branch ramp-launch refuses single-tick
	-- blips. A ramp is a Ramp-tagged surface OR any surface steep enough to be a real ramp
	-- (>= MinRampAngle) — so UNtagged ramps launch by their slope too, not just tagged ones.
	local slopeNow = math.acos(math.clamp((state.lastGroundNormal or Vector3.yAxis).Y, -1, 1))
	local onRamp = (surface.instance ~= nil and CollectionService:HasTag(surface.instance, RAMP_TAG))
		or slopeNow >= stats.MinRampAngle
	if onRamp then
		state.rampTickCount = state.rampTickCount + 1
	else
		state.rampTickCount = 0
	end
	if DebugFlags.read("STATE_LOG") then
		local slip = MathUtil.shortestArcDelta(state.yaw, state.velDirAngle)
		print(string.format(
			"[STATE] drift=%s slipDeg=%.1f v=%.1f boostT=%.2f vV=%.1f airHV=%s",
			tostring(state.drift),
			math.deg(slip),
			state.velocity or 0,
			state.boostTimer or 0,
			state.verticalVel or 0,
			state.airHorizontalVel and string.format("(%.1f,%.1f)", state.airHorizontalVel.X, state.airHorizontalVel.Z) or "nil"
		))
	end
	return wallStuck
end

return GroundedStep
