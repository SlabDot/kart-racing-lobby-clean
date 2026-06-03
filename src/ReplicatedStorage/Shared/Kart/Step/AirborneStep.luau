--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: AirborneStep
--[[@description:
	The integrator's AIRBORNE per-tick branch, extracted verbatim from
	Integrator.step: air yaw + air-control, gravity, ramp launch, the airborne
	wall sweep/slide and the wall-ride controller (entry hug + detach).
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

local AirborneStep = {}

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
	if state.justLeftGround then
		local lastNormal = state.lastGroundNormal
		local slopeAngle = math.acos(math.clamp(lastNormal.Y, -1, 1))
		-- Gates for ramp launch (all must hold; otherwise the kart
		-- just leaves the ground horizontally):
		--   (1) Last ground surface was tagged "Ramp".
		--   (2) Slope angle >= MinRampAngle.
		--   (3) Kart was on this ramp for >= RAMP_LAUNCH_MIN_TICKS
		--       consecutive ticks.
		--   (4) Kart was moving forward (verticalVel wasn't negative;
		--       motion uphill).
		local RAMP_LAUNCH_MIN_TICKS = 3
		local lastInst = state.lastGroundInstance
		local wasOnRamp = lastInst ~= nil and CollectionService:HasTag(lastInst, RAMP_TAG)
		if wasOnRamp
			and slopeAngle >= stats.MinRampAngle
			and state.rampTickCount >= RAMP_LAUNCH_MIN_TICKS
			and state.verticalVel >= 0
		then
			local horizNormal = Vector3.new(lastNormal.X, 0, lastNormal.Z)
			if horizNormal.Magnitude > 1e-3 then
				local uphillDir = -horizNormal.Unit
				local fwd = forwardFromYaw(state.yaw)
				local uphillSpeed = state.velocity * fwd:Dot(uphillDir)
				if uphillSpeed > 0 then
					state.verticalVel = uphillSpeed * math.tan(slopeAngle) * stats.RampLaunchVelocityScale
				end
			end
		end
		local fwd = forwardFromYaw(state.yaw)
		state.airHorizontalVel = Vector3.new(fwd.X * state.velocity, 0, fwd.Z * state.velocity)
		state.lastGroundNormal = Vector3.yAxis
		state.rampTickCount = 0
		state.lastGroundInstance = nil
	end

	-- airControl raises the yaw multiplier toward 1.0 (ground feel)
	-- so steering doesn't feel mushy mid-air. Without this, even with
	-- thrust + bend the kart turns at AirYawRateMultiplier (~0.4),
	-- which reads as "unresponsive" to the player.
	local airCtrlForYaw = state.airControl or 0
	local yawMul = stats.AirYawRateMultiplier + (1 - stats.AirYawRateMultiplier) * airCtrlForYaw
	local yawRate = Steering.computeYawRate(state, input, stats) * yawMul
	state.yaw = state.yaw - yawRate * dt

	local gravMul = state.gravityScale or 1
	-- Wall-ride cuts gravity so a cling becomes a glide, not a plummet.
	-- Sticky: wallRideActive is set on entry / by last tick's slide block
	-- and applies BEFORE this tick's sweep re-confirms the wall, so the
	-- glide is already in effect on the tick we re-touch the wall.
	if state.wallRideActive then
		gravMul = gravMul * stats.WallRideGravityScale
	end
	state.verticalVel = state.verticalVel - stats.Gravity * gravMul * dt

	-- Ability-driven air control. When set, throttle thrusts the kart
	-- forward along yaw and the existing horizontal velocity bends
	-- toward yaw so steering re-aims the flight path instead of just
	-- yawing the visual. Capped at the current top-speed envelope so
	-- you can't accelerate forever mid-air.
	local airCtrl = state.airControl
	if airCtrl and airCtrl > 0 then
		local airV0 = state.airHorizontalVel or Vector3.zero
		local fwd = forwardFromYaw(state.yaw)
		if input.throttle and not input.brake then
			local thrustAccel = stats.BaseAccel * 1.4 * airCtrl
			airV0 = airV0 + Vector3.new(fwd.X * thrustAccel * dt, 0, fwd.Z * thrustAccel * dt)
		elseif input.brake and not input.throttle then
			local decay = math.clamp(1 - 2.0 * airCtrl * dt, 0, 1)
			airV0 = airV0 * decay
		end
		-- Bend horizontal velocity toward yaw direction. Higher rate
		-- = snappier — steering re-aims the flight path almost
		-- immediately at airCtrl=1.
		local horzSpeed = math.sqrt(airV0.X * airV0.X + airV0.Z * airV0.Z)
		if horzSpeed > 0.1 then
			local bendRate = 7.0 * airCtrl
			local lerpT = math.clamp(bendRate * dt, 0, 1)
			local desired = Vector3.new(fwd.X * horzSpeed, 0, fwd.Z * horzSpeed)
			airV0 = airV0:Lerp(desired, lerpT)
		end
		-- Idle drift bleed: even with no input the kart shouldn't
		-- coast forever at peak air speed. Light decay so floating
		-- feels like you can stop by releasing throttle.
		if not input.throttle and not input.brake then
			local idleDecay = math.clamp(1 - 0.4 * airCtrl * dt, 0, 1)
			airV0 = airV0 * idleDecay
		end
		-- Cap to current top speed so thrust doesn't run away.
		local cap = (stats.BaseTopSpeed or 0) * 1.05
		local newSpeed = math.sqrt(airV0.X * airV0.X + airV0.Z * airV0.Z)
		if cap > 0 and newSpeed > cap then
			airV0 = airV0 * (cap / newSpeed)
		end
		state.airHorizontalVel = airV0
	end

	local airV = state.airHorizontalVel or Vector3.zero
	-- Along-wall "ride speed": used to re-aim momentum after the slide and to
	-- gate detach. The hug is now a positional wall-follow snap below (the old
	-- velocity stick let the kart drift through the face), so airV is the kart's
	-- true horizontal velocity with nothing injected into it.
	local rideSpeed = math.sqrt(airV.X * airV.X + airV.Z * airV.Z)
	local motionVec = Vector3.new(airV.X * dt, state.verticalVel * dt, airV.Z * dt)
	-- While ALREADY riding, the wall-follow snap below fully owns the kart's
	-- position against the ridden wall. Skip the normal sweep/slide/overlap-
	-- push entirely so they can't fight it: the integrator reasons about an
	-- UPRIGHT collision box (yaw-only), but the visual is rolled flat onto the
	-- wall, so that upright box overlaps the wall and the wall-response shoves
	-- the kart around every tick — the jitter that was boring it through the
	-- face. The sweep is still run when NOT yet riding so airborne contact can
	-- initiate a ride.
	local sweep
	if state.wallRideActive then
		sweep = { hit = false, distance = 0, planeNormal = Vector3.zero, instance = nil }
	else
		sweep = Wallcast.sweep(state.position, state.yaw, motionVec, stats, rcParams)
		if sweep.hit and sweep.instance and CollectionService:HasTag(sweep.instance, KART_PROBE_TAG) then
			sweep = { hit = false, distance = 0, planeNormal = Vector3.zero, instance = nil }
		end
	end

	local totalMove: Vector3
	-- Set true the moment we slide along a tagged ride wall this tick; used
	-- by the detach check just past this block.
	local ridingThisTick = false
	if sweep.hit then
		local moveDir = motionVec.Unit
		local actualMove = moveDir * sweep.distance
		local remainder = motionVec - actualMove
		local n = sweep.planeNormal
		local rideWall = stats.WallRideEnabled
			and sweep.instance ~= nil
			and CollectionService:HasTag(sweep.instance :: Instance, WALL_RIDE_TAG)
			and math.abs(n.Y) <= stats.WallRideMaxNormalY

		if math.abs(n.Y) > CEILING_FLOOR_NORMAL_Y then
			state.verticalVel = 0
			totalMove = actualMove + Vector3.new(remainder.X, 0, remainder.Z)
		else
			local slideMove = remainder - n * remainder:Dot(n)
			totalMove = actualMove + slideMove

			local horzSpeed = math.sqrt(airV.X * airV.X + airV.Z * airV.Z)
			local slideHorz = Vector3.new(slideMove.X, 0, slideMove.Z)
			if slideHorz.Magnitude > 1e-4 and horzSpeed > 1e-4 then
				-- Wall-ride: START or CONTINUE a ride along this tagged wall.
				-- A glancing airborne contact (jump/ramp into a tagged wall, or
				-- a grounded-entry launch) with enough along-wall speed grabs
				-- on; a dead head-on hit collapses slideHorz to ~0 and falls to
				-- the branches below, so it can't stick you facing the wall.
				-- While riding we re-aim at the preserved RIDE speed (not the
				-- stick-inflated horzSpeed) and refresh the normal so the cling
				-- tracks gentle bends.
				if rideWall and not state.wallRideActive and rideSpeed >= stats.WallRideMinEntrySpeed then
					state.wallRideActive = true
					-- Treat grabbing the wall like LANDING on it: kill any upward
					-- velocity so the kart doesn't coast its jump momentum 40 studs
					-- up the face and fly off the top (which read as "loses speed
					-- and reverts"). It keeps its full HORIZONTAL ride speed and
					-- then drifts down the wall under the cut gravity. Downward
					-- velocity is kept (falling into a wall still rides down).
					state.verticalVel = math.min(state.verticalVel, 0)
					if wallRideLogEnabled() then
						print(string.format("[WallRide] START (air) v=%.1f wall=%s", rideSpeed, (sweep.instance :: Instance).Name))
					end
				end
				if rideWall and state.wallRideActive then
					ridingThisTick = true
					state.wallRideNormal = n
					state.airHorizontalVel = slideHorz.Unit * rideSpeed
				else
					state.airHorizontalVel = slideHorz.Unit * horzSpeed
				end
			elseif state.airControl and state.airControl > 0 and horzSpeed > 1e-4 then
				-- Head-on hit under air control (BalloonBoost): the slide
				-- collapses to zero, but DON'T kill horizontal speed --
				-- keep the magnitude along the current direction so the
				-- air-control bend can rotate it toward yaw as the player
				-- steers away. Zeroing it here pinned the kart against the
				-- wall mid-float with nothing for the bend to redirect.
				state.airHorizontalVel = Vector3.new(airV.X, 0, airV.Z).Unit * horzSpeed
			else
				state.airHorizontalVel = Vector3.zero
			end
		end
		state.wallHitFlag = true
		state.wallSlideSource = "air-sweep"
	else
		totalMove = motionVec
	end

	local newX = state.position.X + totalMove.X
	local newY = state.position.Y + totalMove.Y
	local newZ = state.position.Z + totalMove.Z

	if sweep.hit then
		local stuck = true
		for _ = 1, stats.WallOverlapMaxIterations do
			local probePos = Vector3.new(newX, newY, newZ)
			local airContacts = WallProbe.probe(probePos, state.yaw, stats, rcParams)
			if #airContacts == 0 then
				stuck = false
				break
			end
			local pushDir = sweep.planeNormal
			newX = newX + pushDir.X * stats.WallOverlapPushDistance
			newY = newY + pushDir.Y * stats.WallOverlapPushDistance
			newZ = newZ + pushDir.Z * stats.WallOverlapPushDistance
			state.wallPushSource = "air-overlap"
			state.wallResponseAmount = (state.wallResponseAmount or 0) + stats.WallOverlapPushDistance
			state.wallContactPart = airContacts[1].instance.Name
			state.wallContactDist = airContacts[1].distance
		end
		if stuck then
			local probeOffset = MathUtil.yawRotate(stats.KartCenter, state.yaw)
			local probeCF = CFrame.new(newX + probeOffset.X, newY + probeOffset.Y, newZ + probeOffset.Z) * CFrame.fromOrientation(0, state.yaw, 0)
			local probeSz = Vector3.new(halfL * 2, halfH * 2, halfW * 2)
			local parts = workspace:GetPartBoundsInBox(probeCF, probeSz, overlapParams)
			logOverlapStuck("translation airborne", state, surface, parts)
			wallStuck = true
		end
	end

	if surface.groundY ~= nil and state.verticalVel <= 0 then
		local restingY = (surface.groundY :: number) + restingYOffset
		if newY <= restingY then
			local correctionY = restingY - newY
			if groundDebugEnabled() then
				print(string.format(
					"[LANDING] tick=%d correctionY=%.3f newY=%.3f restingY=%.3f vY=%.3f surface=%s",
					input.tick,
					correctionY,
					newY,
					restingY,
					state.verticalVel,
					surface.surfaceName or "nil"
				))
			end
			newY = restingY
			state.verticalVel = 0
			state.lastGroundNormal = surface.groundNormal or Vector3.yAxis
			grounded = true
			local landingForward = forwardFromYaw(state.yaw)
			local airVAfter = state.airHorizontalVel or Vector3.zero
			state.velocity = airVAfter.X * landingForward.X + airVAfter.Z * landingForward.Z
			state.airHorizontalVel = nil
		end
	end

	-- ── Wall-follow hug (lateral SurfaceFollow) ───────────────────────────
	-- The real fix for "kart sinks into the wall": instead of nudging the
	-- kart inward and hoping the sweep catches it (it grazes a near-parallel
	-- wall and misses, so the kart drifts through), we cast TOWARD the wall
	-- from just outside it and ease the kart to a fixed standoff — the lateral
	-- twin of how SurfaceFollow pins the kart above the ground. Casting from a
	-- point pushed OUT along the normal first means we recover even if the
	-- center already slipped inside the face. We also project velocity onto
	-- the wall plane so the kart can't keep accelerating into it. Skipped once
	-- we've landed (grounded) — then it's a ground kart again.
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
			-- Current center distance from the wall face along its normal, then
			-- ease toward the standoff (no overshoot → never punches through).
			local curDist = (centerNow - whit.Position):Dot(N2)
			local newDist = curDist + (standoff - curDist) * WALL_FOLLOW_ALPHA
			local snapped = whit.Position + N2 * newDist
			newX, newY, newZ = snapped.X, snapped.Y, snapped.Z
			-- Strip any into/out-of-wall velocity so it stays glued + tangent.
			-- Keep it purely horizontal (Y is carried by verticalVel, and the
			-- downstream motion only reads X/Z).
			local v = state.airHorizontalVel or Vector3.zero
			local proj = v - N2 * v:Dot(N2)
			state.airHorizontalVel = Vector3.new(proj.X, 0, proj.Z)
			state.wallRideNormal = N2
			ridingThisTick = true
		end
	end

	-- Wall-ride detach (after the wall-follow so ridingThisTick is current).
	-- Refresh the grace while we keep contact; burn it down when we don't.
	-- Peel off (full gravity returns → the kart drops away) once the grace
	-- runs out (wall ended / we left it) or the ride speed bleeds too low.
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
				print(string.format("[WallRide] DETACH (%s) v=%.1f", why, rideSpeed))
			end
			state.wallRideActive = false
			state.wallRideNormal = nil
			state.wallRideGrace = 0
		end
	end

	state.position = Vector3.new(newX, newY, newZ)
	return wallStuck
end

return AirborneStep
