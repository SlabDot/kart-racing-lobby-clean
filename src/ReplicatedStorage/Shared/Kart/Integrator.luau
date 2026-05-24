--!strict
--@title: Integrator
--@author: wharkk
--@date: 04/30/26
--[[@description:
	Pure kinematic integrator. Two branches per tick: GROUNDED and AIRBORNE.

	GROUNDED
	========
	Longitudinal velocity from throttle/brake/coast updates a scalar v.
	Motion direction is state.velDirAngle (= state.yaw outside drift and
	outside the wall snap). motionVec = forwardFromYaw(velDirAngle) * v * dt.

	Wall response (driven by three contact sources):
	  - sweep:       forward Blockcast against motionVec. Detects walls
	                 the kart is moving into. Yields an exact surface
	                 normal in sweep.planeNormal.
	  - preOverlap:  GetPartsInPart at the current pose. Detects walls
	                 the kart is already touching. Blockcast misses
	                 these (initial-overlap is ignored).
	  - postOverlap: same overlap at the position-after-totalMove.
	                 Catches second walls the slide would still
	                 penetrate (e.g. corners).
	Each overlap part's outward normal is recovered by wallNormalForPart
	(closest-AABB-point raycast, with cardinal-direction fallback). The
	wall response then runs:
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

	Debug flags: DEBUG_PHASE_LOG, DEBUG_SLOPE_LOG, DEBUG_STATE_LOG,
	DEBUG_OVERLAP_LOG, DEBUG_SLOPE_ENTRY, DEBUG_WALL_LOG. All default off.
	DEBUG_PHASE_LOG and ground/landing prints also fire when
	workspace.KartGroundDebug attribute is true.
]]

local CollectionService = game:GetService("CollectionService")
local Types = require(script.Parent.Types)
local KartConfigs = require(script.Parent.KartConfigs)
local Steering = require(script.Parent.Steering)
local Wallcast = require(script.Parent.Wallcast)
local MathUtil = require(script.Parent.MathUtil)

local Integrator = {}

local ROTATION_CLIP_SLOPE_COS = 0.999
local TRANSLATION_OVERLAP_SLOPE_COS = 0.999
local CEILING_FLOOR_NORMAL_Y = 0.7
local SEAM_NORMAL_Y_DELTA = 0.01
local SEAM_SMOOTHING_TAU = 100
local MOTION_FALLBACK_MIN_MAG = 1e-3
local KART_PROBE_TAG = "KartProbe"
-- Parts tagged "Ramp" are rideable slope surfaces. The welded probe and
-- params-driven overlap checks still see them (they live in the same
-- collision group as everything else), but the Integrator filters them
-- out of the wall set so rotation-clip and translation-overlap loops
-- never treat them as walls -- regardless of approach angle. Sweep
-- already drops slope hits via the n.Y > 0.5 gate, so head-on entry
-- still works.
local RAMP_TAG = "Ramp"

local DEBUG_OVERLAP_LOG = false
local DEBUG_SLOPE_LOG = false
local DEBUG_STATE_LOG = false
local DEBUG_SLOPE_ENTRY = false
local DEBUG_PHASE_LOG = false
-- Per-tick wall-contact diagnostics. Set to true to emit one [WALL] line
-- whenever the kart is in contact with a wall this tick or last tick.
-- Fields cover branch, sweep state, overlap counts, wall normal, input,
-- velocity, motion magnitudes, yaw rate, override status, and slip.
local DEBUG_WALL_LOG = false
local DEBUG_ATTRIBUTE = "KartGroundDebug"

local function groundDebugEnabled(): boolean
	return DEBUG_PHASE_LOG or workspace:GetAttribute(DEBUG_ATTRIBUTE) == true
end

local function logOverlapStuck(
	context: string,
	state: Types.KartState,
	surface: Types.SurfaceInfo,
	parts: { BasePart }
)
	if not DEBUG_OVERLAP_LOG then return end
	warn(string.format("[Integrator] %s: overlap loop exhausted, kart still in overlap", context))
	local n = surface.groundNormal or Vector3.zero
	local names = {}
	for _, p in parts do
		table.insert(names, p.Name)
	end
	print(string.format(
		"[OVERLAP-STUCK] context=%s drift=%s pos=(%.2f,%.2f,%.2f) yaw=%.3f normal=(%.3f,%.3f,%.3f) parts(%d)=[%s]",
		context, tostring(state.drift),
		state.position.X, state.position.Y, state.position.Z,
		state.yaw,
		n.X, n.Y, n.Z,
		#parts,
		table.concat(names, ",")
	))
end

local function forwardFromYaw(yaw: number): Vector3
	return Vector3.new(-math.cos(yaw), 0, math.sin(yaw))
end

local WALL_NORMAL_RCP = RaycastParams.new()
WALL_NORMAL_RCP.FilterType = Enum.RaycastFilterType.Include

-- Outward wall normal for a single overlap part against the kart at
-- kartPos. Primary path: ray from kart toward the part's AABB-clamped
-- closest point, return the hit normal flattened to horizontal. Fallback:
-- 8 cardinal rays if the primary misses (MeshParts whose AABB extends
-- past the collision surface land the closest-point in empty air).
-- Returns nil if no horizontal normal found (|n.Y| > 0.7 = floor/ceiling).
local function wallNormalForPart(part: BasePart, kartPos: Vector3): Vector3?
	if not part:IsA("BasePart") then return nil end
	WALL_NORMAL_RCP.FilterDescendantsInstances = { part }

	-- Closest point on the OBB to the kart.
	local cf = part.CFrame
	local sz = part.Size
	local localPos = cf:PointToObjectSpace(kartPos)
	local clampedLocal = Vector3.new(
		math.clamp(localPos.X, -sz.X * 0.5, sz.X * 0.5),
		math.clamp(localPos.Y, -sz.Y * 0.5, sz.Y * 0.5),
		math.clamp(localPos.Z, -sz.Z * 0.5, sz.Z * 0.5)
	)
	local closestWorld = cf:PointToWorldSpace(clampedLocal)
	local toClosest = closestWorld - kartPos
	local closestMag = toClosest.Magnitude

	local function tryRay(dir: Vector3): Vector3?
		local result = workspace:Raycast(kartPos, dir, WALL_NORMAL_RCP)
		if result then
			local n = result.Normal
			if math.abs(n.Y) < 0.7 then
				local horiz = Vector3.new(n.X, 0, n.Z)
				if horiz.Magnitude > 1e-3 then
					return horiz.Unit
				end
			end
		end
		return nil
	end

	if closestMag > 0.01 then
		local n = tryRay(toClosest.Unit * (closestMag + 4))
		if n then return n end
	end
	-- Cardinal fallback: 8 horizontal rays. Pick the first that hits with a
	-- horizontal normal. Resolution = 45 deg, more than enough to find the
	-- wall the kart is touching.
	for i = 0, 7 do
		local angle = i * math.pi / 4
		local dir = Vector3.new(math.cos(angle), 0, math.sin(angle)) * 12
		local n = tryRay(dir)
		if n then return n end
	end
	return nil
end

-- Sum-then-normalize the horizontal vectors from each overlapping part's center
-- to the kart pivot. Direction the kart should be pushed to escape the overlap.
-- Falls back to caller-supplied direction when the sum degenerates (parts on
-- opposite sides cancel, or all parts share kart's horizontal position).
local function computePushDirFromOverlap(
	probePos: Vector3,
	parts: { BasePart },
	fallbackDir: Vector3
): Vector3
	local sumX, sumZ = 0, 0
	for _, part in parts do
		local dx = probePos.X - part.Position.X
		local dz = probePos.Z - part.Position.Z
		local mag = math.sqrt(dx * dx + dz * dz)
		if mag > 1e-3 then
			sumX = sumX + dx / mag
			sumZ = sumZ + dz / mag
		end
	end
	local sumMag = math.sqrt(sumX * sumX + sumZ * sumZ)
	if sumMag < 1e-3 then
		return fallbackDir
	end
	return Vector3.new(sumX / sumMag, 0, sumZ / sumMag)
end

-- Cast a vertical ray from above the kart against a single ramp part to find
-- its top surface at the kart's X/Z. Used to decide whether the kart is on or
-- above the ramp's rideable surface (filter the overlap) or at its side or back
-- (treat as a wall). The raycast only fires when an overlap candidate is a
-- ramp-tagged part, so the cost is bounded to a handful per tick.
local function kartIsAboveRamp(rampPart: BasePart, kartPosition: Vector3, restingYOffset: number): boolean
	local rcp = RaycastParams.new()
	rcp.FilterType = Enum.RaycastFilterType.Include
	rcp.FilterDescendantsInstances = { rampPart }
	local origin = kartPosition + Vector3.new(0, 100, 0)
	local result = workspace:Raycast(origin, Vector3.new(0, -200, 0), rcp)
	if not result then
		return false
	end
	return kartPosition.Y > result.Position.Y + restingYOffset - 0.5
end

-- Classify an overlap part as a wall (= kart should be pushed out of it) vs
-- a floor / ceiling / overhead obstruction (= leave the kart alone). Uses the
-- part's local-Y extent and the kart's position transformed into the part's
-- local frame:
--
--   kart's localPos.Y near the part's local Y centerline  -> wall
--   kart's localPos.Y outside [-halfY, +halfY] + buffer    -> not a wall
--                                                              (kart above or
--                                                              below the part)
--
-- This is the same idea as "is the kart's Y inside the part's vertical
-- extent" but uses the part's OWN local Y axis, so it stays correct for
-- rotated parts (a wall tilted 30 deg still has the kart's level inside
-- its local Y range). Buffer excludes thin floors that the kart's center
-- sits just above and thin ceilings just below; we don't want those to
-- register as walls.
--
-- Doesn't raycast. The previous implementation cast a ray from kart to the
-- part's center and rejected hits whose Y was above kartY + a clearance
-- constant. For a tall wall whose center sits high above the kart, that ray
-- went steeply upward and tripped the clearance threshold, misclassifying
-- a real wall as "overhead obstruction".
local ISWALL_LOCAL_Y_BUFFER = 0.5
local function isWallPart(part: BasePart, kartPosition: Vector3, restingYOffset: number): boolean
	if CollectionService:HasTag(part, KART_PROBE_TAG) then return false end
	if CollectionService:HasTag(part, RAMP_TAG) then
		return not kartIsAboveRamp(part, kartPosition, restingYOffset)
	end
	local localPos = part.CFrame:PointToObjectSpace(kartPosition)
	local halfY = part.Size.Y * 0.5
	if localPos.Y < -halfY + ISWALL_LOCAL_Y_BUFFER then return false end
	if localPos.Y > halfY - ISWALL_LOCAL_Y_BUFFER then return false end
	return true
end

-- Decide whether to drop a sweep hit. For ramp-tagged hits, slope-top contacts
-- (high n.Y) are only dropped when motion is aligned with the slope's horizontal
-- axis; perpendicular approaches keep the hit so side and back faces of a ramp
-- block the kart. For non-ramp hits, any high n.Y (> 0.5) means floor-like and
-- is dropped.
local function shouldDropSweepHit(instance: BasePart?, planeNormal: Vector3, motionVec: Vector3): boolean
	if instance and CollectionService:HasTag(instance, RAMP_TAG) then
		if planeNormal.Y <= 0.5 then
			return false
		end
		local slopeHoriz = Vector3.new(planeNormal.X, 0, planeNormal.Z)
		if slopeHoriz.Magnitude < 1e-3 then
			return true
		end
		local motionHoriz = Vector3.new(motionVec.X, 0, motionVec.Z)
		if motionHoriz.Magnitude < 1e-3 then
			return true
		end
		local alignment = math.abs(motionHoriz.Unit:Dot(slopeHoriz.Unit))
		return alignment > 0.5
	end
	return planeNormal.Y > 0.5
end

local function countWalls(parts: { BasePart }, kartPosition: Vector3, restingYOffset: number): number
	local n = 0
	for _, part in parts do
		if isWallPart(part, kartPosition, restingYOffset) then
			n = n + 1
		end
	end
	return n
end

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
	state.wallHitFlag = false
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
		local kartGroundDelta = state.position.Y - (surface.groundY + stats.RestingYOffset)
		local notLaunched = math.abs(state.verticalVel or 0) < 5.0
		if kartGroundDelta < STICK_GROUND_THRESHOLD and notLaunched then
			grounded = true
		end
	end
	state.justLeftGround = prevGrounded and not grounded
	if state.justLeftGround then
		if groundDebugEnabled() then
			print(string.format(
				"[AIR-TRANSITION] tick=%d posY=%.3f vY=%.3f biasBefore=%.3f lastNormal=(%.3f,%.3f,%.3f) surface=%s",
				input.tick,
				state.position.Y,
				state.verticalVel or 0,
				state.groundYBias,
				state.lastGroundNormal.X, state.lastGroundNormal.Y, state.lastGroundNormal.Z,
				surface.surfaceName or "nil"
			))
		end
		state.groundYBias = 0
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

	if grounded then
		if DEBUG_SLOPE_ENTRY then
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
		local accel = stats.BaseAccel * accelMult
		local v = state.velocity

		if state.bounceStunTicksRemaining > 0 then
			-- Throttle and brake muted during post-collision stun so the knockback is visible instead of being instantly canceled by held input.
			if v > 0 then
				v = math.max(0, v - stats.RollingFriction * dt)
			elseif v < 0 then
				v = math.min(0, v + stats.RollingFriction * dt)
			end
		elseif input.throttle and not input.brake then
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
		elseif input.brake and not input.throttle then
			if v > 0 then
				v = math.max(0, v - stats.BrakeAccel * dt)
			else
				v = math.max(-stats.ReverseTopSpeed, v - stats.ReverseAccel * dt)
			end
		elseif input.throttle and input.brake then
			if v > 0 then
				v = math.max(0, v - stats.BrakeAccel * dt)
			else
				v = math.min(0, v + stats.BrakeAccel * dt)
			end
		else
			if v > 0 then
				v = math.max(0, v - stats.RollingFriction * dt)
			elseif v < 0 then
				v = math.min(0, v + stats.RollingFriction * dt)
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
		if sweep.hit and shouldDropSweepHit(sweep.instance, sweep.planeNormal, motionVec) then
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

		-- Pre-motion overlap. Catches walls the kart is already touching --
		-- Blockcast ignores these via initial-overlap semantics, so the
		-- sweep alone would miss them.
		local preOverlapHits = Wallcast.overlap(state.position, state.yaw, stats, overlapParams, surface.instance)

		-- Aggregate an outward wall normal across a set of overlap hits.
		-- Uses wallNormalForPart's raycast rather than isWallPart because
		-- isWallPart mis-classifies very tall walls as "overhead" -- a
		-- returned normal IS the wall signal.
		local function aggregateWallNormal(hits: { BasePart }, refPos: Vector3): (Vector3?, number)
			local sumX, sumZ, count = 0, 0, 0
			for _, part in hits do
				if CollectionService:HasTag(part, KART_PROBE_TAG) then continue end
				local n = wallNormalForPart(part, refPos)
				if n then
					sumX += n.X
					sumZ += n.Z
					count += 1
				end
			end
			local mag = math.sqrt(sumX * sumX + sumZ * sumZ)
			if mag < 1e-3 then return nil, count end
			return Vector3.new(sumX / mag, 0, sumZ / mag), count
		end

		local preWallNormal, preWallCount = aggregateWallNormal(preOverlapHits, state.position)
		local inWallContact = preWallCount > 0
		local preOverlapWalls = preWallCount  -- alias kept for the [WALL] log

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
		local wallBranch = "none"  -- diagnostic: which wall response branch fired this tick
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
				wallBranch = if sweep.hit then "freeze-sweep" elseif inWallContact then "freeze-overlap" else "freeze"
			else
				wallBranch = if sweep.hit then "slide-sweep" elseif inWallContact then "slide-overlap" else "slide"
				wallRedirectedMotion = (totalMove - motionVec).Magnitude > 1e-3
			end
			state.wallHitFlag = true
		else
			totalMove = motionVec
		end

		-- Post-motion overlap. Re-project totalMove against any wall the
		-- post-totalMove position would overlap (initial-overlap means the
		-- sweep can't see these). A tight 5% collapse threshold here
		-- freezes only true double-wall head-on hits.
		local postOverlapHits: { BasePart } = {}
		local postOverlapWalls = 0
		if totalMove.Magnitude > 1e-4 then
			local hypoPos = Vector3.new(
				state.position.X + totalMove.X,
				state.position.Y,
				state.position.Z + totalMove.Z
			)
			postOverlapHits = Wallcast.overlap(hypoPos, state.yaw, stats, overlapParams, surface.instance)
			local postWallNormal, postCount = aggregateWallNormal(postOverlapHits, hypoPos)
			postOverlapWalls = postCount
			if postWallNormal then
				local prevTotal = totalMove
				totalMove = slideAlongWall(totalMove, postWallNormal)
				if totalMove.Magnitude < prevTotal.Magnitude * 0.05 then
					totalMove = Vector3.zero
					wallBranch = if wallBranch == "none" then "freeze-post" else wallBranch .. "->freeze"
				else
					wallBranch = if wallBranch == "none" then "slide-post" else wallBranch .. "+slide-post"
					-- Guard against identity slides (motion already tangent).
					-- Marking those as redirected would feed atan2(motion)
					-- into the snap below; for v<0 that yields velDir+180,
					-- which sign-flips the (velDir, v) encoding without
					-- changing world-space motion and wedges the kart.
					if (totalMove - prevTotal).Magnitude > 1e-3 then
						wallRedirectedMotion = true
					end
				end
				if not wallNormal then wallNormal = postWallNormal end
				state.wallHitFlag = true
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
		-- WallSteerTau (frame-rate-independent via dt). Self-tapering --
		-- big deltas rotate fast, small deltas slow. Gated on:
		--   - motionVec > 1e-3: idle kart shouldn't oscillate, and at
		--     corners with flickering wall counts an idle wall-steer
		--     bounces yaw between the two walls' tangents.
		--   - |input.steer| < 0.1: player input is authority over wall.
		--     Without this, wall-steer fights the player and the kart
		--     rotates opposite to what they pressed.
		if wallNormal and motionVec.Magnitude > 1e-3 and math.abs(input.steer) < 0.1 then
			local fwdYaw = forwardFromYaw(state.yaw)
			local nDotFwd = fwdYaw.X * wallNormal.X + fwdYaw.Z * wallNormal.Z
			local tangentX = fwdYaw.X - wallNormal.X * nDotFwd
			local tangentZ = fwdYaw.Z - wallNormal.Z * nDotFwd
			local tMag = math.sqrt(tangentX * tangentX + tangentZ * tangentZ)
			if tMag > 1e-3 then
				local wallSteerAngle = math.atan2(tangentZ / tMag, -(tangentX / tMag))
				local wallSteerDelta = MathUtil.shortestArcDelta(wallSteerAngle, state.yaw)
				local wallSteerTau = stats.WallSteerTau or 0.35
				local alpha = 1 - math.exp(-dt / wallSteerTau)
				state.yaw = state.yaw + wallSteerDelta * alpha
			end
		end

		local newX = state.position.X + totalMove.X
		local newZ = state.position.Z + totalMove.Z

		local needsOverlapCheck = sweep.hit

		if DEBUG_SLOPE_LOG and surface.groundNormal and surface.groundNormal.Y < 0.99 then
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

		if DEBUG_SLOPE_LOG and surface.groundNormal and surface.groundNormal.Y < 0.99 and needsOverlapCheck then
			local probeOffset = MathUtil.yawRotate(stats.KartCenter, state.yaw)
			local probePos = Vector3.new(newX + probeOffset.X, state.position.Y + probeOffset.Y, newZ + probeOffset.Z)
			local probeCF = CFrame.new(probePos) * CFrame.fromOrientation(0, state.yaw, 0)
			local probeSz = Vector3.new(stats.KartHalfLength * 2, stats.KartHalfHeight * 2, stats.KartHalfWidth * 2)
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
				if countWalls(Wallcast.overlap(probePos, state.yaw, stats, overlapParams, surface.instance), probePos, stats.RestingYOffset) == 0 then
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
				state.wallHitFlag = true
				translationOverlapPushes += 1
			end
			if stuck then
				local probeOffset = MathUtil.yawRotate(stats.KartCenter, state.yaw)
				local probeCF = CFrame.new(newX + probeOffset.X, state.position.Y + probeOffset.Y, newZ + probeOffset.Z) * CFrame.fromOrientation(0, state.yaw, 0)
				local probeSz = Vector3.new(stats.KartHalfLength * 2, stats.KartHalfHeight * 2, stats.KartHalfWidth * 2)
				local parts = workspace:GetPartBoundsInBox(probeCF, probeSz, overlapParams)
				logOverlapStuck("translation grounded", state, surface, parts)
				wallStuck = true
			end
		end

		local yawRateBase = Steering.computeYawRate(state, input, stats)
		local yawRate = yawRateBase
		if state.drift then
			yawRate = yawRate * stats.DriftYawMultiplier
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
				wallOverrideFired = true
			end
		end
		local yawBeforeRotate = state.yaw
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
			local overlapping = Wallcast.overlap(probePos, state.yaw, stats, overlapParams, surface.instance)
			local walls: { BasePart } = {}
			for _, part in overlapping do
				if isWallPart(part, probePos, stats.RestingYOffset) then
					table.insert(walls, part)
				end
			end
			rotationOverlapWalls = math.max(rotationOverlapWalls, #walls)
			if #walls == 0 then
				stuck = false
				break
			end
			local rescueSign = if v >= 0 then 1 else -1
			local fallbackDir = -forwardFromYaw(state.yaw) * rescueSign
			local pushDir = computePushDirFromOverlap(probePos, walls, fallbackDir)
			newX = newX + pushDir.X * stats.WallOverlapPushDistance
			newZ = newZ + pushDir.Z * stats.WallOverlapPushDistance
			state.wallHitFlag = true
			rotationOverlapPushes += 1
		end
		if stuck then
			local probeOffset = MathUtil.yawRotate(stats.KartCenter, state.yaw)
			local probeCF = CFrame.new(newX + probeOffset.X, state.position.Y + probeOffset.Y, newZ + probeOffset.Z) * CFrame.fromOrientation(0, state.yaw, 0)
			local probeSz = Vector3.new(stats.KartHalfLength * 2, stats.KartHalfHeight * 2, stats.KartHalfWidth * 2)
			local parts = workspace:GetPartBoundsInBox(probeCF, probeSz, overlapParams)
			logOverlapStuck("rotation-clip", state, surface, parts)
			wallStuck = true
		end

		if DEBUG_WALL_LOG and (state.wallHitFlag or prevWallHitFlag) then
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
				preOverlapWalls,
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

		-- Two-pass: pass 1 accumulates per-contact impulse and separation against pre-tick velocity for order independence, pass 2 applies.
		local getKartContact = world.getKartContact
		if getKartContact then
			local hits = world.preTickContacts or Wallcast.overlap(Vector3.new(newX, state.position.Y, newZ), state.yaw, stats, overlapParams, surface.instance)
			local fwdPre = forwardFromYaw(prevVelDirAngle)
			local selfVxPre = fwdPre.X * preTickVel
			local selfVzPre = fwdPre.Z * preTickVel
			local selfMass = stats.Mass
			local fwdSelf = forwardFromYaw(prevYaw)
			local rightSelfX, rightSelfZ = fwdSelf.Z, -fwdSelf.X
			for _, part in hits do
				if not CollectionService:HasTag(part, KART_PROBE_TAG) then continue end
				local info = getKartContact(part)
				if info == nil or not info.grounded then continue end
				-- Normal/pen are computed against the POST-motion position (newX,newZ), not prevPosition. At high speed (~1.5+ studs/tick) prevPosition can be outside the contact margin while newX/newZ is already inside the other kart's OBB; using prevPosition there would either miss the impulse (probe not in broad-phase) or compute a negative penetration that math.max-clamps to zero (no separation push), so the kart visibly overshoots the contact point by 1+ studs before bouncing. newX/newZ reflects where the kart actually ends up this tick after the motion sweep.
				-- Project from each kart's OBB center, not its rootPart, so contact distance matches the visual envelope when the body mesh is offset from the bounding box.
				local ownOff = MathUtil.yawRotate(stats.KartCenter, state.yaw)
				local otherOff = MathUtil.yawRotate(info.centerLocal, info.yaw)
				local nxRaw = (newX + ownOff.X) - (info.position.X + otherOff.X)
				local nzRaw = (newZ + ownOff.Z) - (info.position.Z + otherOff.Z)
				local nMag = math.sqrt(nxRaw * nxRaw + nzRaw * nzRaw)
				if nMag < 1e-3 then continue end
				local nx = nxRaw / nMag
				local nz = nzRaw / nMag
				local fwdOther = forwardFromYaw(info.yaw)
				local rightOtherX, rightOtherZ = fwdOther.Z, -fwdOther.X
				local rSelf = math.abs(stats.KartHalfLength * (fwdSelf.X * nx + fwdSelf.Z * nz))
					+ math.abs(stats.KartHalfWidth * (rightSelfX * nx + rightSelfZ * nz))
				local rOther = math.abs(info.halfLength * (fwdOther.X * nx + fwdOther.Z * nz))
					+ math.abs(info.halfWidth * (rightOtherX * nx + rightOtherZ * nz))
				local vRelN = (selfVxPre - info.velocity.X) * nx + (selfVzPre - info.velocity.Z) * nz
				local pen = math.max(0, rSelf + rOther - nMag)
				-- Skip only true phantoms: no overlap AND no approach. pen > 0 (geometric overlap, e.g. side-by-side parallel motion) fires the bounce even when vRelN >= 0, because the BounceFloorSpeed floor enforcement below boosts j to give a perpendicular push at BFS regardless of the elastic term's sign.
				if pen <= 0 and vRelN >= 0 then continue end
				local sepDist = math.min(pen, stats.MaxSeparationPush) * info.mass / (selfMass + info.mass)
				state.pendingSeparation = state.pendingSeparation + Vector3.new(nx * sepDist, 0, nz * sepDist)
				-- Skip impulse (but keep separation) during post-bounce stun. Prevents the relaxed gate from re-firing the bounce on persistent overlap (e.g. high-speed overshoot that the separation push hasn't fully resolved yet).
				if state.bounceStunTicksRemaining > 0 then continue end
				-- DriftMinSpeed gate filters weak approach jitter, but pen > 0 (actual overlap) overrides it.
				if pen <= 0 and -vRelN < stats.DriftMinSpeed then continue end
				local invMassSum = 1 / selfMass + 1 / info.mass
				local jMax = stats.ImpulseMagnitudeCap * math.min(selfMass, info.mass)
				local jElastic = math.clamp(-(1 + stats.Restitution) * vRelN / invMassSum, -jMax, jMax)
				-- Elastic alone can't reverse the driver in rear-ends or low-closing-speed contacts. Boost j so the driver's own velocity along contact normal post-impulse is at least BounceFloorSpeed (separating). Asymmetric per side; each kart's own pass enforces its own floor.
				local selfVNPre = selfVxPre * nx + selfVzPre * nz
				local selfVNPostElastic = selfVNPre + jElastic / selfMass
				local j = jElastic
				if selfVNPostElastic < stats.BounceFloorSpeed then
					local extraJ = (stats.BounceFloorSpeed - selfVNPostElastic) * selfMass
					j = math.min(jElastic + extraJ, jMax)
				end
				state.pendingImpulse = state.pendingImpulse + Vector3.new(nx * j, 0, nz * j)
				state.collidedThisTick = true
				state.bounceStunTicksRemaining = math.max(state.bounceStunTicksRemaining, stats.BounceStunTicks)
			end
			if state.collidedThisTick then
				-- Kart impacts cancel drift immediately. The follow-up bounce-stun gate in Tick.run
				-- keeps held drift input from re-entering powerslide while the impulse settles.
				state.drift = false
				-- Wall-bounce along the contact normal (sum of per-contact normals as pendingImpulse). Cancel velocity into the contact direction, then damp the velocity component along the contact tangent (so glancing/sideswipe hits scrub forward speed instead of just sliding along), then push along the contact normal at BounceFloorSpeed. Head-on bounces aren't affected by tangent damping because vAlongOpposite cancellation already zeros out the tangential velocity.
				local impulseMag = state.pendingImpulse.Magnitude
				if impulseMag > 1e-3 then
					local nx = state.pendingImpulse.X / impulseMag
					local nz = state.pendingImpulse.Z / impulseMag
					local preFwd = forwardFromYaw(state.velDirAngle)
					local vx = preFwd.X * state.velocity
					local vz = preFwd.Z * state.velocity
					local vAlongOpposite = -vx * nx - vz * nz
					if vAlongOpposite > 0 then
						vx = vx + vAlongOpposite * nx
						vz = vz + vAlongOpposite * nz
					end
					local tx = -nz
					local tz = nx
					local vAlongTangent = vx * tx + vz * tz
					vx = vx - vAlongTangent * tx * stats.SideHitTangentDamp
					vz = vz - vAlongTangent * tz * stats.SideHitTangentDamp
					vx = vx + nx * stats.BounceFloorSpeed
					vz = vz + nz * stats.BounceFloorSpeed
					local newSpeed = math.sqrt(vx * vx + vz * vz)
					if newSpeed > 1e-3 then
						state.velocity = newSpeed
						state.velDirAngle = math.atan2(vz, -vx)
					else
						state.velocity = 0
					end
				end
			end
			newX = newX + state.pendingSeparation.X
			newZ = newZ + state.pendingSeparation.Z
		end

		local groundY = surface.groundY :: number
		local restingY = groundY + stats.RestingYOffset
		local currN = surface.groundNormal or Vector3.yAxis

		-- Y bias: only on surface-normal transitions, only preserves upward
		-- clearance (smooth land from ramp to flat). For small bumps that
		-- don't change the surface normal, the two-point ground sampling in
		-- SurfaceQuery already averages the bump's effect with the
		-- surrounding floor — no second smoothing pass needed, which avoids
		-- the visible kart-lags-behind-ramp feel from compound smoothing.
		if prevGrounded and math.abs(currN.Y - state.lastGroundNormal.Y) > SEAM_NORMAL_Y_DELTA then
			local rawBias = state.position.Y - restingY
			state.groundYBias = math.max(0, rawBias)
		end
		state.groundYBias = math.max(0, state.groundYBias * math.exp(-dt / 0.1))
		if state.groundYBias < 0.01 then
			state.groundYBias = 0
		end
		state.position = Vector3.new(newX, restingY + state.groundYBias, newZ)
		state.lastGroundNormal = currN
		if DEBUG_STATE_LOG then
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
	else
		if state.justLeftGround then
			local lastNormal = state.lastGroundNormal
			local slopeAngle = math.acos(math.clamp(lastNormal.Y, -1, 1))
			if slopeAngle >= stats.MinRampAngle then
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
		end

		local yawRate = Steering.computeYawRate(state, input, stats) * stats.AirYawRateMultiplier
		state.yaw = state.yaw - yawRate * dt

		state.verticalVel = state.verticalVel - stats.Gravity * dt

		local airV = state.airHorizontalVel or Vector3.zero
		local motionVec = Vector3.new(airV.X * dt, state.verticalVel * dt, airV.Z * dt)
		local sweep = Wallcast.sweep(state.position, state.yaw, motionVec, stats, rcParams)
		if sweep.hit and sweep.instance and CollectionService:HasTag(sweep.instance, KART_PROBE_TAG) then
			sweep = { hit = false, distance = 0, planeNormal = Vector3.zero, instance = nil }
		end

		local totalMove: Vector3
		if sweep.hit then
			local moveDir = motionVec.Unit
			local actualMove = moveDir * sweep.distance
			local remainder = motionVec - actualMove
			local n = sweep.planeNormal

			if math.abs(n.Y) > CEILING_FLOOR_NORMAL_Y then
				state.verticalVel = 0
				totalMove = actualMove + Vector3.new(remainder.X, 0, remainder.Z)
			else
				local slideMove = remainder - n * remainder:Dot(n)
				totalMove = actualMove + slideMove

				local horzSpeed = math.sqrt(airV.X * airV.X + airV.Z * airV.Z)
				local slideHorz = Vector3.new(slideMove.X, 0, slideMove.Z)
				if slideHorz.Magnitude > 1e-4 and horzSpeed > 1e-4 then
					state.airHorizontalVel = slideHorz.Unit * horzSpeed
				else
					state.airHorizontalVel = Vector3.zero
				end
			end
			state.wallHitFlag = true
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
				if countWalls(Wallcast.overlap(probePos, state.yaw, stats, overlapParams), probePos, stats.RestingYOffset) == 0 then
					stuck = false
					break
				end
				local pushDir = sweep.planeNormal
				newX = newX + pushDir.X * stats.WallOverlapPushDistance
				newY = newY + pushDir.Y * stats.WallOverlapPushDistance
				newZ = newZ + pushDir.Z * stats.WallOverlapPushDistance
				state.wallHitFlag = true
			end
			if stuck then
				local probeOffset = MathUtil.yawRotate(stats.KartCenter, state.yaw)
				local probeCF = CFrame.new(newX + probeOffset.X, newY + probeOffset.Y, newZ + probeOffset.Z) * CFrame.fromOrientation(0, state.yaw, 0)
				local probeSz = Vector3.new(stats.KartHalfLength * 2, stats.KartHalfHeight * 2, stats.KartHalfWidth * 2)
				local parts = workspace:GetPartBoundsInBox(probeCF, probeSz, overlapParams)
				logOverlapStuck("translation airborne", state, surface, parts)
				wallStuck = true
			end
		end

		if surface.groundY ~= nil and state.verticalVel <= 0 then
			local restingY = (surface.groundY :: number) + stats.RestingYOffset
			if newY <= restingY then
				local correctionY = restingY - newY
				if groundDebugEnabled() then
					print(string.format(
						"[LANDING] tick=%d correctionY=%.3f newY=%.3f restingY=%.3f vY=%.3f biasBefore=%.3f surface=%s",
						input.tick,
						correctionY,
						newY,
						restingY,
						state.verticalVel,
						state.groundYBias,
						surface.surfaceName or "nil"
					))
				end
				newY = restingY
				state.verticalVel = 0
				state.groundYBias = 0
				state.lastGroundNormal = surface.groundNormal or Vector3.yAxis
				grounded = true
				local landingForward = forwardFromYaw(state.yaw)
				local airVAfter = state.airHorizontalVel or Vector3.zero
				state.velocity = airVAfter.X * landingForward.X + airVAfter.Z * landingForward.Z
				state.airHorizontalVel = nil
			end
		end

		state.position = Vector3.new(newX, newY, newZ)
	end

	if groundDebugEnabled() then
		local groundYStr = if surface.groundY then string.format("%.2f", surface.groundY) else "nil"
		print(string.format(
			"[STATE] tick=%d onGround=%s prevGrounded=%s surface=%s groundY=%s queryPos=(%.2f,%.2f,%.2f) vY=%.2f predicted=(%.2f,%.2f,%.2f) bias=%.3f normal=(%.3f,%.3f,%.3f)",
			input.tick,
			tostring(grounded),
			tostring(prevGrounded),
			surface.surfaceName or "nil",
			groundYStr,
			kartXPre, kartYPre, kartZPre,
			vYPre,
			state.position.X, state.position.Y, state.position.Z,
			state.groundYBias,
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
			-- Airborne: revert X/Z and yaw, but KEEP Y and verticalVel so
			-- gravity still pulls the kart down. Without this, a kart wedged
			-- against any geometry mid-air resets vY to 0 every tick and
			-- hangs there forever.
			state.position = Vector3.new(prevPosition.X, state.position.Y, prevPosition.Z)
			state.yaw = prevYaw
			state.velDirAngle = prevVelDirAngle
			state.velocity = 0
			state.airHorizontalVel = Vector3.zero
		end
		state.wallHitFlag = true
	end

	state.onGround = grounded
	state.surfaceName = surface.surfaceName
end

return Integrator
