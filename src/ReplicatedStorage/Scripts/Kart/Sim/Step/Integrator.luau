--!strict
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
local KartStepShared = require(script.Parent.KartStepShared)
local GroundedStep = require(script.Parent.GroundedStep)
local AirborneStep = require(script.Parent.AirborneStep)

local Integrator = {}

-- Aliases the remaining top/post-step code references (branches live in
-- GroundedStep / AirborneStep, sharing constants via KartStepShared).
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
	if state.cameraFollowAirUntil and os.clock() > state.cameraFollowAirUntil then
		state.cameraFollowAirUntil = nil
	end
	local sizeScale = state.hitboxScale or 1
	local halfL = stats.KartHalfLength * sizeScale
	local halfW = stats.KartHalfWidth * sizeScale
	local halfH = stats.KartHalfHeight * sizeScale
	-- Slope-compensated so the tilted chassis (ChassisTilt) rides on the surface
	-- instead of sinking its wheels into an up-ramp. Same normal the surface query
	-- used for its contact test, so placement and onGround agree.
	local rideNormalY = if surface.groundNormal then surface.groundNormal.Y else state.lastGroundNormal.Y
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
	if state.bounceStunTicksRemaining > 0 then
		state.bounceStunTicksRemaining -= 1
	end
	if state.wallBounceCooldown and state.wallBounceCooldown > 0 then
		state.wallBounceCooldown -= 1
	end

	-- Snapshot pre-step pose for the air branch's wallStuck rollback.
	local prevPosition = state.position
	local prevYaw = state.yaw
	local prevVelDirAngle = state.velDirAngle
	local preTickVel = state.velocity
	local wallStuck = false
	local prevGrounded = state.onGround
	local grounded = surface.onGround
	-- Ground-sticking: if grounded last tick and the surface query still finds
	-- ground close enough, force grounded this tick too. Prevents micro-airborne
	-- transitions over road bumps that would fire the air-branch ramp launch on
	-- landing (= hop). Real jumps (positive verticalVel) bypass this.
	if state.simSusp then
		-- Spring-band stick: stay grounded while the chassis sits within
		-- GroundStickBand above the wheel rest height, unless a real launch
		-- (verticalVel > 0) is underway. footprintGroundY is count-stable so this
		-- can't false-trip on a crest.
		local footY = surface.footprintGroundY or surface.groundY
		if not grounded and prevGrounded and footY ~= nil then
			local delta = state.chassisY - (footY + restingYOffset)
			local notLaunched = (state.verticalVel or 0) < 5.0
			if delta <= stats.GroundStickBand and notLaunched then
				grounded = true
			end
		end
	else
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

	-- Direct, auto-centering steer: steerSmoothed eases toward the raw key and back
	-- to 0 on release (press A/D to turn, let go to straighten — no held angle to
	-- counter-steer out of), rate-limited so the onset isn't an instant snap. Raw
	-- input.steer stays as-is for drift-lock, side-FX, and the camera peek.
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
					print(string.format("[WallRide] START (ground) v=%.1f along=%.1f wall=%s", state.velocity, alongSpeed, hit.Instance.Name))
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
	-- Landing ends any active air-float modifiers (BalloonBoost / Jump) immediately
	-- instead of lingering to their timers: balloon tilt, cut gravity, air-control
	-- and air-camera all stop on touchdown. Those fields are only set while airborne,
	-- so clearing on the airborne->grounded edge is safe.
	if grounded and not prevGrounded then
		-- Jump trick is cosmetic, no landing boost: just end the flip window so
		-- ChassisTilt settles upright on touchdown.
		state.jumpTrickUntil = nil
		state.gravityScale = nil
		state.gravityScaleUntil = nil
		state.airControl = nil
		state.airControlUntil = nil
		state.balloonTiltUntil = nil
		state.cameraFollowAirUntil = nil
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
