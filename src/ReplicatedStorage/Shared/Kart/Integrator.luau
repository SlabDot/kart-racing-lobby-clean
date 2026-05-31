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
-- Walls tagged with this (CollectionService) can be wall-ridden when
-- Config.WallRideEnabled. See the wall-ride blocks in the grounded entry +
-- airborne branch below.
local WALL_RIDE_TAG = "WallRide"
-- Contact-loss grace for a ride (ticks ≈ 1/60s). Spans the entry tick (kart
-- hasn't reached the wall yet) and brief seam separations before detach.
local WALL_RIDE_GRACE_TICKS = 8
-- Per-tick easing of the kart toward its wall standoff. 0.5 ≈ converges in a
-- few ticks (smooth pull onto the wall on entry, no overshoot so it can't punch
-- through). Raise toward 1 for a harder/instant snap, lower for a lazier hug.
local WALL_FOLLOW_ALPHA = 0.5

-- Steer response rate (units/sec) for the direct, auto-centering model (Rocket
-- League feel): how fast the smoothed steer chases the raw key, AND how fast it
-- returns to 0 when you release -- press A/D to turn, let go to straighten, no
-- held angle to counter out of. 9 ≈ ~0.11s to full lock: responsive, with just
-- enough smoothing to take the snap off the onset. Higher = sharper/twitchier.
local STEER_RESPONSE_RATE = 9.0

-- Rocket-League throttle feel: real RL acceleration is ~1600 uu/s² at a standstill
-- and tapers to ~0 as you approach the throttle-only cap -- a punchy launch with a
-- soft, "earned" top end, NOT the flat constant accel we had. These multiply
-- BaseAccel by the launch value at rest and the top value near the cap, lerped by
-- speed fraction. Launch >1 so off-the-line is snappy; top <1 so the last stretch
-- to max eases in instead of slamming the cap.
-- Free-steer authority multiplier during the Drift+Nitro spin window (so the
-- controllable boost turns sharply where you point). 1.0 = normal steering.
local SPIN_STEER_MULT = 1.6

-- Getting hit by a battering ram (other kart's info.ramming): you're flung away
-- along the contact normal at RAM_KNOCKBACK studs/s, shoved RAM_SEPARATION apart,
-- and stunned RAM_VICTIM_STUN ticks -- a hard launch, not a normal bump.
local RAM_KNOCKBACK = 95
local RAM_SEPARATION = 1.2
local RAM_VICTIM_STUN = 14

local ACCEL_LAUNCH_MULT = 1.6
-- Raised 0.3->0.5: at 0.3 the push faded to almost nothing near the cap, so top
-- speed felt floaty/weak. 0.5 keeps real pull into the top end (still tapered from
-- the punchy launch), then the sustain surge carries you past base top speed.
local ACCEL_TOP_MULT = 0.5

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

-- Toggle in Studio: workspace:SetAttribute("Kart_WallRideLog", true) to trace
-- wall-ride entry / detach in the output.
local function wallRideLogEnabled(): boolean
	return workspace:GetAttribute("Kart_WallRideLog") == true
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

	-- Direct, auto-centering steer (Rocket League feel): the smoothed steer eases
	-- toward the raw key and back to 0 the instant you release, so pressing A/D
	-- turns and letting go straightens the kart -- no held angle to counter-steer
	-- out of. Rate-limited so the onset isn't an instant snap. Raw input.steer is
	-- left as-is for drift-lock, side-FX, and the camera peek; only the yaw
	-- integration reads steerSmoothed.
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

	-- ── Wall-ride entry (grounded → cling) ────────────────────────────────
	-- Before committing to the grounded branch: if we're driving into a
	-- WallRide-tagged wall fast enough, convert to airborne THIS tick and seed
	-- the air-branch wall-ride. We do this here (not in the grounded wall
	-- response) so the existing, heavily-tuned grounded slide/stop logic is
	-- untouched — riding is purely additive. Inert unless the feature is on,
	-- a wall ahead is tagged, and it's steep enough. justLeftGround was already
	-- computed (as false, since we were grounded), so flipping grounded here
	-- does NOT trip the ramp-launch path — exactly what we want.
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
			-- Redirect momentum ALONG the wall (project out the into-wall part)
			-- and only commit if that along-wall speed clears the entry bar — so
			-- a glancing approach grabs on with its speed kept, while a dead
			-- head-on hit (along-wall ≈ 0) just does the normal wall stop. A
			-- small upward kick lifts the kart onto the face so it climbs the
			-- wall instead of skimming the floor and instantly re-landing.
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

	if grounded then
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
			-- Battering ram (Drift+Nitro): shrug off ALL kart contact -- no impulse,
			-- separation, or stun -- so we plow through. The other kart still gets
			-- knocked away by our high boost speed on its own client.
			local iAmRamming = state.ramUntil ~= nil and os.clock() < (state.ramUntil :: number)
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
				-- Ramming: ignore this contact entirely (we plow through unaffected).
				if iAmRamming then continue end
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
				-- Hit by a battering ram: fling away along the normal (nx,nz point
				-- from the rammer toward us) + stun, regardless of closing speed --
				-- skip the normal bump entirely. Gated on not-already-stunned so it
				-- launches once instead of compounding while the rammer passes through.
				if info.ramming and state.bounceStunTicksRemaining == 0 then
					state.pendingSeparation = state.pendingSeparation + Vector3.new(nx * RAM_SEPARATION, 0, nz * RAM_SEPARATION)
					state.pendingImpulse = state.pendingImpulse + Vector3.new(nx * RAM_KNOCKBACK * selfMass, 0, nz * RAM_KNOCKBACK * selfMass)
					state.collidedThisTick = true
					state.bounceStunTicksRemaining = RAM_VICTIM_STUN
					continue
				end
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
				-- Skip only true phantoms: no overlap AND no approach. pen > 0 (geometric overlap, e.g. side-by-side parallel motion) still falls through so the separation push below resolves the interpenetration; whether it also BUMPS is decided later by the KartBumpMinClosing rub gate.
				if pen <= 0 and vRelN >= 0 then continue end
				local sepDist = math.min(pen, stats.MaxSeparationPush) * info.mass / (selfMass + info.mass)
				state.pendingSeparation = state.pendingSeparation + Vector3.new(nx * sepDist, 0, nz * sepDist)
				-- Skip impulse (but keep separation) during post-bounce stun. Prevents the relaxed gate from re-firing the bounce on persistent overlap (e.g. high-speed overshoot that the separation push hasn't fully resolved yet).
				if state.bounceStunTicksRemaining > 0 then continue end
				-- DriftMinSpeed gate filters weak approach jitter, but pen > 0 (actual overlap) overrides it.
				if pen <= 0 and -vRelN < stats.DriftMinSpeed then continue end
				-- RUB vs BUMP: a contact whose normal-direction closing speed is
				-- below KartBumpMinClosing is treated as a rub -- it already took
				-- the separation push above, so bail here before the rebound
				-- impulse (and before collidedThisTick is set, so it never
				-- reaches the apply block). This is what lets karts lean on each
				-- other and trade paint side-by-side without getting stopped or
				-- knocked off line; only real rams bump.
				if -vRelN < stats.KartBumpMinClosing then continue end
				-- Momentum-conserving elastic normal impulse. KartRestitution
				-- (kart-only; wall uses Restitution) sets how much closing speed
				-- bounces back vs. is absorbed. No BounceFloorSpeed floor and no
				-- velocity-zeroing: the rub gate above already routes low-closing
				-- contact to pure separation, so anything here is a real ram the
				-- elastic term separates cleanly, and the apply block adds j/mass
				-- straight to the velocity vector (tangential preserved).
				local invMassSum = 1 / selfMass + 1 / info.mass
				local jMax = stats.ImpulseMagnitudeCap * math.min(selfMass, info.mass)
				local j = math.clamp(-(1 + stats.KartRestitution) * vRelN / invMassSum, -jMax, jMax)
				state.pendingImpulse = state.pendingImpulse + Vector3.new(nx * j, 0, nz * j)
				state.collidedThisTick = true
				state.bounceStunTicksRemaining = math.max(state.bounceStunTicksRemaining, stats.KartBounceStunTicks)
			end
			if state.collidedThisTick then
				-- Apply the accumulated contact impulse STRAIGHT to velocity
				-- (Δv = impulse / mass). It changes only the component along the
				-- contact normal and leaves the tangential component intact, so
				-- you keep your speed in glancing / side-by-side contact and only
				-- get redirected by a real head-on or angled ram. Momentum is
				-- conserved across the pair: a rear-end PUNTS the kart ahead
				-- forward and bleeds the rammer (each kart's own integrator adds
				-- the matching impulse from its side). No velocity zeroing, no
				-- tangent scrub, no throttle/drift freeze, and drift is NOT
				-- cancelled -- a bump costs you line, not your momentum or slide.
				-- Pure separation-only rubs never set collidedThisTick, so they
				-- never reach here.
				local impulseMag = state.pendingImpulse.Magnitude
				if impulseMag > 1e-3 then
					local nx = state.pendingImpulse.X / impulseMag
					local nz = state.pendingImpulse.Z / impulseMag
					local preFwd = forwardFromYaw(state.velDirAngle)
					local vBeforeSpeed = state.velocity
					local vx = preFwd.X * state.velocity + state.pendingImpulse.X / stats.Mass
					local vz = preFwd.Z * state.velocity + state.pendingImpulse.Z / stats.Mass

					-- Mild arcade yaw twist on side clips (contact normal
					-- perpendicular to forward). Head-on hits don't spin
					-- (sideness ~ 0). Scaled by the impulse so a harder clip
					-- turns you more -- a heading nudge, not a spin-out.
					-- KartBounceYawSpinFactor is kart-only (wall uses
					-- BounceYawSpinFactor).
					local dvMag = impulseMag / stats.Mass
					local sideness = 1 - math.abs(fwdSelf.X * nx + fwdSelf.Z * nz)
					local spinSign = fwdSelf.X * nz - fwdSelf.Z * nx
					if spinSign > 0 then spinSign = 1
					elseif spinSign < 0 then spinSign = -1
					else spinSign = 0 end
					state.yaw = state.yaw + dvMag * sideness * (stats.KartBounceYawSpinFactor or 0) * spinSign

					local newSpeed = math.sqrt(vx * vx + vz * vz)
					if newSpeed > 1e-3 then
						state.velocity = newSpeed
						state.velDirAngle = math.atan2(vz, -vx)
					else
						state.velocity = 0
					end
					if workspace:GetAttribute("Kart_BounceLog") == true then
						print(string.format(
							"[KartBump] impulseMag=%7.1f dv=%6.1f sideness=%.2f vBefore=%6.1f vAfter=%6.1f  (Rk=%.2f stun=%d mass=%.1f)",
							impulseMag, dvMag, sideness, vBeforeSpeed, state.velocity,
							stats.KartRestitution, stats.KartBounceStunTicks, stats.Mass))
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
	-- Landing ends any active air-float modifiers (BalloonBoost / Jump) right
	-- away instead of lingering to their timers: the nose-down balloon tilt,
	-- cut gravity, air-control and air-camera all stop the instant we touch
	-- down. These fields are only set while airborne by those abilities
	-- (cameraFollowAir is shared with Jump, which also wants the camera back on
	-- landing), so clearing on the airborne->grounded edge is safe.
	if grounded and not prevGrounded then
		-- Jump trick is purely cosmetic -- NO landing boost. Just end the flip
		-- window so ChassisTilt settles upright the instant we touch down.
		state.jumpTrickUntil = nil
		state.gravityScale = nil
		state.gravityScaleUntil = nil
		state.airControl = nil
		state.airControlUntil = nil
		state.balloonTiltUntil = nil
		state.cameraFollowAirUntil = nil
	end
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
