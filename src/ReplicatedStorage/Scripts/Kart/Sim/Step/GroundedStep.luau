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
local depenetrationStep = S.depenetrationStep
local WallBounce = require(script.Parent.WallBounce)
local KartContact = require(script.Parent.KartContact)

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
	local forwardPre = forwardFromYaw(state.velDirAngle)
	local motionVec = forwardPre * v * dt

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
			local wallSteerTau = stats.WallSteerTau or 0.35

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
				scale = 0.25                     -- input fights: very weak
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
	-- push out along the slim probe's contact normals.
	if state.wallHitFlag or prevWallHitFlag then
		for _ = 1, 2 do
			local contacts = WallProbe.probe(Vector3.new(newX, state.position.Y, newZ), state.yaw, stats, rcParams)
			if #contacts == 0 then
				break
			end
			local pushDir = pushDirFromContacts(contacts, wallNormal or Vector3.zero)
			if pushDir.Magnitude < 1e-3 then
				break
			end
			local step = depenetrationStep(contacts, stats)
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

	-- Velocity = horizontal motion projected onto the live velDirAngle. The slide
	-- snap above preserves slide magnitude; a head-on hit leaves near-zero
	-- displacement so velocity dies naturally; a clean tick is identity.
	local horizMove = Vector3.new(totalMove.X, 0, totalMove.Z)
	local forwardForVelocity = forwardFromYaw(state.velDirAngle)
	state.velocity = horizMove:Dot(forwardForVelocity) / dt
	state.verticalVel = 0
	state.airHorizontalVel = nil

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
		local restY = (surface.footprintGroundY or (surface.groundY :: number)) + restingYOffset
		if math.abs(restY - state.chassisY) > stats.SuspTeleportSnap then
			-- Big delta = teleport/unstuck/respawn — snap, don't spring across it.
			state.chassisY = restY
			state.chassisYVel = 0
		else
			local omega = 2 * math.pi * stats.SuspFreq
			local k = omega * omega
			local c = 2 * omega -- zeta = 1 (critical)
			-- Semi-implicit Euler (stable for stiff springs at fixed dt).
			local a = -k * (state.chassisY - restY) - c * state.chassisYVel
			state.chassisYVel = state.chassisYVel + a * dt
			state.chassisY = state.chassisY + state.chassisYVel * dt
			-- Hard floor: never sink more than SuspMaxPenetration below rest.
			local floorY = restY - stats.SuspMaxPenetration
			if state.chassisY < floorY then
				state.chassisY = floorY
				if state.chassisYVel < 0 then state.chassisYVel = 0 end
			end
			-- Hard ceiling: on a fast descent the spring lags above the dropping rest
			-- height; left unbounded the lag crosses SuspTeleportSnap and the branch
			-- above teleports the body down in chunks. Cap the lag just under that
			-- threshold so a steep descent tracks smoothly instead.
			local ceilY = restY + (stats.SuspTeleportSnap - 1)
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
	-- Tick-count consecutive ticks on a Ramp-tagged surface so the air-branch
	-- ramp-launch refuses single-tick blips and fires only on intentional ramps.
	local onRamp = surface.instance ~= nil
		and CollectionService:HasTag(surface.instance, RAMP_TAG)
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
