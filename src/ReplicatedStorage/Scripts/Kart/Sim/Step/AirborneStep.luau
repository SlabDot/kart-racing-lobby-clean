--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AirborneStep
--[[@description: Integrator's airborne per-tick branch: air yaw + air-control, gravity, ramp launch, wall sweep/slide, wall-ride. ]]

local S = require(script.Parent.KartStepShared)
local forwardFromYaw = S.forwardFromYaw
local Wallcast = S.Wallcast
local Steering = S.Steering
local CollectionService = S.CollectionService
local DebugFlags = S.DebugFlags
local RAMP_TAG = S.RAMP_TAG
local WALL_RIDE_TAG = S.WALL_RIDE_TAG
local WALL_RIDE_GRACE_TICKS = S.WALL_RIDE_GRACE_TICKS
local WALL_FOLLOW_ALPHA = S.WALL_FOLLOW_ALPHA
local groundDebugEnabled = S.groundDebugEnabled
local wallRideLogEnabled = S.wallRideLogEnabled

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
	local airLog = DebugFlags.read("AIR_LOG")
	if state.justLeftGround then
		local lastNormal = state.lastGroundNormal
		local slopeAngle = math.acos(math.clamp(lastNormal.Y, -1, 1))
		-- Ramp launch gates (all must hold, else kart leaves ground horizontally):
		-- Ramp-tagged surface, slope >= MinRampAngle, >= RAMP_LAUNCH_MIN_TICKS on it, moving uphill.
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
		-- Seed air momentum along the MOTION direction (velDirAngle), not the
		-- nose (yaw) — they differ while drifting/sliding off an edge, and
		-- seeding from yaw snapped the flight path to wherever the nose pointed
		-- (felt like the kart switching direction the moment it left the ground).
		local fwd = forwardFromYaw(state.velDirAngle)
		state.airHorizontalVel = Vector3.new(fwd.X * state.velocity, 0, fwd.Z * state.velocity)
		if airLog then
			local slip = angleDeltaDeg(math.deg(state.yaw), math.deg(state.velDirAngle))
			print(string.format(
				"[AIR] TAKEOFF tick=%d v=%.1f vY=%.1f yaw=%.0f velDir=%.0f slip=%.0f%s",
				input.tick, state.velocity, state.verticalVel,
				math.deg(state.yaw), math.deg(state.velDirAngle), slip,
				if math.abs(slip) > 20 then "  <-- big slip at takeoff" else ""))
		end
		state.lastGroundNormal = Vector3.yAxis
		state.rampTickCount = 0
		-- Reset ramp-rollback persistence on takeoff so a stale high count can't
		-- fire rollback on the first grounded tick after landing elsewhere.
		state.rampSlopeTicks = 0
		state.lastGroundInstance = nil
	end

	-- airControl raises the yaw multiplier toward 1.0 (ground feel) so steering
	-- isn't mushy mid-air (without it the kart turns at AirYawRateMultiplier ~0.4).
	local airCtrlForYaw = state.airControl or 0
	local yawMul = stats.AirYawRateMultiplier + (1 - stats.AirYawRateMultiplier) * airCtrlForYaw
	-- ignoreReverse: no reverse-steer inversion in the air, so steering stays intuitive
	-- even if this air launch (balloon/jump) was taken while reversing (velocity < 0).
	local yawRate = Steering.computeYawRate(state, input, stats, true) * yawMul
	state.yaw = state.yaw - yawRate * dt

	local gravMul = state.gravityScale or 1
	-- Wall-ride cuts gravity so a cling glides instead of plummeting. Sticky:
	-- applied BEFORE this tick's sweep re-confirms the wall, so the glide is
	-- already in effect on the tick we re-touch.
	if state.wallRideActive then
		gravMul = gravMul * stats.WallRideGravityScale
	end
	state.verticalVel = state.verticalVel - stats.Gravity * gravMul * dt

	-- Ability-driven air control: throttle thrusts forward along yaw and bends
	-- horizontal velocity toward yaw so steering re-aims the flight path. Capped
	-- at the top-speed envelope so you can't accelerate forever mid-air.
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
		-- Bend horizontal velocity toward yaw. Higher rate = snappier.
		local horzSpeed = math.sqrt(airV0.X * airV0.X + airV0.Z * airV0.Z)
		if horzSpeed > 0.1 then
			local bendRate = 7.0 * airCtrl
			local lerpT = math.clamp(bendRate * dt, 0, 1)
			local desired = Vector3.new(fwd.X * horzSpeed, 0, fwd.Z * horzSpeed)
			airV0 = airV0:Lerp(desired, lerpT)
		end
		-- Idle bleed so floating stops when you release throttle.
		if not input.throttle and not input.brake then
			local idleDecay = math.clamp(1 - 0.4 * airCtrl * dt, 0, 1)
			airV0 = airV0 * idleDecay
		end
		local cap = (stats.BaseTopSpeed or 0) * 1.05
		local newSpeed = math.sqrt(airV0.X * airV0.X + airV0.Z * airV0.Z)
		if cap > 0 and newSpeed > cap then
			airV0 = airV0 * (cap / newSpeed)
		end
		state.airHorizontalVel = airV0
	end

	local airV = state.airHorizontalVel or Vector3.zero
	-- Along-wall ride speed: re-aims momentum after the slide and gates detach.
	local rideSpeed = math.sqrt(airV.X * airV.X + airV.Z * airV.Z)

	local motionVec = Vector3.new(airV.X * dt, state.verticalVel * dt, airV.Z * dt)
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
		local solvedPos, res = Wallcast.moveAndSlide(state.position, state.yaw, motionVec, stats, rcParams)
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
					print(string.format("[WallRide] START (air) v=%.1f wall=%s", rideSpeed, (moveRes.wallInstance :: Instance).Name))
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
				print(string.format(
					"[AIR] WALL-REAIM tick=%d %s heading %.0f -> %.0f (d=%.0f) nY=%.2f wall=%s",
					input.tick, if rideWall then "ride" else "slide",
					oldH, newH, angleDeltaDeg(newH, oldH), n.Y,
					if moveRes.wallInstance then (moveRes.wallInstance :: BasePart).Name else "?"))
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
				print(string.format("[AIR] WALL-STOP tick=%d head-on, momentum zeroed (wall=%s)",
					input.tick,
					if moveRes.wallInstance then (moveRes.wallInstance :: BasePart).Name else "?"))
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
			-- Seed the chassis spring at the touchdown height carrying descent velocity
			-- so the first grounded tick eases up from where the wheels hit instead of
			-- lurching off a stale chassisY. Unconditional: harmless when simSusp is off
			-- (hard-snap resyncs anyway), keeps it correct if toggled on mid-air.
			state.chassisY = newY
			state.chassisYVel = state.verticalVel -- negative = downward impact
			newY = restingY
			state.verticalVel = 0
			state.lastGroundNormal = surface.groundNormal or Vector3.yAxis
			grounded = true
			local landingForward = forwardFromYaw(state.yaw)
			local airVAfter = state.airHorizontalVel or Vector3.zero
			state.velocity = airVAfter.X * landingForward.X + airVAfter.Z * landingForward.Z
			if airLog then
				local horz = math.sqrt(airVAfter.X * airVAfter.X + airVAfter.Z * airVAfter.Z)
				local airH = if horz > 1e-3 then headingDeg(airVAfter.X, airVAfter.Z) else math.deg(state.yaw)
				local misalign = angleDeltaDeg(airH, math.deg(state.yaw))
				local lost = horz - math.abs(state.velocity)
				local tag = if state.velocity < -0.5 then "  <-- LANDED IN REVERSE (airV opposes yaw)"
					elseif lost > horz * 0.4 and horz > 5 then "  <-- landing ate most momentum (yaw projection)"
					else ""
				print(string.format(
					"[AIR] LAND tick=%d airV=%.1f@%.0f yaw=%.0f misalign=%.0f -> v=%.1f%s",
					input.tick, horz, airH, math.deg(state.yaw), misalign, state.velocity, tag))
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
				print(string.format("[WallRide] DETACH (%s) v=%.1f", why, rideSpeed))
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
			print(string.format(
				"[AIR] tick=%d airV=%.1f@%s vY=%.1f yaw=%.0f steer=%.2f wall=%s ceil=%s ride=%s airCtrl=%.2f",
				input.tick, mag, if h then string.format("%.0f", h :: number) else "-",
				state.verticalVel, math.deg(state.yaw), input.steer,
				tostring(moveRes ~= nil and moveRes.wallHit),
				tostring(moveRes ~= nil and moveRes.ceilingHit),
				tostring(state.wallRideActive),
				state.airControl or 0))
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
