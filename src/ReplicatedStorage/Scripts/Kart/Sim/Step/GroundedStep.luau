--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: GroundedStep
--[[@description: Integrator's grounded per-tick branch: throttle/brake, drift yaw, wall sweep + slide + steer + overlap push, wall-bounce + kart-contact, surface sit. ]]

local S = require(script.Parent.KartStepShared)
local forwardFromYaw = S.forwardFromYaw
local MathUtil = S.MathUtil
local Wallcast = S.Wallcast
local WallProbe = S.WallProbe
local WallClassify = S.WallClassify
local Steering = S.Steering
local CollectionService = S.CollectionService
local DebugFlags = S.DebugFlags
local MOTION_FALLBACK_MIN_MAG = S.MOTION_FALLBACK_MIN_MAG
local KART_PROBE_TAG = S.KART_PROBE_TAG
local RAMP_TAG = S.RAMP_TAG
local SPIN_STEER_MULT = S.SPIN_STEER_MULT
local ACCEL_LAUNCH_MULT = S.ACCEL_LAUNCH_MULT
local ACCEL_TOP_MULT = S.ACCEL_TOP_MULT
local logOverlapStuck = S.logOverlapStuck
local pushDirFromContacts = S.pushDirFromContacts
local depenetrationStep = S.depenetrationStep
local shouldDropSweepHit = S.shouldDropSweepHit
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
	-- Sweep cframe stays at yaw because the BODY box is yaw-aligned regardless of
	-- slip; only the sweep direction shifts.
	local forwardPre = forwardFromYaw(state.velDirAngle)
	local motionVec = forwardPre * v * dt
	-- Road level under the kart: the reference the wall height-gate measures obstacle
	-- tops against. Use sampled ground, NOT state.position.Y (the center sits
	-- RestingYOffset above the road, which would inflate the bar).
	local groundRefY = surface.groundY
	local groundInst = surface.instance
	local sweep = Wallcast.sweep(state.position, state.yaw, motionVec, stats, rcParams, groundRefY, groundInst)
	if sweep.hit and shouldDropSweepHit(sweep.instance, sweep.planeNormal, motionVec, groundRefY) then
		sweep = { hit = false, distance = 0, planeNormal = Vector3.zero, instance = nil }
	end
	if sweep.hit and sweep.instance and CollectionService:HasTag(sweep.instance, KART_PROBE_TAG) then
		sweep = { hit = false, distance = 0, planeNormal = Vector3.zero, instance = nil }
	end
	-- Step-over: if a ray at ground level + step height clears the obstacle, the
	-- kart drives on top (curbs, seams, uneven ground) and the next surface query
	-- snaps groundY up onto it. Origin anchored to the road (groundRefY), using the
	-- same WALL_MIN_HEIGHT_ABOVE_GROUND bar so "drivable curb" and "wall" agree.
	if sweep.hit then
		local stepHeight = WallClassify.WALL_MIN_HEIGHT_ABOVE_GROUND
		local stepRefY = (groundRefY or (state.position.Y - restingYOffset)) + stepHeight
		local stepRayOrigin = Vector3.new(state.position.X, stepRefY, state.position.Z)
		local stepRayDir = motionVec.Unit * (sweep.distance + 1.0)
		local stepRay = workspace:Raycast(stepRayOrigin, stepRayDir, rcParams)
		if not stepRay then
			sweep = { hit = false, distance = 0, planeNormal = Vector3.zero, instance = nil }
		end
	end

	-- Pre-motion wall probe. Runs every tick: it's the primary detector for walls
	-- beside/behind the kart (hugging a corner, scraping a side wall) that the
	-- forward sweep -- which only looks along the motion direction -- never sees.
	local preContacts = WallProbe.probe(state.position, state.yaw, stats, rcParams, groundRefY, groundInst)
	local preWallNormal, preWallCount = WallProbe.aggregateNormal(preContacts)
	local inWallContact = preWallCount > 0

	-- Wall normal: prefer the exact sweep.planeNormal, else pre-overlap geometry.
	-- Post-overlap fills in below as fallback.
	local wallNormal: Vector3? = nil
	if sweep.hit then
		wallNormal = sweep.planeNormal
	elseif preWallNormal then
		wallNormal = preWallNormal
	end

	-- Project motion onto the wall plane: drop the into-wall component, keep the
	-- tangent (mv unchanged when already along/away, nDot >= 0). WallSlideFriction
	-- is an optional per-tick multiplier on the tangent.
	local function slideAlongWall(mv: Vector3, n: Vector3): Vector3
		local nDot = mv.X * n.X + mv.Z * n.Z
		if nDot >= 0 then
			return mv
		end
		local slideX = mv.X - n.X * nDot
		local slideZ = mv.Z - n.Z * nDot
		local fric = stats.WallSlideFriction or 1.0
		return Vector3.new(slideX * fric, mv.Y, slideZ * fric)
	end

	local totalMove: Vector3
	-- Diagnostic: which wall response branch fired (only written under WALL_LOG).
	local wallBranch = ""
	local wallRedirectedMotion = false  -- slide produced a direction different from motionVec
	if wallNormal then
		totalMove = slideAlongWall(motionVec, wallNormal)
		-- Head-on collapse: when the slide retained less than WallSlideCollapseFraction
		-- of the original magnitude the hit is nearly head-on, so drop motion to zero
		-- (stop dead instead of vibrating perpendicular by tiny crumbs); wall-steer then
		-- rotates yaw until motion can flow again. Under wallV2 don't collapse: slide
		-- keeps the position tangent and WallBounce owns the velocity reflection (one
		-- writer, no fight). Legacy keeps the dead-stop.
		local collapseFrac = stats.WallSlideCollapseFraction or 0.25
		if not state.wallV2 and totalMove.Magnitude < motionVec.Magnitude * collapseFrac then
			totalMove = Vector3.zero
			if DebugFlags.read("WALL_LOG") then
				wallBranch = if sweep.hit then "freeze-sweep" elseif inWallContact then "freeze-overlap" else "freeze"
			end
		else
			if DebugFlags.read("WALL_LOG") then
				wallBranch = if sweep.hit then "slide-sweep" elseif inWallContact then "slide-overlap" else "slide"
			end
			wallRedirectedMotion = (totalMove - motionVec).Magnitude > 1e-3
		end
		state.wallHitFlag = true
		state.wallSlideSource = if sweep.hit then "sweep-slide" else "preOv-slide"
		if sweep.hit and sweep.instance then
			state.wallContactPart = sweep.instance.Name
			state.wallContactDist = sweep.distance
		elseif preContacts[1] then
			state.wallContactPart = preContacts[1].instance.Name
			state.wallContactDist = preContacts[1].distance
		end
		if wallNormal then state.wallContactNormal = wallNormal end
		state.wallResponseAmount = (state.wallResponseAmount or 0)
			+ (totalMove - motionVec).Magnitude
	else
		totalMove = motionVec
	end

	-- Post-motion wall probe: re-project totalMove against any wall the kart would
	-- now touch. Skipped when no wall was found (wallNormal == nil) — the forward
	-- sweep already cleared the destination volume. Catches a SECOND wall (corner)
	-- once a first has redirected motion.
	local postContacts: { WallProbe.Contact } = {}
	local postOverlapWalls = 0
	if wallNormal ~= nil and totalMove.Magnitude > 1e-4 then
		local hypoPos = Vector3.new(
			state.position.X + totalMove.X,
			state.position.Y,
			state.position.Z + totalMove.Z
		)
		postContacts = WallProbe.probe(hypoPos, state.yaw, stats, rcParams, groundRefY, groundInst)
		local postWallNormal, postCount = WallProbe.aggregateNormal(postContacts)
		postOverlapWalls = postCount
		if postWallNormal then
			local prevTotal = totalMove
			totalMove = slideAlongWall(totalMove, postWallNormal)
			if totalMove.Magnitude < prevTotal.Magnitude * 0.05 then
				totalMove = Vector3.zero
				if DebugFlags.read("WALL_LOG") then
					wallBranch = if wallBranch == "" then "freeze-post" else wallBranch .. "->freeze"
				end
			else
				if DebugFlags.read("WALL_LOG") then
					wallBranch = if wallBranch == "" then "slide-post" else wallBranch .. "+slide-post"
				end
				-- Guard against identity slides (motion already tangent): marking
				-- those redirected feeds atan2(motion) into the snap, which for v<0
				-- yields velDir+180 — sign-flips the (velDir, v) encoding and wedges.
				if (totalMove - prevTotal).Magnitude > 1e-3 then
					wallRedirectedMotion = true
				end
			end
			-- Combine pre/sweep and post wall normals: averaging gives the corner
			-- bisector, so wall-steer rotates toward the bisector tangent (out of the
			-- corner) instead of one wall's tangent (which may point into the other).
			if wallNormal then
				local cx = wallNormal.X + postWallNormal.X
				local cz = wallNormal.Z + postWallNormal.Z
				local cmag = math.sqrt(cx * cx + cz * cz)
				if cmag > 1e-3 then
					wallNormal = Vector3.new(cx / cmag, 0, cz / cmag)
				else
					-- Wedged between near-opposite walls: the bisector degenerates, so
					-- prefer the fresh post-motion normal over the stale pre/sweep one.
					wallNormal = postWallNormal
				end
			else
				wallNormal = postWallNormal
			end
			state.wallHitFlag = true
			state.wallSlideSource = "postOv-slide"
			if postContacts[1] then
				state.wallContactPart = postContacts[1].instance.Name
				state.wallContactDist = postContacts[1].distance
			end
			state.wallContactNormal = postWallNormal
		end
	end

	-- velDirAngle snap to the slide direction: preserves slide magnitude through the
	-- end-of-tick velocity projection (else velocity drops to v*sin^2(angle) on
	-- glancing hits). Gated on wallRedirectedMotion (avoid 180-flip on identity
	-- slide), non-degenerate totalMove, and single wall — at corners (2+ walls) the
	-- slide direction varies per tick, so keep velDirAngle on player intent.
	local totalWallCount = preWallCount + postOverlapWalls
	local singleWallContact = (sweep.hit and totalWallCount == 0) or (totalWallCount == 1)
	if wallRedirectedMotion and totalMove.Magnitude > 1e-3 and singleWallContact then
		state.velDirAngle = math.atan2(totalMove.Z, -totalMove.X)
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

	local needsOverlapCheck = sweep.hit

	if DebugFlags.read("SLOPE_LOG") and surface.groundNormal and surface.groundNormal.Y < 0.99 then
		local sn = sweep.planeNormal
		print(string.format(
			"[SLOPE] gnY=%.3f sweepHit=%s sweepN=(%.2f,%.2f,%.2f) sweepDist=%.3f overlapTriggered=%s",
			surface.groundNormal.Y,
			tostring(sweep.hit),
			if sweep.hit then sn.X else 0,
			if sweep.hit then sn.Y else 0,
			if sweep.hit then sn.Z else 0,
			if sweep.hit then sweep.distance else -1,
			tostring(needsOverlapCheck)
		))
	end

	if DebugFlags.read("SLOPE_LOG") and surface.groundNormal and surface.groundNormal.Y < 0.99 and needsOverlapCheck then
		local probeOffset = MathUtil.yawRotate(stats.KartCenter, state.yaw)
		local probePos = Vector3.new(newX + probeOffset.X, state.position.Y + probeOffset.Y, newZ + probeOffset.Z)
		local probeCF = CFrame.new(probePos) * CFrame.fromOrientation(0, state.yaw, 0)
		local probeSz = Vector3.new(halfL * 2, halfH * 2, halfW * 2)
		local parts = workspace:GetPartBoundsInBox(probeCF, probeSz, overlapParams)
		if #parts > 0 then
			local names = {}
			for i, p in parts do
				if i > 6 then break end
				local topY = p.Position.Y + p.Size.Y / 2
				local belowKart = topY < state.position.Y
				local tag = if belowKart then ",GROUND" else ",WALL"
				table.insert(names, string.format("%s(topY=%.2f%s)", p.Name, topY, tag))
			end
			print(string.format("[SLOPE] overlap parts=%d kartY=%.2f: %s", #parts, state.position.Y, table.concat(names, " | ")))
		else
			print(string.format("[SLOPE] overlap empty kartY=%.2f", state.position.Y))
		end
	end

	local translationOverlapPushes = 0
	if needsOverlapCheck then
		local stuck = true
		for _ = 1, stats.WallOverlapMaxIterations do
			local probePos = Vector3.new(newX, state.position.Y, newZ)
			local transContacts = WallProbe.probe(probePos, state.yaw, stats, rcParams, groundRefY, groundInst)
			if #transContacts == 0 then
				stuck = false
				break
			end
			-- Push out along the actual contact normals (preferred over the sweep
			-- normal so side/corner overlaps escape correctly), falling back to the
			-- sweep normal then reverse-motion when they degenerate.
			local pushDir = pushDirFromContacts(transContacts, (if sweep.hit then sweep.planeNormal else Vector3.zero))
			if pushDir.Magnitude < 1e-3 then
				if motionVec.Magnitude > MOTION_FALLBACK_MIN_MAG then
					pushDir = -motionVec.Unit
				else
					break
				end
			end
			-- Move out by the real penetration (capped) so a deep overlap pops free
			-- in ~1 tick instead of crawling out 0.1/iter.
			local step = depenetrationStep(transContacts, stats)
			newX = newX + pushDir.X * step
			newZ = newZ + pushDir.Z * step
			-- wallHitFlag intentionally NOT set: push loops reposition out of overlap
			-- but don't change velocity.
			state.wallPushSource = "trans-overlap"
			state.wallResponseAmount = (state.wallResponseAmount or 0) + step
			state.wallContactPart = transContacts[1].instance.Name
			state.wallContactDist = transContacts[1].distance
			if DebugFlags.read("WALL_LOG") then
				translationOverlapPushes += 1
			end
		end
		if stuck then
			local probeOffset = MathUtil.yawRotate(stats.KartCenter, state.yaw)
			local probeCF = CFrame.new(newX + probeOffset.X, state.position.Y + probeOffset.Y, newZ + probeOffset.Z) * CFrame.fromOrientation(0, state.yaw, 0)
			local probeSz = Vector3.new(halfL * 2, halfH * 2, halfW * 2)
			local parts = workspace:GetPartBoundsInBox(probeCF, probeSz, overlapParams)
			logOverlapStuck("translation grounded", state, surface, parts)
			wallStuck = true
		end
	end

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
	local yawBeforeRotate = 0
	if DebugFlags.read("WALL_LOG") then
		yawBeforeRotate = state.yaw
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

	local rotationOverlapPushes = 0
	local rotationOverlapWalls = 0
	local stuck = true
	for _ = 1, stats.WallOverlapMaxIterations do
		local probePos = Vector3.new(newX, state.position.Y, newZ)
		local rotContacts = WallProbe.probe(probePos, state.yaw, stats, rcParams, groundRefY, groundInst)
		if DebugFlags.read("WALL_LOG") then
			rotationOverlapWalls = math.max(rotationOverlapWalls, #rotContacts)
		end
		if #rotContacts == 0 then
			stuck = false
			break
		end
		local rescueSign = if v >= 0 then 1 else -1
		local fallbackDir = -forwardFromYaw(state.yaw) * rescueSign
		local pushDir = pushDirFromContacts(rotContacts, fallbackDir)
		local step = depenetrationStep(rotContacts, stats)
		newX = newX + pushDir.X * step
		newZ = newZ + pushDir.Z * step
		state.wallPushSource = "rot-overlap"
		state.wallResponseAmount = (state.wallResponseAmount or 0) + step
		state.wallContactPart = rotContacts[1].instance.Name
		state.wallContactDist = rotContacts[1].distance
		if DebugFlags.read("WALL_LOG") then
			rotationOverlapPushes += 1
		end
	end
	if stuck then
		local probeOffset = MathUtil.yawRotate(stats.KartCenter, state.yaw)
		local probeCF = CFrame.new(newX + probeOffset.X, state.position.Y + probeOffset.Y, newZ + probeOffset.Z) * CFrame.fromOrientation(0, state.yaw, 0)
		local probeSz = Vector3.new(halfL * 2, halfH * 2, halfW * 2)
		local parts = workspace:GetPartBoundsInBox(probeCF, probeSz, overlapParams)
		logOverlapStuck("rotation-clip", state, surface, parts)
		wallStuck = true
	end

	if DebugFlags.read("WALL_LOG") and (state.wallHitFlag or prevWallHitFlag) then
		local snormal = sweep.planeNormal
		local mvMag = motionVec.Magnitude
		local tmMag = math.sqrt(totalMove.X * totalMove.X + totalMove.Z * totalMove.Z)
		local slipDeg = math.deg(MathUtil.shortestArcDelta(state.yaw, state.velDirAngle))
		local wn = wallNormal or Vector3.zero
		print(string.format(
			"[WALL] tick=%d branch=%s prevFlag=%s preOv=%d sweepHit=%s sweepDist=%.3f n=(%.2f,%.2f,%.2f) postOv=%d wallN=(%.2f,%.2f) thr=%s brk=%s steer=%.2f v=%.2f motionMag=%.3f totalMoveMag=%.3f tOvPush=%d rOvPush=%d rOvWalls=%d yawBase=%.3f yawRate=%.3f override=%s yawDelta(deg)=%.3f yaw(deg)=%.2f velDir(deg)=%.2f slip(deg)=%.2f",
			input.tick,
			wallBranch,
			tostring(prevWallHitFlag),
			preWallCount,
			tostring(sweep.hit),
			if sweep.hit then sweep.distance else -1,
			snormal.X, snormal.Y, snormal.Z,
			postOverlapWalls,
			wn.X, wn.Z,
			tostring(input.throttle),
			tostring(input.brake),
			input.steer,
			state.velocity,
			mvMag,
			tmMag,
			translationOverlapPushes,
			rotationOverlapPushes,
			rotationOverlapWalls,
			yawRateBase,
			yawRate,
			tostring(wallOverrideFired),
			math.deg(state.yaw - yawBeforeRotate),
			math.deg(state.yaw),
			math.deg(state.velDirAngle),
			slipDeg
		))
	end

	-- Velocity = horizontal motion projected onto the live velDirAngle. The slide
	-- snap above preserves slide magnitude; head-on collapse (totalMove := 0) drops
	-- velocity to 0; a clean tick is identity (velDirAngle == forwardPre).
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
