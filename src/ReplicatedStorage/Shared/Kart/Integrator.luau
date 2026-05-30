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

	Wall response (driven by two contact sources):
	  - sweep:       forward Blockcast against motionVec. Detects walls
	                 the kart is moving into. Yields an exact surface
	                 normal in sweep.planeNormal.
	  - WallProbe:   8 horizontal raycasts from kart center (kart-local
	                 forward/back/sides/diagonals) at body height, each
	                 reaching just past the kart envelope. Each hit with
	                 a wall-tilted normal is a Contact. Probe is run at
	                 the pre-motion pose (preContacts), at the post-move
	                 position (postContacts), and again after yaw rotation
	                 to drive the rotation-overlap loop. Replaces the
	                 old GetPartsInPart -> isWallPart -> wallNormalForPart
	                 chain that was fooled by MeshPart AABBs.
	The wall response then runs:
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

	Debug flags read via DebugFlags ("Kart_<NAME>" workspace attributes):
	PHASE_LOG, SLOPE_LOG, STATE_LOG, OVERLAP_LOG, SLOPE_ENTRY, WALL_LOG.
	All default off. PHASE_LOG and ground/landing prints also fire when
	workspace.KartGroundDebug attribute is true. Toggle live e.g.:
	workspace:SetAttribute("Kart_WALL_LOG", true).
]]

local CollectionService = game:GetService("CollectionService")
local Types = require(script.Parent.Types)
local KartConfigs = require(script.Parent.KartConfigs)
local Steering = require(script.Parent.Steering)
local Wallcast = require(script.Parent.Wallcast)
local MathUtil = require(script.Parent.MathUtil)
local DebugFlags = require(script.Parent.DebugFlags)
local WallClassify = require(script.Parent.WallClassify)
local WallProbe = require(script.Parent.WallProbe)

local Integrator = {}

local CEILING_FLOOR_NORMAL_Y = 0.7
local SEAM_NORMAL_Y_DELTA = 0.01
local MOTION_FALLBACK_MIN_MAG = 1e-3
local KART_PROBE_TAG = WallClassify.KART_PROBE_TAG
local RAMP_TAG = WallClassify.RAMP_TAG

-- Debug flag reads centralized in DebugFlags (Workspace attribute
-- "Kart_<NAME>"). Defaults to false when the attribute is absent, matching
-- the previous `local DEBUG_X = false` semantics. Per-tick wall-contact
-- diagnostics (WALL_LOG) emit one [WALL] line whenever the kart is in
-- contact with a wall this tick or last tick; fields cover branch, sweep
-- state, overlap counts, wall normal, input, velocity, motion magnitudes,
-- yaw rate, override status, and slip.
local DEBUG_ATTRIBUTE = "KartGroundDebug"

local function groundDebugEnabled(): boolean
	return DebugFlags.read("PHASE_LOG") or workspace:GetAttribute(DEBUG_ATTRIBUTE) == true
end

local function logOverlapStuck(
	context: string,
	state: Types.KartState,
	surface: Types.SurfaceInfo,
	parts: { BasePart }
)
	if not DebugFlags.read("OVERLAP_LOG") then return end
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

-- Sum-then-normalize the outward direction across a set of WallProbe.Contact
-- entries. Used by overlap-push loops as the direction to nudge the kart.
local function pushDirFromContacts(contacts, fallbackDir: Vector3): Vector3
	local sumX, sumZ = 0, 0
	for _, c in contacts do
		sumX += c.normal.X
		sumZ += c.normal.Z
	end
	local mag = math.sqrt(sumX * sumX + sumZ * sumZ)
	if mag < 1e-3 then return fallbackDir end
	return Vector3.new(sumX / mag, 0, sumZ / mag)
end

-- Decide whether to drop a sweep hit. For ramp-tagged hits, slope-top
-- contacts drop only when motion is aligned with the slope's horizontal
-- axis. For everything else, the shared drive-angle threshold decides.
local function shouldDropSweepHit(instance: BasePart?, planeNormal: Vector3, motionVec: Vector3, kartY: number): boolean
	if instance and CollectionService:HasTag(instance, RAMP_TAG) then
		-- Ramp tags keep the normal-angle-only check (heights of ramp
		-- segments are typically short by design; the tag is the trust
		-- signal). The full wall check would reject low ramps as "not
		-- tall enough" which isn't what we want here.
		if WallClassify.isWallNormal(planeNormal) then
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
	-- Drop if NOT a wall (normal angle + height).
	return not WallClassify.isWall(planeNormal, instance, kartY)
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

	-- Ability-driven runtime size scale (Mini Mode etc). Auto-expires on
	-- timer so abilities don't need a separate "restore" RPC. When scale
	-- is in effect we also shrink RestingYOffset so the smaller kart sits
	-- ON the road instead of hovering at full-size ground clearance.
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
	local restingYOffset = stats.RestingYOffset * sizeScale
	state.wallHitFlag = false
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
		local kartGroundDelta = state.position.Y - (surface.groundY + restingYOffset)
		local notLaunched = math.abs(state.verticalVel or 0) < 5.0
		if kartGroundDelta < STICK_GROUND_THRESHOLD and notLaunched then
			grounded = true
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

	if grounded then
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
		-- the kart would now be touching at the post-move position.
		local postContacts: { WallProbe.Contact } = {}
		local postOverlapWalls = 0
		if totalMove.Magnitude > 1e-4 then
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
				local alpha = (1 - math.exp(-dt / wallSteerTau)) * scale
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
		if state.drift then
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
		if wallNormal then
			local preFwd = forwardFromYaw(prevVelDirAngle)
			local preVx = preFwd.X * preTickVel
			local preVz = preFwd.Z * preTickVel
			local approach = -(preVx * wallNormal.X + preVz * wallNormal.Z)
			-- Angle-aware bounce. The reflective kick magnitude is
			-- (1 + R) * boost * approach, which is naturally
			-- proportional to the angle of attack — `approach` is just
			-- velocity·(-normal), i.e. velocity magnitude × sin(angle
			-- between velocity and wall). So:
			--   Glancing scrape  (small approach) → small kick — kart
			--     gets a gentle "nudge off the wall" while sliding
			--     forward (tangent component preserved by preVx/preVz).
			--   Head-on slam     (large approach) → big kick — kart
			--     reverses direction sharply, energy capped at the
			--     pre-tick speed below.
			-- Threshold: very shallow scrapes use pure slide so you can
			-- ride a wall. Anything past ~5 stud/sec into-the-wall is a
			-- real impact and gets the rebound kick.
			local WALL_BOUNCE_MIN_APPROACH = 5
			if approach > WALL_BOUNCE_MIN_APPROACH then
				local boost = stats.BounceMagnitudeBoost or 1
				local kick = (1 + stats.Restitution) * boost * approach
				local newVx = preVx + wallNormal.X * kick
				local newVz = preVz + wallNormal.Z * kick
				local newSpeed = math.sqrt(newVx * newVx + newVz * newVz)
				-- Cap so a single wall bounce can't return MORE speed
				-- than you entered with. (1 + R) * boost > 2 was making
				-- pinball bounces gain energy each rebound → kart
				-- accelerated to absurd speeds wedged between two walls.
				-- Cap at 1.0 × preTickVel = energy-preserving max.
				if newSpeed > preTickVel and preTickVel > 1e-3 then
					local scale = preTickVel / newSpeed
					newVx = newVx * scale
					newVz = newVz * scale
					newSpeed = preTickVel
				end
				if newSpeed > 1e-3 then
					local prevSpeed = state.velocity
					state.velocity = newSpeed
					state.velDirAngle = math.atan2(newVz, -newVx)
					state.bounceStunTicksRemaining = math.max(
						state.bounceStunTicksRemaining, stats.BounceStunTicks)

					-- ARCADE YAW SPIN on wall hits — same idea as kart-vs-
					-- kart. Side-swiping a wall twists the kart's facing;
					-- head-on hits just rebound. Spin direction = sign of
					-- fwd × wallNormal.
					local fwdNow = forwardFromYaw(prevYaw)
					local sideness = 1 - math.abs(fwdNow.X * wallNormal.X + fwdNow.Z * wallNormal.Z)
					local spinSign = fwdNow.X * wallNormal.Z - fwdNow.Z * wallNormal.X
					if spinSign > 0 then spinSign = 1
					elseif spinSign < 0 then spinSign = -1
					else spinSign = 0 end
					local yawSpin = kick * sideness * (stats.BounceYawSpinFactor or 0) * spinSign
					state.yaw = state.yaw + yawSpin

					-- Yaw snap toward the rebound direction. Used to be
					-- multiplied by `sideness`, which meant head-on hits
					-- (sideness ≈ 0) got no facing correction at all and
					-- subsequent bounces against the same wall felt
					-- "stuck pointing into the wall." Give a baseline
					-- weight so every meaningful hit redirects facing,
					-- with side hits redirecting more strongly.
					local YAW_SNAP_FACTOR = 0.35
					local snapWeight = 0.5 + 0.5 * sideness
					local yawErr = MathUtil.shortestArcDelta(state.velDirAngle, state.yaw)
					state.yaw = state.yaw + yawErr * YAW_SNAP_FACTOR * snapWeight

					if workspace:GetAttribute("Kart_BounceLog") == true then
						print(string.format(
							"[WallBounce] approach=%5.1f kick=%6.1f sideness=%.2f yawSpin=%+.3f  vBefore=%6.1f → vAfter=%6.1f  wallN=(%+.2f,%+.2f)",
							approach, kick, sideness, yawSpin,
							prevSpeed, state.velocity,
							wallNormal.X, wallNormal.Z))
					end
				end
			elseif workspace:GetAttribute("Kart_BounceLog") == true then
				print(string.format(
					"[WallBounce] skip — approach=%5.1f below MIN=%d (glancing slide)",
					approach, WALL_BOUNCE_MIN_APPROACH))
			end
		end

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
			local logBounce = workspace:GetAttribute("Kart_BounceLog") == true
			local seenAnyProbe = false
			local seenAnyInfo = false
			for _, part in hits do
				if not CollectionService:HasTag(part, KART_PROBE_TAG) then continue end
				seenAnyProbe = true
				local info = getKartContact(part)
				if info == nil then
					if logBounce then print(string.format("[Bounce] skip part=%s reason=no-info", part:GetFullName())) end
					continue
				end
				if not info.grounded then
					if logBounce then print(string.format("[Bounce] skip part=%s reason=remote-not-grounded", part.Name)) end
					continue
				end
				seenAnyInfo = true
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
				-- Hitbox scale: shrinks the contact OBB so collision matches
				-- the visible chassis rather than the full model bounding
				-- box (decorations / spoilers excluded). Same scale used
				-- by the broad-phase contact list in RemoteContactProvider.
				local hbs = stats.KartHitboxScale or 1.0
				local rSelf = (math.abs(halfL * (fwdSelf.X * nx + fwdSelf.Z * nz))
					+ math.abs(halfW * (rightSelfX * nx + rightSelfZ * nz))) * hbs
				local rOther = (math.abs(info.halfLength * (fwdOther.X * nx + fwdOther.Z * nz))
					+ math.abs(info.halfWidth * (rightOtherX * nx + rightOtherZ * nz))) * hbs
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
				-- Charge/tier are wiped here so the next-tick stun-driven driftEnded in
				-- Tick.run finds tier=0 and awards no release boost (you got bumped, you
				-- lose the slide reward -- matches MK behavior).
				state.drift = false
				state.driftDir = 0
				state.driftCharge = 0
				state.driftTier = 0
				-- Wall-bounce along the contact normal (sum of per-contact normals as pendingImpulse). Cancel velocity into the contact direction, then damp the velocity component along the contact tangent (so glancing/sideswipe hits scrub forward speed instead of just sliding along), then push along the contact normal at BounceFloorSpeed. Head-on bounces aren't affected by tangent damping because vAlongOpposite cancellation already zeros out the tangential velocity.
				local impulseMag = state.pendingImpulse.Magnitude
				if impulseMag > 1e-3 then
					local nx = state.pendingImpulse.X / impulseMag
					local nz = state.pendingImpulse.Z / impulseMag
					local preFwd = forwardFromYaw(state.velDirAngle)
					local vBeforeSpeed = state.velocity
					local vx = preFwd.X * state.velocity
					local vz = preFwd.Z * state.velocity
					-- Save the closing-speed component for logging.
					local closingSpeed = -vx * nx - vz * nz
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
					-- Speed-proportional kick: applies the elastic impulse
					-- magnitude divided by mass (= velocity change from j),
					-- with BounceFloorSpeed as a minimum guarantee, then
					-- scaled by BounceMagnitudeBoost for arcade feel.
					local boost = stats.BounceMagnitudeBoost or 1
					local kickFromImpulse = (impulseMag / stats.Mass) * boost
					local kickMag = math.max(stats.BounceFloorSpeed * boost, kickFromImpulse)
					vx = vx + nx * kickMag
					vz = vz + nz * kickMag

					-- ARCADE YAW SPIN: side hits (contact normal perpendicular
					-- to kart's forward) twist the kart's facing. Front/back
					-- hits give no spin (kart's forward is aligned with the
					-- normal, sideness = 0). The cross product fwd × normal
					-- gives the sign — positive = normal is to the right of
					-- forward → spin one way, negative → other way.
					local sideness = 1 - math.abs(fwdSelf.X * nx + fwdSelf.Z * nz)
					local spinSign = fwdSelf.X * nz - fwdSelf.Z * nx
					-- math.sign without the 0 case: keep deterministic sign.
					if spinSign > 0 then spinSign = 1
					elseif spinSign < 0 then spinSign = -1
					else spinSign = 0 end
					local yawSpin = kickMag * sideness * (stats.BounceYawSpinFactor or 0) * spinSign
					state.yaw = state.yaw + yawSpin
					local newSpeed = math.sqrt(vx * vx + vz * vz)
					if newSpeed > 1e-3 then
						state.velocity = newSpeed
						state.velDirAngle = math.atan2(vz, -vx)
					else
						state.velocity = 0
					end
					if workspace:GetAttribute("Kart_BounceLog") == true then
						print(string.format(
							"[Bounce] vBefore=%6.1f closing=%6.1f impulseMag=%7.1f boost=%.2f kickFromImpulse=%6.1f BFS×boost=%5.1f → kickUsed=%6.1f vAfter=%6.1f  (R=%.2f cap=%.0f mass=%.1f)",
							vBeforeSpeed, closingSpeed,
							impulseMag, boost, kickFromImpulse, stats.BounceFloorSpeed * boost,
							kickMag, state.velocity,
							stats.Restitution, stats.ImpulseMagnitudeCap, stats.Mass))
					end
				end
			end
			newX = newX + state.pendingSeparation.X
			newZ = newZ + state.pendingSeparation.Z
		end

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
	else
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

		state.position = Vector3.new(newX, newY, newZ)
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
			-- Airborne: revert X/Z so the kart doesn't tunnel, but KEEP Y and
			-- verticalVel so gravity still pulls it down. We do NOT revert yaw
			-- here -- the player's steer must land so they can rotate away from
			-- the wall.
			--
			-- Crucially we PRESERVE airHorizontalVel instead of zeroing it.
			-- Under air control (BalloonBoost) the bend block above re-aims
			-- horizontal velocity toward yaw, but only when horzSpeed > 0.1.
			-- Zeroing it left nothing to redirect, so a kart that flew into a
			-- wall mid-float was pinned forever -- gravity is cut, so it never
			-- descended past the wall, and every tick wiped the momentum the
			-- player was trying to build to fly out. Keeping the magnitude lets
			-- steering rotate the velocity off the wall over a few ticks until
			-- the sweep clears and the kart slides free.
			state.position = Vector3.new(prevPosition.X, state.position.Y, prevPosition.Z)
			state.velDirAngle = prevVelDirAngle
		end
		state.wallHitFlag = true
	end

	state.onGround = grounded
	state.surfaceName = surface.surfaceName

	-- Velocity-change diagnostic. Slide source (sweep/preOv/postOv/air-sweep)
	-- actually changes velocity -> blamed first. Push source is shown
	-- separately in the HUD so the user can see when push loops fired
	-- without conflating them with slowdown.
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
