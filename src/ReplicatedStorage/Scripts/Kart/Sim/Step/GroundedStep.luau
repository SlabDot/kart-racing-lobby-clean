--!strict
--!native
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
local ObstacleConfig = S.ObstacleConfig

-- The ramp's speed, paid on ENTRY so the ramp drives the kart up its own face -- a bigger launch off
-- the lip, and the tail of it still running on landing. Max-rule like a panel: never stacks.
local function bankRampBoost(state: any, ramp: Instance)
	local mag = ramp:GetAttribute(ObstacleConfig.BOOST_POWER_ATTR)
	local dur = ramp:GetAttribute(ObstacleConfig.BOOST_DURATION_ATTR)
	if typeof(mag) ~= "number" or typeof(dur) ~= "number" or mag <= 0 or dur <= 0 then
		return
	end
	if mag > state.boostMagnitude then
		state.boostMagnitude = mag
		state.boostCapOnly = false
	end
	if dur > state.boostTimer then
		state.boostTimer = dur
	end
	state.padBoostFlag = true
end
local DriftTune = S.DriftTune
local SPIN_STEER_MULT = S.SPIN_STEER_MULT
local DRIFT_BLEND_TAU = 0.12
local ACCEL_LAUNCH_MULT = S.ACCEL_LAUNCH_MULT
local ACCEL_TOP_MULT = S.ACCEL_TOP_MULT
local pushDirFromContacts = S.pushDirFromContacts
local WallBounce = require(script.Parent.WallBounce)
local KartContact = require(script.Parent.KartContact)

-- Push JUST clear (+SKIN), never a fixed floor: overshooting a shallow contact pops the kart off the wall every tick.
local WALL_EVICT_MIN_PEN = 0.02
local WALL_EVICT_SKIN = 0.03

-- MUST match SurfaceFollow's WHEEL_RATIO so the spring lever arms line up with where wheelGroundY was sampled.
local SUSP_WHEEL_RATIO = 0.7

-- Ease seconds for state.smoothNormal (Kart_SuspNormalTau); the lag rejects seam spikes and holds the box ramp-tilted across a crest.
local NORMAL_SMOOTH_TAU = 0.08

-- Anti-fling cap over the ground's rise rate; must stay UNDER the takeoff threshold (5) or the mirrored verticalVel trips jumpArc on flat ground.
local HEAVE_UP_MARGIN = 3

-- Surface speed caps ease DOWN at this rate, snap UP (Kart_SurfaceMultFallRate); a raw drop reads as a brake tap.
local SURFACE_MULT_FALL_RATE = 0.15

-- Per-authority: own kart reads the client's attr, bots the server's. Absent -> the frozen stat.
local function readSuspNum(attr: string, default: number): number
	return LiveAttr.num(attr, default)
end

local GroundedStep = {}

-- Mutates `state` in place; returns wallStuck (an overlap loop exhausted its budget) for the caller's anti-tunneling rollback.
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
	-- Clear stale ride state so a ride that touched down doesn't block re-entry on the next wall.
	if state.wallRideActive then
		state.wallRideActive = false
		state.wallRideNormal = nil
		state.wallRideGrace = 0
	end

	-- Collision normal, eased from the LIVE footprint normal and decoupled from the cosmetic tilt so the visual spring can't move the collision volume.
	-- Held on a partial/absent sample so a spike can't swing it.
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
	local boosting = state.boostTimer > 0
	-- Non-boosted cap on purpose: a panel boost must not move the threshold and fail an already-qualified driver.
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
	-- Mirrored in Kart/TopSpeed for the speedometer and the bots.
	local driftBonus = if state.drift
		then DriftTune.num(stats, "DriftTopSpeedBonus") + DriftTune.num(stats, "DriftTopSpeedBonusPerTier") * state.driftTier
		else 0
	local topSpeed = (stats.BaseTopSpeed + boostBonus + driftBonus + state.sustainBonus + state.catchupBonus
		+ (state.draftBonus or 0)) * coinFactor * speedMult
	local PEDAL_EASE = 0.4 -- share of RollingFriction used to settle down onto a lowered stick
	local pedal = if boosting then 1 else math.clamp(input.throttleAmount or 1, 0, 1)
	local pedalTop = topSpeed * pedal
	local v = state.velocity
	local surfFric = surface.frictionMult or 1
	local speedFrac = if topSpeed > 1e-3 then math.clamp(math.abs(v) / topSpeed, 0, 1) else 0
	local launchMult = stats.AccelLaunchMult or ACCEL_LAUNCH_MULT
	local accelCurve = launchMult + ((stats.AccelTopMult or ACCEL_TOP_MULT) - launchMult) * speedFrac
	-- A drift release (boostCapOnly) takes only a blend of the boost curve, and only on the gas; nitro/panels/rev launch take all of it.
	local boostCurveShare = if not boosting
		then 0
		elseif not state.boostCapOnly then 1
		elseif input.throttle then DriftTune.num(stats, "DriftReleaseAccelBlend")
		else 0
	if boostCurveShare > 0 then
		local launch = stats.BoostAccelLaunchMult or ACCEL_LAUNCH_MULT
		local top = stats.BoostAccelTopMult or ACCEL_TOP_MULT
		-- Eased in on the SAME envelope as the cap, else the multiplier steps 0.3 -> 1.8 in one frame; boostRamp is 1 for every non-drift boost.
		accelCurve += (launch + (top - launch) * speedFrac - accelCurve) * (state.boostRamp or 1) * boostCurveShare
	end
	local accel = stats.BaseAccel * accelMult * accelCurve * (1 + state.catchupAccel) * (0.5 + 0.5 * pedal)
	if state.drift then
		accel = accel * DriftTune.num(stats, "DriftAccelMult")
	end

	-- CutTheBrakes: brake input is dead, so the kart only coasts down via rolling friction.
	local braking = input.brake and not state.brakesCut
	-- Must mirror the accelerate branch below: a boost not being applied this tick must not show flames either.
	state.boostActive = boosting
		and state.bounceStunTicksRemaining == 0
		and not input.slow
		and not braking
		and (input.throttle or not state.boostCapOnly)

	if state.bounceStunTicksRemaining > 0 then
		if v > 0 then
			v = math.max(0, v - stats.RollingFriction * surfFric * dt)
		elseif v < 0 then
			v = math.min(0, v + stats.RollingFriction * surfFric * dt)
		end
	elseif input.slow then
		-- Space has PRIORITY over throttle (no reverse), which is what makes W+Space at a stop a burnout.
		if v > 0 then
			v = math.max(0, v - stats.BrakeAccel * surfFric * dt)
		elseif v < 0 then
			v = math.min(0, v + stats.BrakeAccel * surfFric * dt)
		end
	-- `boosting` opens this branch off the gas so nitro/panels still carry you; a cap-only drift release must NOT, or the ceiling drives the kart itself.
	elseif (input.throttle or (boosting and not state.boostCapOnly)) and not braking then
		if math.abs(v) < 1e-3 then
			state.velDirAngle = state.yaw
		end
		local fwdYaw = forwardFromYaw(state.yaw)
		local fwdMotion = forwardFromYaw(state.velDirAngle)
		local cosSlip = fwdYaw.X * fwdMotion.X + fwdYaw.Z * fwdMotion.Z
		if v < -1e-3 then
			-- Turn-around, not engine accel: at BaseAccel the kart keeps travelling backwards for ~2s with W held.
			local turnAround = if state.revPivotUntil ~= nil and os.clock() < (state.revPivotUntil :: number)
				then DriftTune.num(stats, "ReversePivotExitAccel")
				else stats.BrakeAccel * surfFric
			v = v + turnAround * dt
		elseif v > 1e-3 and cosSlip < 0 then
			-- Motion is backward of yaw (post-bounce): decelerate rather than add speed in the bounce direction.
			v = math.max(0, v - accel * dt)
		elseif v < pedalTop then
			v = math.min(pedalTop, v + accel * dt)
		elseif v > topSpeed then
			v = math.max(topSpeed, v - stats.OverspeedDecay * dt)
		elseif v > pedalTop then
			-- Easing the stick down drifts to the new speed; OverspeedDecay or full RollingFriction reads as a brake.
			v = math.max(pedalTop, v - stats.RollingFriction * PEDAL_EASE * surfFric * dt)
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
		-- Ramp rollback: g*sin(theta) projected onto velDirAngle. The angle threshold + persist ticks gate micro-geometry so a stopped kart doesn't seismograph.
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
					-- Multiplier 1.0 is a FRICTIONLESS slope, which makes anything past ~8.5deg unclimbable; 0 = no rollback.
					local rbMult = LiveAttr.num("Kart_RampRollbackMult", stats.RampRollbackMultiplier)
					local accel = stats.Gravity * math.sin(slopeAngle) * rbMult
					v = v + accel * along * dt
				end
			end
		end
	end

	-- Drive ALONG the ground plane: a flat-horizontal motion vector on a ramp has an into-surface component the slide silently absorbs, bleeding climb speed.
	-- Tilt to the STEEPER of live and smoothed normal -- live leads at a ramp base, the lagging smoothed one rides the box over a crest seam instead of reading it as a wall.
	local smoothN = state.smoothNormal
	local liveN = if surface.groundNormal and not surface.partialHit then surface.groundNormal else nil
	local driveNormal = if liveN and liveN.Y < smoothN.Y then liveN else smoothN
	local forwardPre = forwardFromYaw(state.velDirAngle)
	local gnDrive = driveNormal
	local surfForward = forwardPre - gnDrive * forwardPre:Dot(gnDrive)
	surfForward = if surfForward.Magnitude > 1e-4 then surfForward.Unit else forwardPre
	local motionVec = surfForward * v * dt

	-- Blockcast IGNORES any wall the volume STARTS inside, so crept-in penetration tunnels silently (no hit -> no wallHitFlag -> no post-move push). Evict first, every tick.
	-- Bots (SimLiteWalls) probe every 4th tick away from contact -- this 8-ray probe is most of what open-road driving costs.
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
			-- Sum of ALL contact normals: at an inside corner the diagonal clears both faces (no ping-pong).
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
		-- Never raise wallHitFlag here: a quiet un-embed would trip wall-steer/velocity re-projection and jitter yaw.
		if evicted then
			state.position = Vector3.new(px, state.position.Y, pz)
		end
	end

	-- Vertical stays owned by the surface follow below (motionVec.Y == 0).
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
		-- Presentational only: the impact FX/sound threshold reads it so a graze stays silent.
		local preFwd = forwardFromYaw(prevVelDirAngle)
		local approach = -(preFwd.X * wallNormal.X + preFwd.Z * wallNormal.Z) * preTickVel
		state.wallImpactSpeed = math.max(0, approach)
		-- ~0.3s of grace: the contact flag only exists on ticks the sweep moves, so a kart nose-in with no throttle would never get steer authority.
		state.wallTouchGraceTicks = 18
	end

	-- Snap velDirAngle to the slide so the end-of-tick projection keeps its magnitude. Forward only: for v<0 atan2 gives velDir+180 and sign-flips the encoding.
	local horizMoveVec = Vector3.new(totalMove.X, 0, totalMove.Z)
	if wallNormal and v > 0 and horizMoveVec.Magnitude > 1e-3
		and (horizMoveVec - Vector3.new(motionVec.X, 0, motionVec.Z)).Magnitude > 1e-3
	then
		state.velDirAngle = math.atan2(horizMoveVec.Z, -horizMoveVec.X)
	end

	-- No auto wall-steer: walls redirect MOTION, never yaw. Facing stays the player's through every contact.

	local newX = state.position.X + totalMove.X
	local newZ = state.position.Z + totalMove.Z

	local yawRateBase = Steering.computeYawRate(state, input, stats)
	local yawRate = yawRateBase
	-- Drift+Nitro spin steers freely (not drift-locked); velDirAngle is deliberately NOT snapped to yaw so the surge curves rather than turns.
	local spinControl = state.driftSpinUntil ~= nil
		and os.clock() < (state.driftSpinUntil :: number)
	if spinControl then
		yawRate = yawRateBase * SPIN_STEER_MULT
	elseif state.drift then
		-- Rate sign is driftDir (locked at hop), not input.steer; live steer only modulates magnitude.
		local mag = Steering.yawRateMagAt(state.velocity, stats) * DriftTune.num(stats, "DriftYawMultiplier")
		-- Blend on steer MAGNITUDE, not sign, or an analog stick's 10% tilt rotates as hard as a keyboard's ±1.
		local amount = math.min(math.abs(input.steer), 1)
		local blend = DriftTune.num(stats, "DriftSteerNeutralMul")
		if amount >= 0.1 then
			local target = if input.steer * state.driftDir > 0
				then DriftTune.num(stats, "DriftSteerInwardMul")
				else DriftTune.num(stats, "DriftSteerOutwardMul")
			blend = blend + (target - blend) * amount
		end
		local prevBlend = state.driftBlend or blend
		blend = prevBlend + (blend - prevBlend) * (1 - math.exp(-stats.FixedDt / DRIFT_BLEND_TAU))
		state.driftBlend = blend
		-- Mirrors the inversion Steering applies outside drift.
		local reverseSign = if state.velocity < -0.01 then -1 else 1
		-- driftYawDir, not driftDir: the eased side, so a flip crosses through zero instead of
		-- inverting the rate in one tick. The blend above still reads the crisp driftDir (intent).
		yawRate = state.driftYawDir * mag * blend * reverseSign
	end
	if not state.drift then
		state.driftBlend = nil
	end
	-- Head-on contact collapses velocity, zeroing Steering's speed gate and leaving no yaw authority; force LowSpeedYawRate so the player can pivot off the wall.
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

	-- Outside drift, Tick.run keeps velDirAngle locked to yaw instead.
	if state.drift then
		local slip = MathUtil.shortestArcDelta(state.yaw, state.velDirAngle)
		if math.abs(slip) > DriftTune.num(stats, "DriftMaxSlipAngle") then
			local sign = if slip > 0 then 1 else -1
			state.velDirAngle = state.yaw - sign * DriftTune.num(stats, "DriftMaxSlipAngle")
		end
	end

	-- Must fully evict in ONE tick: residual penetration makes next tick's sweep start inside the wall and slide through it.
	if state.wallHitFlag or prevWallHitFlag then
		for _ = 1, 4 do
			local contacts = WallProbe.probeAll(Vector3.new(newX, state.position.Y, newZ), state.yaw, stats, rcParams, overlapParams)
			local pen = WallProbe.maxPenetration(contacts)
			-- Resting against the wall (pen ~ 0) must be left alone or it pops off every tick.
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

	-- Project onto the GROUND-PLANE forward, not the flat horizontal: otherwise a climb drops its uphill component and reads as braking on ramps.
	local forwardForVelocity = forwardFromYaw(state.velDirAngle)
	local gn = driveNormal
	local rampForward = forwardForVelocity - gn * forwardForVelocity:Dot(gn)
	rampForward = if rampForward.Magnitude > 1e-4 then rampForward.Unit else forwardForVelocity
	state.velocity = totalMove:Dot(rampForward) / dt
	-- Captured every grounded tick so a ramp takeoff uses the last SOLID on-ramp value, not the ambiguous crest normal.
	state.groundVel3D = rampForward * state.velocity
	state.verticalVel = 0
	state.airHorizontalVel = nil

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

	-- Slide alone gives no rebound on a head-on hit.
	WallBounce.apply(state, wallNormal, prevVelDirAngle, preTickVel, prevYaw, stats, moveRes.wallInstance)

	-- Two-pass and against PRE-tick velocity so the resolution is order-independent.
	newX, newZ = KartContact.resolve(state, newX, newZ, prevVelDirAngle, preTickVel, prevYaw, halfL, halfW,
		stats, world, surface, overlapParams, rcParams, driveNormal)

	if state.simSusp then
		-- Each wheel is a spring measured ALONG the body down-axis, applied as a wrench; tilt is EMERGENT, so there is no slopeRideOffset or tilt target anywhere.
		-- Yaw torque is deliberately omitted -- yaw is gameplay-owned.
		local wheelGY = surface.wheelGroundY

		-- Unscaled half-extents (NOT ctx.halfL/halfW): SurfaceFollow samples the wheels at the unscaled spread.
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

		-- SurfaceFollow already nil'd any wheel past its reach, so edge handling stays in one place.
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

		-- Mass-normalized: forces ARE accelerations. One frequency drives BOTH heave and tilt.
		local freq = readSuspNum("Kart_SuspFrequency", stats.SuspFrequency)
		local zeta = readSuspNum("Kart_SuspDampRatio", stats.SuspDampRatio)
		local sag = readSuspNum("Kart_SuspSag", stats.SuspSag) * (sizeScale or 1)
		local stiff = (2 * math.pi * freq) ^ 2
		local damp = 2 * zeta * math.sqrt(stiff)
		local restFlat = stats.RestingYOffset * (sizeScale or 1) -- PERPENDICULAR rest (measure handles slope; no /cos)
		local maxTravel = restFlat + sag
		local loadG = stiff * sag
		-- Per-wheel cap so a wheel that suddenly finds ground far below can't detonate the body upward.
		local maxForce = loadG * readSuspNum("Kart_SuspMaxForceMult", stats.SuspMaxForceMult)
		-- cos(tilt): vertical component of the body up-axis.
		local bodyUpY = 1 / math.sqrt(1 + state.chassisPitch * state.chassisPitch + state.chassisRoll * state.chassisRoll)

		-- For the teleport-snap detector and the safety rails only; the springs themselves use per-wheel g.
		local refGroundY = surface.footprintGroundY or (surface.groundY :: number)
		local restYRaw = refGroundY + restFlat

		-- The damper measures mount velocity RELATIVE to the rising ground, else a steady climb carries a standing sag.
		local justLanded = ctx.prevGrounded == false
		local rawRate = if (state.prevRestY and not justLanded) then (restYRaw - state.prevRestY) / dt else 0
		rawRate = math.clamp(rawRate, -80, 80)
		state.prevRestY = restYRaw
		-- Tau must stay short: this rate feeds position forward, and at 0.14 the body sank ~2.5 studs on ramp entry before catching up.
		local ffAlpha = 1 - math.exp(-dt / 0.05)
		state.restYVelSmooth = (state.restYVelSmooth or 0) + (rawRate - (state.restYVelSmooth or 0)) * ffAlpha
		local groundVel = state.restYVelSmooth or 0

		if math.abs(restYRaw - state.chassisY) > stats.SuspTeleportSnap then
			-- Teleport/unstuck/respawn: snap instead of springing across the warp.
			state.chassisY = restYRaw
			state.chassisYVel = 0
			state.restYVelSmooth = 0
			state.chassisPitch = 0
			state.chassisPitchVel = 0
			state.chassisRoll = 0
			state.chassisRollVel = 0
			-- Snap the collision normal too, or a stale one mis-tilts the box for a few ticks after the warp.
			state.smoothNormal = if surface.groundNormal and not surface.partialHit then surface.groundNormal else Vector3.yAxis
			for i = 1, 4 do if g[i] then gsm[i] = g[i] :: number end end
		else
			local sumFy, pitchTorque, rollTorque = 0, 0, 0
			local nSup = 0
			local maxTravelSeen, maxFmagSeen = 0, 0 -- diagnostics only
			local dbgTravel: { number } = { 0, 0, 0, 0 } -- [WHEEL] log capture
			local dbgForce: { number } = { 0, 0, 0, 0 }
			for i = 1, 4 do
				local gi = g[i]
				if gi ~= nil then
					-- Undo the low-pass's steady-climb lag (groundVel*groundTau), else travel goes negative and the wheels phantom-extend; seam spikes aren't a steady rate so smoothing still rejects them.
					gi += groundVel * groundTau
					-- Perpendicular compression along bodyDown: the vertical ride height falls out as restFlat/cos(slope) with no explicit slope term.
					local mountY = state.chassisY + state.chassisPitch * Lx[i] + state.chassisRoll * Wz[i]
					local yDown = bodyUpY * (mountY - gi)
					local travel = maxTravel - yDown -- + = compressed; <= 0 -> wheel hangs, no force
					dbgTravel[i] = travel
					if travel > maxTravelSeen then maxTravelSeen = travel end
					if travel > 0 then
						local mountVelY = state.chassisYVel + state.chassisPitchVel * Lx[i]
							+ state.chassisRollVel * Wz[i] - groundVel
						local fMag = math.max(0, stiff * travel - damp * bodyUpY * mountVelY) -- push-only
						fMag = math.min(fMag, maxForce)
						dbgForce[i] = fMag
						if fMag > maxFmagSeen then maxFmagSeen = fMag end
						if fMag > 0 then
							sumFy += fMag * bodyUpY
							pitchTorque += fMag * Lx[i]
							rollTorque += fMag * Wz[i]
							nSup += 1
						end
					end
				end
			end

			-- The wrench needs >= 2 wheels to define an attitude; below that a lone grazing wheel tumbles the body and sinks chassisY.
			-- Partial support is debounced so brief ramp-entry wheel-lifts don't toggle the cap (the corner jitter).
			if nSup < 4 then state.partialTicks = (state.partialTicks or 0) + 1 else state.partialTicks = 0 end
			local partialActive = (state.partialTicks or 0) >= readSuspNum("Kart_SuspPartialHoldTicks", 6)
			-- Fires on ANY support change, not partialActive edges: a kart frozen on one wheel never toggles it.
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
			-- Left alone, a hanging corner rolls the body so far into the drop that it PIVOTS on the edge and lifts the opposite wheels off.
			if partialActive then
				stabilize = stabilize * readSuspNum("Kart_SuspPartialLevelGain", 6.0)
			end
			local angDamp = readSuspNum("Kart_SuspAngVelDamp", stats.SuspAngVelDamp)
			local angClamp = readSuspNum("Kart_SuspAngVelClamp", stats.SuspAngVelClamp)
			-- The attitude the body SHOULD rest at; the settle target and clamp anchor below.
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
			-- Settle toward the MEASURED ground, never world zero, which would fight every legitimate slope.
			-- Needed because SuspStabilize * SuspPartialLevelGain is 0 * 6 = 0, so nothing else re-levels a kart landed on two wheels.
			local settle = if partialActive then readSuspNum("Kart_SuspPartialSettle", 8.0) else 0
			local restVertical = refGroundY + restFlat / bodyUpY
			local floorClamped, ceilClamped = false, false
			if nSup >= 2 then
				-- The weight term MUST scale by bodyUpY (=cos tilt) -- perpendicular springs only carry gravity's perpendicular component, else the body sinks into every ramp.
				state.chassisYVel += (sumFy / 4 - loadG * bodyUpY) * dt
				-- Catch-up relaxes the anti-fling cap only while the ground genuinely RISES, so a ramp entry isn't clawed back at 3 studs/s while the flat-ground landing cap stays intact.
				local catchUp = 0
				if groundVel > 5 then
					catchUp = math.max(0, restVertical - state.chassisY)
						* readSuspNum("Kart_SuspCatchUpGain", stats.SuspCatchUpGain)
				end
				local heaveUpCap = math.max(0, groundVel) + HEAVE_UP_MARGIN + catchUp
				if state.chassisYVel > heaveUpCap then
					state.chassisYVel = heaveUpCap
				end
				-- Gravity alone can't match a fast drop (-48 studs/s lagged 5+ studs in 12 ticks and detached the Integrator), so follow the falling ground at its own rate.
				-- Gated on being above rest so a legitimate spring rebound is never rammed back into the road.
				local aboveRest = state.chassisY - restVertical > 0
				if groundVel < 0 and aboveRest and state.chassisYVel > groundVel
					and LiveAttr.bool("Kart_DownhillStick", true)
				then
					state.chassisYVel = groundVel
				end
				state.chassisY += state.chassisYVel * dt
				-- No position feed-forward here: g is already lag-compensated, and adding one double-fed and floated the body ~2 studs on a climb.

				-- Scale tilt torque down while a wheel hangs, or the unbalanced remaining wheels SNAP the body toward the gap in one tick.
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
				-- Gradients = tan of the max angle.
				local maxPitch = math.tan(stats.SuspMaxPitchRad)
				local maxRoll = math.tan(stats.SuspMaxRollRad)
				-- With a wheel hanging the remaining springs are wildly asymmetric and pin the body at the full clamp, tilted diagonally into the missing corner.
				if partialActive then
					local pm = math.tan(readSuspNum("Kart_SuspPartialMaxTiltRad", math.rad(5)))
					-- Bound around the SURFACE, not world zero: anchored at zero this flattens a correctly-pitched body on a steep hill to 5deg.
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

				-- Rails stay loose so they only catch a pathological fling, never fight the spring; the sink half is capped at body clearance or short karts sink through the road.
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
				-- Under 2 wheels the body must FALL, not freeze: freezing it hopped (a wheel catches and the spring shoves the still-high body up).
				state.chassisY = state.position.Y
				state.chassisYVel -= stats.Gravity * dt
				-- Same downhill follow as the supported branch: a steeply dropping road lands here and gravity alone loses it.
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

			-- Per-corner contact trace (Kart_WHEEL_LOG): L = live raycast, H = held stale height that still counts as support, - = miss.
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
		-- COSMETIC only (round-trips ChassisTilt's asin decode); collision/rollback read the geometry smoothNormal instead.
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
	-- blips. Read the geometry normal (smoothNormal), not the springy body tilt, so a lagging visual
	-- tilt can't mis-time the launch.
	local slopeNow = math.acos(math.clamp((state.smoothNormal or Vector3.yAxis).Y, -1, 1))
	-- A TAGGED ramp is a ramp AT ANY ANGLE. Authored ramps differ, and the measured slope is not the
	-- ramp's own anyway: it flattens the moment part of the kart is off the deck, which is how a ramp
	-- with two wheels on it used to pay no boost and launch nothing. Untagged terrain still earns the
	-- title by being steep enough. Memoised, so this is a table lookup a tick.
	local inst = surface.instance
	local isRamp = S.isRamp(inst)
	if isRamp or slopeNow >= stats.MinRampAngle then
		state.rampTickCount = state.rampTickCount + 1
	else
		state.rampTickCount = 0
	end
	if isRamp then
		-- Fresh contact = a different ramp, or this one again after the latch lapsed. Bouncing up one
		-- ramp is the same contact throughout, so it can only ever pay once.
		local fresh = inst ~= state.rampSurface
			or input.tick - (state.rampSurfaceTick or -math.huge) > S.RAMP_LATCH_TICKS
		state.rampSurface = inst
		state.rampSurfaceTick = input.tick
		if fresh then
			bankRampBoost(state, inst :: Instance)
		end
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
