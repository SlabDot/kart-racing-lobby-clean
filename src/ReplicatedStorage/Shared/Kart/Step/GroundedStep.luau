--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: GroundedStep
--[[@description:
	The integrator's GROUNDED per-tick branch, extracted verbatim from
	Integrator.step: throttle/brake, drift yaw, wall sweep + slide + steer +
	overlap push, wall-bounce + kart-contact (delegated), and surface sit.
]]

local S = require(script.Parent.KartStepShared)
local forwardFromYaw = S.forwardFromYaw
local MathUtil = S.MathUtil
local Wallcast = S.Wallcast
local WallProbe = S.WallProbe
local WallClassify = S.WallClassify
local Steering = S.Steering
local CollectionService = S.CollectionService
local DebugFlags = S.DebugFlags
local CEILING_FLOOR_NORMAL_Y = S.CEILING_FLOOR_NORMAL_Y
local SEAM_NORMAL_Y_DELTA = S.SEAM_NORMAL_Y_DELTA
local MOTION_FALLBACK_MIN_MAG = S.MOTION_FALLBACK_MIN_MAG
local KART_PROBE_TAG = S.KART_PROBE_TAG
local RAMP_TAG = S.RAMP_TAG
local WALL_RIDE_TAG = S.WALL_RIDE_TAG
local WALL_RIDE_GRACE_TICKS = S.WALL_RIDE_GRACE_TICKS
local WALL_FOLLOW_ALPHA = S.WALL_FOLLOW_ALPHA
local STEER_RESPONSE_RATE = S.STEER_RESPONSE_RATE
local SPIN_STEER_MULT = S.SPIN_STEER_MULT
local ACCEL_LAUNCH_MULT = S.ACCEL_LAUNCH_MULT
local ACCEL_TOP_MULT = S.ACCEL_TOP_MULT
local DEBUG_ATTRIBUTE = S.DEBUG_ATTRIBUTE
local groundDebugEnabled = S.groundDebugEnabled
local wallRideLogEnabled = S.wallRideLogEnabled
local logOverlapStuck = S.logOverlapStuck
local pushDirFromContacts = S.pushDirFromContacts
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
	-- Any time we're genuinely on the ground we are NOT wall-riding. Clear
	-- stale ride state so a ride that touched down doesn't block re-entry on
	-- the next wall. (The grounded→ride entry above runs BEFORE this branch
	-- and flips grounded=false, so a fresh entry never reaches here.)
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
	-- Sustain-boost eligibility uses the non-boosted driving cap. Panel
	-- boosts can raise gameplay topSpeed below, but they should not move
	-- the sustain threshold and make an already-qualified driver fail it.
	-- Tested against state.velocity (last tick's end velocity). The gate
	-- also requires forward throttle and no drift - letting off the throttle
	-- or breaking into a drift is what cues the bonus to decay. While the
	-- gate holds, sustainTimer counts up and past SustainBoostHoldTime the
	-- bonus ramps up at RampUpRate toward SustainBoostMagnitude. On any
	-- gate break the timer resets and the bonus ramps down at RampDownRate
	-- (set faster than ramp-up so falloff bites harder than buildup). In air
	-- this block is skipped so brief hops freeze both timer and bonus rather
	-- than reset them.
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
	local topSpeed = (stats.BaseTopSpeed + boostBonus + state.sustainBonus) * coinFactor * speedMult
	local v = state.velocity
	-- Surface grip: scales how fast the kart bleeds/brakes to a stop. < 1 on
	-- loose surfaces (sand/ice) so you slide and take longer to stop; 1 on road.
	local surfFric = surface.frictionMult or 1
	-- RL-style throttle curve: punchy at low speed, easing toward the cap.
	local speedFrac = if topSpeed > 1e-3 then math.clamp(math.abs(v) / topSpeed, 0, 1) else 0
	local accelCurve = ACCEL_LAUNCH_MULT + (ACCEL_TOP_MULT - ACCEL_LAUNCH_MULT) * speedFrac
	local accel = stats.BaseAccel * accelMult * accelCurve

	-- CutTheBrakes: while brakesCut is set (Effects BrakesCut kind), the
	-- brake input is dead -- the kart can only coast down via rolling
	-- friction, never hard-brake or reverse. Throttle still wins if both
	-- are held. Treating brake as unpressed routes those cases to the
	-- throttle / coast branches below.
	local braking = input.brake and not state.brakesCut

	if state.bounceStunTicksRemaining > 0 then
		-- Throttle and brake muted during post-collision stun so the knockback is visible instead of being instantly canceled by held input.
		if v > 0 then
			v = math.max(0, v - stats.RollingFriction * surfFric * dt)
		elseif v < 0 then
			v = math.min(0, v + stats.RollingFriction * surfFric * dt)
		end
	elseif input.slow then
		-- Space = brake (frana) with PRIORITY over throttle: ease to 0 and HOLD
		-- (no reverse). Because it wins over W, holding W + Space at a stop is a
		-- real-life burnout -- the gas fights the held brake, so the kart stays
		-- planted and revs (ChassisTilt rear-sway via state.revActive).
		if v > 0 then
			v = math.max(0, v - stats.BrakeAccel * surfFric * dt)
		elseif v < 0 then
			v = math.min(0, v + stats.BrakeAccel * surfFric * dt)
		end
	elseif input.throttle and not braking then
		if v < 1e-3 then
			state.velDirAngle = state.yaw
		end
		local fwdYaw = forwardFromYaw(state.yaw)
		local fwdMotion = forwardFromYaw(state.velDirAngle)
		local cosSlip = fwdYaw.X * fwdMotion.X + fwdYaw.Z * fwdMotion.Z
		if v > 1e-3 and cosSlip < 0 then
			-- Motion is backward of yaw (post-bounce). Throttle fights it: decelerate v toward 0 instead of adding speed in the bounce direction. Once v hits 0 the block above snaps velDirAngle to yaw so the next tick accelerates forward.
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
		-- Ramp rollback. Gravity along the slope (g*sin(theta)) projected onto velDirAngle, which is the 1D axis state.velocity lives on. Threshold gates the false-positive normals from micro-geometry so a stopped kart doesn't seismograph. Friction above bounds the climb-side terminal speed; on real downhill the kart accelerates without cap (no air resistance modeled), same as before.
		local gn = surface.groundNormal
		if gn then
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
	-- Sweep cframe orientation stays at yaw because the kart's BODY box is yaw-
	-- aligned regardless of slip; only the sweep direction shifts.
	local forwardPre = forwardFromYaw(state.velDirAngle)
	local motionVec = forwardPre * v * dt
	local sweep = Wallcast.sweep(state.position, state.yaw, motionVec, stats, rcParams)
	if sweep.hit and shouldDropSweepHit(sweep.instance, sweep.planeNormal, motionVec, state.position.Y) then
		sweep = { hit = false, distance = 0, planeNormal = Vector3.zero, instance = nil }
	end
	if sweep.hit and sweep.instance and CollectionService:HasTag(sweep.instance, KART_PROBE_TAG) then
		sweep = { hit = false, distance = 0, planeNormal = Vector3.zero, instance = nil }
	end
	-- Step-over: if the obstacle is short enough that a ray cast at kart-
	-- center height + STEP_OVER_HEIGHT clears it, the kart can drive on top
	-- (small curbs, road seams, slightly uneven surfaces). Without this, the
	-- sweep hard-stops the kart on every minor bump. The surface query at the
	-- next position will snap groundY up onto the step.
	if sweep.hit then
		local stepRayOrigin = state.position + Vector3.new(0, stats.StepOverHeight or 2.0, 0)
		local stepRayDir = motionVec.Unit * (sweep.distance + 1.0)
		local stepRay = workspace:Raycast(stepRayOrigin, stepRayDir, rcParams)
		if not stepRay then
			sweep = { hit = false, distance = 0, planeNormal = Vector3.zero, instance = nil }
		end
	end

	-- Pre-motion wall probe. 8 horizontal rays from kart center; each
	-- one that hits a wall-tilted surface within touching range becomes
	-- a Contact. Replaces the old GetPartsInPart -> isWallPart ->
	-- wallNormalForPart chain that was fooled by MeshPart AABBs.
	-- Runs EVERY tick: it's the primary detector for walls beside / behind
	-- the kart (hugging a corner, scraping a side wall) that the forward
	-- sweep -- which only looks along the motion direction -- never sees.
	local preContacts = WallProbe.probe(state.position, state.yaw, stats, rcParams)
	local preWallNormal, preWallCount = WallProbe.aggregateNormal(preContacts)
	local inWallContact = preWallCount > 0

	-- Wall normal: sweep.planeNormal is exact, prefer it. Otherwise
	-- pre-overlap geometry. Post-overlap fills in below as fallback.
	local wallNormal: Vector3? = nil
	if sweep.hit then
		wallNormal = sweep.planeNormal
	elseif preWallNormal then
		wallNormal = preWallNormal
	end

	-- Project motion onto the wall plane: drop the into-wall component,
	-- keep the tangent. Returns mv unchanged when motion is already
	-- along or away from the wall (nDot >= 0). WallSlideFriction is an
	-- optional per-tick multiplier on the tangent (default 1.0).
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
	-- Diagnostic: which wall response branch fired this tick. Only written
	-- when DEBUG_WALL_LOG is on; safe default lets the log line render if
	-- the flag is ever flipped mid-run.
	local wallBranch = ""
	local wallRedirectedMotion = false  -- true when slide produced a motion direction different from motionVec
	if wallNormal then
		totalMove = slideAlongWall(motionVec, wallNormal)
		-- Head-on collapse. When the slide retained less than
		-- WallSlideCollapseFraction of the original magnitude, the kart
		-- is hitting nearly head-on; drop motion to zero so the kart
		-- stops dead instead of vibrating perpendicular to the wall by
		-- tiny crumbs. Wall-steer rotates yaw until the angle is
		-- shallow enough for motion to flow again.
		local collapseFrac = stats.WallSlideCollapseFraction or 0.4
		if totalMove.Magnitude < motionVec.Magnitude * collapseFrac then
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

	-- Post-motion wall probe. Re-project totalMove against any wall that
	-- the kart would now be touching at the post-move position. Skipped when
	-- no wall was found this tick (wallNormal == nil): the forward sweep
	-- already swept the kart's full footprint through the destination volume
	-- and found it clear, so a probe there is provably empty. Only runs to
	-- catch a SECOND wall (corner) once a first wall has redirected motion.
	local postContacts: { WallProbe.Contact } = {}
	local postOverlapWalls = 0
	if wallNormal ~= nil and totalMove.Magnitude > 1e-4 then
		local hypoPos = Vector3.new(
			state.position.X + totalMove.X,
			state.position.Y,
			state.position.Z + totalMove.Z
		)
		postContacts = WallProbe.probe(hypoPos, state.yaw, stats, rcParams)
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
				-- Guard against identity slides (motion already tangent).
				-- Marking those as redirected would feed atan2(motion)
				-- into the snap below; for v<0 that yields velDir+180,
				-- which sign-flips the (velDir, v) encoding without
				-- changing world-space motion and wedges the kart.
				if (totalMove - prevTotal).Magnitude > 1e-3 then
					wallRedirectedMotion = true
				end
			end
			-- Combine pre/sweep and post wall normals for wall-steer below.
			-- When both contact sources have a wall, averaging the normals
			-- gives the corner bisector; wall-steer then rotates the kart
			-- toward the bisector tangent (= out of the corner) instead of
			-- toward one wall's tangent (which may point into the other).
			if wallNormal then
				local cx = wallNormal.X + postWallNormal.X
				local cz = wallNormal.Z + postWallNormal.Z
				local cmag = math.sqrt(cx * cx + cz * cz)
				if cmag > 1e-3 then
					wallNormal = Vector3.new(cx / cmag, 0, cz / cmag)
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

	-- velDirAngle snap. Preserves slide magnitude through the
	-- end-of-tick velocity projection (without this, velocity drops to
	-- v * sin^2(angle) even on glancing hits). Gated on:
	--   - wallRedirectedMotion: avoid 180-flip when slide was identity.
	--   - totalMove > 1e-3: atan2 needs a non-degenerate direction.
	--   - Single wall: at corners (2+ walls) the slide direction varies
	--     between ticks based on which wall the overlap picked; keep
	--     velDirAngle on the player's intent so they can drive out.
	-- Head-on collapses never reach here (totalMove.Magnitude < 1e-3).
	local totalWallCount = preWallCount + postOverlapWalls
	local singleWallContact = (sweep.hit and totalWallCount == 0) or (totalWallCount == 1)
	if wallRedirectedMotion and totalMove.Magnitude > 1e-3 and singleWallContact then
		state.velDirAngle = math.atan2(totalMove.Z, -totalMove.X)
	end

	-- Wall-steer. Exponential ease of yaw toward wall-parallel with
	-- WallSteerTau (frame-rate-independent via dt). Always fires
	-- while in wall contact and moving — even when the player is
	-- actively steering — so that on a curved wall the kart rotates
	-- to follow the wall's tangent as the contact point sweeps
	-- around the curve (instead of staying nose-into-it).
	--
	-- The steer/wall conflict that motivated the old gate (player
	-- steers away from wall, wall-steer pulls them back) is handled
	-- by SCALING down the effect when player input opposes the
	-- wall-steer direction, and SCALING up when it aligns (curve
	-- case). Net effect:
	--   * no input              → full wall lock (eases to parallel)
	--   * input matches wall    → strong, snappy follow through curves
	--   * input fights wall     → very weak so the player can leave
	if wallNormal and motionVec.Magnitude > 1e-3 then
		local fwdYaw = forwardFromYaw(state.yaw)
		local nDotFwd = fwdYaw.X * wallNormal.X + fwdYaw.Z * wallNormal.Z
		local tangentX = fwdYaw.X - wallNormal.X * nDotFwd
		local tangentZ = fwdYaw.Z - wallNormal.Z * nDotFwd
		local tMag = math.sqrt(tangentX * tangentX + tangentZ * tangentZ)
		-- Exact head-on: forward is anti-parallel to wallNormal and the
		-- tangent projection collapses to zero. The wall has two valid
		-- tangent directions; pick one (the left-hand perpendicular
		-- (n.Z, -n.X)) so the kart still rotates out instead of sitting
		-- head-on indefinitely.
		if tMag < 1e-3 then
			tangentX = wallNormal.Z
			tangentZ = -wallNormal.X
			tMag = math.sqrt(tangentX * tangentX + tangentZ * tangentZ)
		end
		if tMag > 1e-3 then
			local wallSteerAngle = math.atan2(tangentZ / tMag, -(tangentX / tMag))
			local wallSteerDelta = MathUtil.shortestArcDelta(wallSteerAngle, state.yaw)
			local wallSteerTau = stats.WallSteerTau or 0.35

			-- Scale wall-steer by input alignment. wallSteerDelta is
			-- the yaw rotation wall-steer wants to apply (signed).
			-- The player's steer input maps to a yaw rate via
			-- Steering.computeYawRate, where input.steer > 0 is one
			-- direction. Convention check: state.yaw -= yawRate*dt
			-- with yawRate from steer, so positive steer DECREASES
			-- yaw — so a wallSteerDelta with sign opposite to
			-- input.steer means the two AGREE in world direction.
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
			local transContacts = WallProbe.probe(probePos, state.yaw, stats, rcParams)
			if #transContacts == 0 then
				stuck = false
				break
			end
			local pushDir: Vector3
			if sweep.hit then
				pushDir = sweep.planeNormal
			elseif motionVec.Magnitude > MOTION_FALLBACK_MIN_MAG then
				pushDir = -motionVec.Unit
			else
				break
			end
			newX = newX + pushDir.X * stats.WallOverlapPushDistance
			newZ = newZ + pushDir.Z * stats.WallOverlapPushDistance
			-- wallHitFlag intentionally NOT set here. Push loops nudge
			-- by sub-stud increments but don't change velocity.
			state.wallPushSource = "trans-overlap"
			state.wallResponseAmount = (state.wallResponseAmount or 0) + stats.WallOverlapPushDistance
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
	-- Drift+Nitro spinning boost is CONTROLLABLE: during its window the kart
	-- steers FREELY (not drift-locked) with extra authority. velDirAngle is NOT
	-- snapped to yaw -- the drift slip-cap drags your momentum along as you steer,
	-- so the surge keeps going where you were MOVING and just curves toward where
	-- you point, instead of teleporting to face-forward.
	local spinControl = state.driftSpinUntil ~= nil
		and os.clock() < (state.driftSpinUntil :: number)
	if spinControl then
		yawRate = yawRateBase * SPIN_STEER_MULT
	elseif state.drift then
		-- Mario-Kart drift yaw: rate sign is driftDir (locked at hop),
		-- not input.steer. Live steer modulates magnitude via
		-- DriftSteer{Inward,Neutral,Outward}Mul so the player can
		-- tighten / widen / straighten the arc without flipping the
		-- drift direction. Sign convention matches Steering: positive
		-- steer (and positive driftDir) produces positive yawRate,
		-- which decreases yaw -> turns kart right (clockwise from above).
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
	-- Wall-pinned steer override. The wall response collapses velocity to
	-- ~0 on head-on contact, which would zero out Steering.yawRateMagAt's
	-- speed-gated rampGate and leave the player no yaw authority. Force
	-- LowSpeedYawRate when the kart is in wall contact and the player is
	-- actively steering. Skipped during drift so DriftYawMultiplier stays
	-- the source of truth.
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

	-- Drift slip cap: if yaw amplification has pushed slip past the cap,
	-- drag velDirAngle forward just enough to maintain the cap. When the
	-- kart isn't drifting, Tick.run keeps velDirAngle locked to yaw.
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
		local rotContacts = WallProbe.probe(probePos, state.yaw, stats, rcParams)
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
		newX = newX + pushDir.X * stats.WallOverlapPushDistance
		newZ = newZ + pushDir.Z * stats.WallOverlapPushDistance
		state.wallPushSource = "rot-overlap"
		state.wallResponseAmount = (state.wallResponseAmount or 0) + stats.WallOverlapPushDistance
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

	-- Velocity = horizontal motion projected onto the live velDirAngle.
	-- On a single-wall slide the snap above redirected velDirAngle to the
	-- slide direction, so this preserves the slide magnitude. On head-on
	-- collapse (totalMove := 0), velocity drops to 0 naturally. On a
	-- clean tick velDirAngle == forwardPre and this is identity.
	local horizMove = Vector3.new(totalMove.X, 0, totalMove.Z)
	local forwardForVelocity = forwardFromYaw(state.velDirAngle)
	state.velocity = horizMove:Dot(forwardForVelocity) / dt
	state.verticalVel = 0
	state.airHorizontalVel = nil

	-- ===== Wall bounce =====
	-- Without this, walls just *slide* motion parallel and a head-on
	-- impact collapses velocity to 0 — no rebound. Add a proper
	-- reflective kick whenever the pre-tick velocity had a real
	-- approach component into the wall.
	--
	-- Reflection: v' = v - (1 + R) * boost * (v · n) * n
	-- where (v · n) is the approach (negative when moving into n).
	-- Wall is treated as infinite mass (kart bounces, wall doesn't),
	-- matching standard textbook elastic-wall reflection.
	WallBounce.apply(state, wallNormal, prevVelDirAngle, preTickVel, prevYaw, stats)

	-- Two-pass: pass 1 accumulates per-contact impulse and separation against pre-tick velocity for order independence, pass 2 applies.
	newX, newZ = KartContact.resolve(state, newX, newZ, prevVelDirAngle, preTickVel, prevYaw, halfL, halfW, stats, world, surface, overlapParams)

	-- Sit on the surface: kart center Y = sampled ground Y + offset,
	-- orientation taken from the plane normal SurfaceFollow returned.
	-- Time-domain smoothing is the render layer's job (OwnKartView).
	local groundY = surface.groundY :: number
	state.position = Vector3.new(newX, groundY + restingYOffset, newZ)
	state.lastGroundNormal = surface.groundNormal or Vector3.yAxis
	state.lastGroundInstance = surface.instance
	-- Tick-count how long the kart has been on a Ramp-tagged surface.
	-- Used by the air-branch ramp-launch to refuse single-tick blips
	-- and to fire only on intentional ramps.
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
