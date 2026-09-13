--!strict
--!native
--@title: Tick
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Per-tick orchestrator, run identically on server (authoritative) and driver
	client (predictor); only the client writes the visible CFrame. Order each tick:
	sample surface -> boost-panel rising edge -> drift state machine -> Integrator
	-> rev/burnout bookkeeping.
]]

local Types = require(script.Parent.Parent.Types)
local KartConfigs = require(script.Parent.Parent.Config.KartConfigs)
local SurfaceFollow = require(script.Parent.Surface.SurfaceFollow)
local Integrator = require(script.Parent.Step.Integrator)
local Slipstream = require(script.Parent.Step.Slipstream)
local MathUtil = require(script.Parent.Parent.Util.MathUtil)
local LiveAttr = require(script.Parent.Parent.Util.LiveAttr)
local DriftTune = require(script.Parent.Parent.Config.DriftTune)
local SimViz = require(script.Parent.Wall.SimViz)

local Tick = {}

-- Below this speed (studs/s) the kart counts as "stopped" for the rev/burnout.
local REV_SPEED_THRESHOLD = 3.0
-- Rev wind-up rate (per second): revCharge reaches full in ~1/this seconds.
local REV_CHARGE_RATE = 0.7
-- Launch nitro on releasing a charged burnout into the throttle: boost magnitude =
-- LAUNCH_BOOST_MAX * revCharge held for LAUNCH_BOOST_DURATION, gated by
-- LAUNCH_MIN_CHARGE so a tiny tap doesn't launch.
local LAUNCH_BOOST_MAX = 32
local LAUNCH_BOOST_DURATION = 1.3
local LAUNCH_MIN_CHARGE = 0.25
-- Instant speed (studs/s) injected on a full-charge launch (scaled by revCharge) --
-- the actual leap off the line, since the boost only lifts the cap.
local LAUNCH_KICK_SPEED = 78

function Tick.initialState(rootCFrame: CFrame, coins: number?): Types.KartState
	local _, yaw, _ = rootCFrame:ToOrientation()
	return {
		position = rootCFrame.Position,
		yaw = yaw,
		velDirAngle = yaw,
		velocity = 0,
		-- onGround starts FALSE so the first tick's surface query decides reality.
		-- With true, the integrator's stick-ground (force grounded within 3 studs of
		-- resting Y) would pin a kart spawned in mid-air instead of letting it fall.
		onGround = false,
		drift = false,
		driftDir = 0,
		driftYawDir = 0,
		driftCharge = 0,
		driftTier = 0,
		prevDriftInput = false,
		driftFlipTicks = 0,
		driftExitTicks = 0,
		driftChainLinks = 0,
		driftChainTimer = 0,
		driftBoostHeld = 0,
		boostTimer = 0,
		boostMagnitude = 0,
		boostRamp = 1,
		boostCapOnly = false,
		boostActive = false,
		boostAttack = 0,
		boostRampMag = 0,
		boostFloor = 0,
		coins = coins or 0,
		surfaceName = nil,
		lastBoostSurface = nil,
		boostPads = false,
		driftLocked = false,
		padBoostFlag = false,
		wallHitFlag = false,
		wallBounceCooldown = 0,
		steerSmoothed = 0,
		revActive = false,
		revCharge = 0,
		verticalVel = 0,
		airHorizontalVel = nil,
		justLeftGround = false,
		jumpArc = false,
		jumpHangScale = 1,
		rampSurface = nil,
		rampSurfaceTick = nil,
		lastGroundNormal = Vector3.yAxis,
		rampTickCount = 0,
		lastGroundInstance = nil,
		pendingImpulse = Vector3.zero,
		pendingSeparation = Vector3.zero,
		collidedThisTick = false,
		bounceStunTicksRemaining = 0,
		sustainTimer = 0,
		sustainBonus = 0,
		surfaceSpeedMult = 1,
		catchupBonus = 0,
		catchupAccel = 0,
		draftCharge = 0,
		draftBonus = 0,
		draftPeak = 0,
		draftActive = false,
		draftGrace = 0,
		brakesCut = false,
		-- Sim-suspension state seeded at the spawn pose so the spring starts at rest.
		-- Re-seeded on teleport/unstuck via OwnKartView.rebootstrapFromBody.
		simSusp = true,
		wallV2 = false,
		chassisY = rootCFrame.Position.Y,
		chassisYVel = 0,
		chassisPitch = 0,
		chassisPitchVel = 0,
		chassisRoll = 0,
		chassisRollVel = 0,
		smoothNormal = Vector3.yAxis,
		wheelY = { rootCFrame.Position.Y, rootCFrame.Position.Y, rootCFrame.Position.Y, rootCFrame.Position.Y },
		wheelGroundSmooth = { rootCFrame.Position.Y, rootCFrame.Position.Y, rootCFrame.Position.Y, rootCFrame.Position.Y },
		wheelHoldTicks = { 0, 0, 0, 0 },
		rampSlopeTicks = 0,
		landingRegripTicks = 0,
		wallRideActive = false,
		wallRideNormal = nil,
		wallRideGrace = 0,
		-- FALSE for anyone who doesn't run the sim. A spectator view builds a state through here and
		-- then only ever fills it from the wire, so this must describe "nothing has smoothed my tilt
		-- yet" rather than inheriting the sim's default. Tick.run raises it each tick for a real sim.
		tiltPreSmoothed = false,
	}
end

-- THE sim-suspension master flag. Default ON (the hard-snap path teleports Y on every step/seam);
-- set the attribute false to A/B the legacy snap. Exposed rather than re-read at each call site: the
-- render side decides whether to run its OWN vertical filter from this answer, and a default that
-- disagreed with the sim's would double-filter every grounded remote kart.
function Tick.simSuspEnabled(): boolean
	return LiveAttr.bool("Kart_SimSusp", true)
end

function Tick.run(
	state: Types.KartState,
	input: Types.Input,
	world: Types.World,
	stats: KartConfigs.Stats
): ()
	local dt = stats.FixedDt

	-- Expose the live input on state so abilities whose Apply runs outside the
	-- tick loop (directional Jump) can read the held keys.
	state.input = input

	-- Read ONCE per tick and stashed so the sampler and the integrator's vertical branch see one
	-- consistent value.
	local simSusp = Tick.simSuspEnabled()
	state.simSusp = simSusp
	-- Is lastGroundNormal handed to the render layer already SMOOTH? Only under sim-suspension, where
	-- GroundedStep synthesises it from the chassis spring; the legacy branch writes the raw per-tick
	-- plane fit. ChassisTilt picks its tilt tau off this, and it must NOT be inferred from simSusp:
	-- a remote kart's state carries simSusp = true from initialState and never runs this function, so
	-- inferring it gave every other player's kart a 25ms filter over a 30Hz raw normal — a staircase.
	state.tiltPreSmoothed = simSusp
	-- Solver viz draws only for the local own kart; bots (server sim) stay silent.
	SimViz.setActive(state.debugOwn == true)
	-- v2 KART-vs-kart ram response (WallBounce no longer reads this — walls have one
	-- unified path). Default ON like Kart_SimSusp so a lost place attribute can't
	-- silently change contact feel.
	state.wallV2 = LiveAttr.bool("Kart_WallV2", true)
	-- On: a held push to the other side flips the drift mid-slide. Off = Mario Kart's locked side.
	local driftFlip = LiveAttr.bool("Kart_DriftFlip", true)

	-- Hitbox scale (GiantMode/MiniMode) so the ground-contact test rests the kart at
	-- the right height; without it a scaled kart can't re-ground after going airborne.
	local sizeScale = state.hitboxScale or 1
	local surface = if simSusp
		then SurfaceFollow.sampleSuspension(state.position, state.yaw, state.velocity, state.velDirAngle, stats, world.rcParams, state.wheelY, state.wheelHoldTicks, sizeScale, state.lastGroundNormal, stats.SimRideUpObstacles)
		else SurfaceFollow.sample(state.position, state.yaw, state.velocity, state.velDirAngle, stats, world.rcParams, sizeScale)

	-- Boost panel rising-edge. Generic max-rule on boost magnitude / timer. state.boostPads is the
	-- ranked gate: every match sharing an arena drives the same pads, and only a ranked one is paid.
	if surface.onGround then
		if state.boostPads
			and surface.boostHit
			and surface.instance ~= nil
			and surface.instance ~= state.lastBoostSurface
		then
			local mag = surface.boostPower
			local dur = surface.boostDuration
			if mag > 0 and dur > 0 then
				if mag > state.boostMagnitude then
					state.boostMagnitude = mag
					state.boostCapOnly = false -- a panel is a shove, not just a ceiling
				end
				if dur > state.boostTimer then state.boostTimer = dur end
				state.padBoostFlag = true
			end
		end
		state.lastBoostSurface = surface.instance
	else
		state.lastBoostSurface = nil
	end

	-- Mario-Kart drift state machine. Edge detection vs last tick; prevDriftInput is
	-- updated at the end of this block so consumers see this tick's decision first.
	-- A LOCKED kart reads as never pressing it, which is the one place to hold the whole machine:
	-- nothing arms, nothing charges, and no release boost can be owed on the tick it unlocks.
	local driftHeld = input.drift and not state.driftLocked
	local risingEdge = driftHeld and not state.prevDriftInput
	local fallingEdge = not driftHeld and state.prevDriftInput

	-- Rising edge: arm. Steer isn't required now — driftDir locks here if steer is
	-- non-zero, else late-locks below on the first steer while drift is held, so the
	-- player can tap drift before committing to a direction.
	if risingEdge
		and surface.onGround
		and state.bounceStunTicksRemaining == 0
		and math.abs(state.velocity) > DriftTune.num(stats, "DriftMinSpeed")
	then
		state.driftCharge = 0
		state.driftTier = 0
		-- No hop: the kart breaks straight into a grounded slide, so powerslide
		-- activates this tick.
		if math.abs(input.steer) > 0.1 then
			state.driftDir = if input.steer > 0 then 1 else -1
		else
			state.driftDir = 0 -- armed; late-lock below on the first steer
		end
	end

	-- Live re-lock while drift is held: an unlocked drift (driftDir == 0) commits on
	-- the first non-zero steer. A locked drift flips on the opposite key (S-curve without
	-- re-committing) only when driftFlip is on; with it off the direction is fixed for
	-- the whole slide. Late-lock always runs; only the flip is toggle-gated.
	-- Gated on drift still held (past the rising edge) and no stun.
	if driftHeld
		and state.prevDriftInput
		and math.abs(input.steer) > 0.1
		and state.bounceStunTicksRemaining == 0
	then
		local steerSign = if input.steer > 0 then 1 else -1
		if state.driftDir == 0 then
			state.driftDir = steerSign
			state.driftFlipTicks = 0
		elseif driftFlip and state.driftDir ~= steerSign then
			-- Analog steer passes THROUGH the opposite sign whenever the thumb unwinds out
			-- of a turn, so the bare sign test flipped a locked slide on a wobble and threw
			-- the kart across the corner. Keyboard steer is ±1 and never sees it, which is
			-- why this only ever felt broken on a phone. A flip is now a held, committed push.
			if math.abs(input.steer) >= DriftTune.num(stats, "DriftFlipSteerThreshold") then
				state.driftFlipTicks += 1
				if state.driftFlipTicks * stats.FixedDt >= DriftTune.num(stats, "DriftFlipHoldTime") then
					state.driftDir = steerSign
					state.driftFlipTicks = 0
				end
			else
				-- DECAYS, never resets: a thumb pushing into a flip rides the threshold rather than
				-- sitting past it, and zeroing here made one jittery frame cost the whole hold.
				state.driftFlipTicks = math.max(state.driftFlipTicks - 1, 0)
			end
		else
			state.driftFlipTicks = 0
		end
	else
		state.driftFlipTicks = 0
	end

	-- Powerslide-active gate (driftDir != 0 = armed). Arming persists through brief
	-- airtime and powerslide resumes on landing. Hysteresis on the speed bound
	-- prevents flickering near DriftMinSpeed.
	local stunned = state.bounceStunTicksRemaining ~= 0
	local powerslideActive = false
	if driftHeld
		and state.driftDir ~= 0
		and surface.onGround
		and not stunned
	then
		local speedGate = if state.drift then DriftTune.num(stats, "DriftMinSpeed") * 0.8 else DriftTune.num(stats, "DriftMinSpeed")
		powerslideActive = math.abs(state.velocity) > speedGate
	end
	state.drift = powerslideActive

	-- A reverse slide is a turning aid only: no charge, so it can never pay out a
	-- release boost that would fire while the kart points the wrong way.
	if state.drift and state.velocity > 0 then
		-- Continuous in the steer axis rather than a 3-way step: a touch stick almost never
		-- sits exactly neutral, and the step dropped a hair of counter-steer straight to the
		-- outward rate, so a phone player charged far slower than the same line on keyboard.
		-- Neutral and anything inward still earn full rate; ±1 keyboard steer is unchanged.
		local aligned = input.steer * state.driftDir
		local alignment = if aligned >= 0
			then 1.0
			else 1.0 + aligned * (1.0 - DriftTune.num(stats, "DriftChargeOutwardScale"))
		state.driftCharge = state.driftCharge + DriftTune.num(stats, "DriftChargeRate") * alignment * dt
		-- Latch tier from charge thresholds.
		if state.driftCharge >= DriftTune.num(stats, "DriftTier4Charge") then
			state.driftTier = 4
		elseif state.driftCharge >= DriftTune.num(stats, "DriftTier3Charge") then
			state.driftTier = 3
		elseif state.driftCharge >= DriftTune.num(stats, "DriftTier2Charge") then
			state.driftTier = 2
		elseif state.driftCharge >= DriftTune.num(stats, "DriftTier1Charge") then
			state.driftTier = 1
		else
			state.driftTier = 0
		end
	end

	-- Arm the pivot exit while a reverse slide is live, and for a beat after it ends: inside the
	-- window the throttle drags the kart back through zero hard (GroundedStep) instead of braking
	-- at the ordinary rate, which parked the player at a standstill for most of a second. The kart
	-- still crosses zero under its own accel -- handing the speed over as a signed flip read as a
	-- teleport forwards.
	if state.velocity < 0 and (state.drift or (fallingEdge and state.driftDir ~= 0)) then
		state.revPivotUntil = os.clock() + DriftTune.num(stats, "ReversePivotExitTime")
	end

	-- End-of-drift detection. Disarm (clear driftDir) on: drift released (falling
	-- edge), bounce-stun, or grounded-but-too-slow. Airborne alone does NOT disarm,
	-- so the player can tap drift across a bump and resume on landing. The slow gate
	-- is < 25% of DriftMinSpeed so the slide survives tight slow corners. Release
	-- boost is awarded via the boost max-rule so it composes with panel/sustain.
	local groundedTooSlow = surface.onGround
		and math.abs(state.velocity) < DriftTune.num(stats, "DriftMinSpeed") * 0.25
	local hadDriftDir = state.driftDir ~= 0
	local driftEnded = hadDriftDir and (fallingEdge or stunned or groundedTooSlow)
	if driftEnded then
		-- Only a clean release (falling edge) earns the boost; a stun-driven cancel
		-- loses the charge.
		local awardBoost = fallingEdge and not stunned
		local tierAtRelease = state.driftTier
		local mag, dur = 0, 0
		if awardBoost then
			if state.driftTier == 1 then
				mag, dur = DriftTune.num(stats, "DriftReleaseBoost1Magnitude"), DriftTune.num(stats, "DriftReleaseBoost1Duration")
			elseif state.driftTier == 2 then
				mag, dur = DriftTune.num(stats, "DriftReleaseBoost2Magnitude"), DriftTune.num(stats, "DriftReleaseBoost2Duration")
			elseif state.driftTier == 3 then
				mag, dur = DriftTune.num(stats, "DriftReleaseBoost3Magnitude"), DriftTune.num(stats, "DriftReleaseBoost3Duration")
			elseif state.driftTier == 4 then
				mag, dur = DriftTune.num(stats, "DriftReleaseBoost4Magnitude"), DriftTune.num(stats, "DriftReleaseBoost4Duration")
			end
		end
		-- Chain BEFORE the max-rule, because the max-rule is exactly what swallowed a chain: a second
		-- tier-2 release on top of a live tier-2 is not a bigger magnitude, so it changed nothing but
		-- the timer and every corner after the first paid nothing. The bonus is what makes the run of
		-- corners worth more than the best corner in it.
		if mag > 0 and tierAtRelease >= DriftTune.num(stats, "DriftChainMinTier") then
			local links = if state.driftChainTimer > 0
				then math.min(state.driftChainLinks + 1, DriftTune.num(stats, "DriftChainMaxLinks"))
				else 0
			state.driftChainLinks = links
			state.driftChainTimer = DriftTune.num(stats, "DriftChainWindow")
			mag = mag + DriftTune.num(stats, "DriftChainBonusPerLink") * links
		end
		if mag > 0 and dur > 0 then
			-- What the SLIDE was already carrying on the cap, surrendered this frame because
			-- state.drift just went false. It becomes the floor under the eased boost: easing in from
			-- zero dropped the cap below the kart's own speed for a fifth of a second, and the
			-- overspeed decay then BRAKED the player at 50 studs/s^2 on their corner exit before the
			-- boost arrived. A release must never be slower than the drift it came out of.
			local carried = DriftTune.num(stats, "DriftTopSpeedBonus")
				+ DriftTune.num(stats, "DriftTopSpeedBonusPerTier") * tierAtRelease
			if mag > state.boostMagnitude then
				-- Ease the new cap in rather than snapping it on. The ramp starts at whatever
				-- fraction preserves the boost already live, so chaining drifts (or releasing
				-- on top of a nitro) never dips -- it only climbs slower to a higher ceiling.
				local live = state.boostMagnitude * (state.boostRamp or 1)
				state.boostMagnitude = mag
				state.boostAttack = DriftTune.num(stats, "DriftReleaseBoostAttack") or 0
				state.boostRamp = if state.boostAttack > 0 then math.clamp(live / mag, 0, 1) else 1
				state.boostRampMag = mag
				state.boostFloor = carried
				-- CAP ONLY. This is the whole point of a drift release now: it raises the ceiling and
				-- leaves the throttle curve alone, so the kart climbs to the new top speed on its own
				-- accel. Set here rather than inferred, because the owner of boostMagnitude is who
				-- decides -- every other writer clears it (nitro, panels, the rev launch).
				state.boostCapOnly = true
			end
			-- The timer may be topped up only as far as the hold budget still allows. Without this the
			-- max-rule refreshed it to a full duration on every release, and since a tier costs less
			-- sliding than it pays boosting, drift-tap-drift-tap held the timer above zero forever --
			-- the boost stopped being an event and became a speed setting. Magnitude is untouched, so
			-- a chain still climbs; it just cannot outlast DriftBoostMaxHold.
			local holdLeft = math.max(0, DriftTune.num(stats, "DriftBoostMaxHold") - state.driftBoostHeld)
			local grant = math.min(dur, holdLeft)
			if grant > state.boostTimer then state.boostTimer = grant end
		end
		state.driftDir = 0
		state.driftCharge = 0
		state.driftTier = 0
		state.driftExitTicks = math.max(1, math.round(DriftTune.num(stats, "DriftExitAlignTime") / stats.FixedDt))
	end

	-- Placed after the end-of-drift block so driftDir is final for the tick: a drift that ENDED snaps
	-- to zero (the exit owns its own realign), and only a live flip eases.
	local flipEase = DriftTune.num(stats, "DriftFlipEaseTime")
	if state.driftDir == 0 or flipEase <= 0 then
		state.driftYawDir = state.driftDir
	else
		state.driftYawDir = state.driftYawDir
			+ (state.driftDir - state.driftYawDir) * (1 - math.exp(-dt / flipEase))
	end

	state.prevDriftInput = driftHeld
	-- The chain window measures the GAP BETWEEN corners, so it is frozen while a slide is armed: a
	-- long hairpin is the chain, not a break in it. Decaying through the drift meant a corner that
	-- took longer than the window to charge could never be a link, which punishes exactly the corners
	-- the tiers were widened for.
	if state.boostCapOnly and state.boostTimer > 0 then
		state.driftBoostHeld = state.driftBoostHeld + dt
	end
	if state.driftChainTimer > 0 and state.driftDir == 0 then
		state.driftChainTimer = math.max(0, state.driftChainTimer - dt)
		if state.driftChainTimer == 0 then
			state.driftChainLinks = 0
		end
	end
	if state.landingRegripTicks > 0 then
		state.landingRegripTicks -= 1
	end
	-- velDirAngle->yaw ease: motion follows facing. Paused only during bounce stun so a
	-- wall rebound reads as a knockback for that beat, then steering owns the motion again.
	-- (The old extra cos(yaw-velDir)<0 skip kept the mirrored post-bounce direction pinned
	-- until the glide fully decayed — steer turned the nose but the kart kept sliding away.)
	-- The regrip window overrides the drift gate: a drift held through a jump stays armed, and
	-- would otherwise resume on the touchdown tick with velDirAngle still on the FLIGHT heading
	-- — sliding off misaligned until the slip cap's instant snap corrects it (the landing lurch).
	if (not state.drift or state.landingRegripTicks > 0) and state.bounceStunTicksRemaining == 0 then
		local arc = MathUtil.shortestArcDelta(state.yaw, state.velDirAngle)
		-- bias is the share the BODY takes (yaw rotating onto the travel line); the rest
		-- bends the motion onto the nose. Defaults to 0 -- players read the nose as "where
		-- I am going", so a body-heavy exit gets reported as the boost firing off at random.
		-- DriftExitTau, not bias, is what softens the landing.
		local exiting = state.driftExitTicks > 0
		local tau = if exiting then DriftTune.num(stats, "DriftExitTau") else DriftTune.num(stats, "DriftReleaseTau")
		local bias = if exiting
			then math.clamp(LiveAttr.num("Kart_DriftExitBias", stats.DriftExitAlignBias), 0, 1)
			else 0
		local alpha = 1 - math.exp(-stats.FixedDt / tau)
		state.velDirAngle = state.velDirAngle + arc * alpha * (1 - bias)
		if bias > 0 then
			state.yaw = state.yaw - arc * alpha * bias
		end
	end
	if state.driftExitTicks > 0 then
		state.driftExitTicks -= 1
	end

	Slipstream.step(state, stats, world, dt)
	Integrator.step(state, input, surface, stats, dt, world)

	-- Rev / burnout: stopped on the ground while holding the brake AND a "go" input
	-- (throttle or drift) -- the brake (priority over throttle) keeps you planted
	-- while the gas revs. Cosmetic only (ChassisTilt rear-sway, rev sound). Computed
	-- after the step so velocity/onGround are final.
	local prevRev = state.revActive
	state.revActive = state.onGround
		and math.abs(state.velocity) < REV_SPEED_THRESHOLD
		and input.slow
		and (input.throttle or input.drift)
		and state.bounceStunTicksRemaining == 0

	-- Wind-up + launch nitro: revCharge ramps 0->1 while holding the burnout; on
	-- release (let off the brake while still on the gas) a rocket-start boost fires
	-- scaled by charge, via the shared boost channel (surges speed + lights
	-- NitroFlames). Charge caps, so over-revving doesn't punish.
	if state.revActive then
		state.revCharge = math.min(1, state.revCharge + REV_CHARGE_RATE * dt)
	else
		if prevRev
			and input.throttle
			and state.bounceStunTicksRemaining == 0
			and state.revCharge > LAUNCH_MIN_CHARGE
		then
			-- Instant velocity kick (forward along yaw, scaled by charge) so you leap
			-- off the line -- the boost channel only raises the cap, no felt burst
			-- from a standstill.
			local kick = LAUNCH_KICK_SPEED * state.revCharge
			if kick > math.abs(state.velocity) then
				state.velocity = kick
				state.velDirAngle = state.yaw
			end
			-- Plus the boost cap + NitroFlames so you keep surging past the kick.
			local mag = LAUNCH_BOOST_MAX * state.revCharge
			if mag > state.boostMagnitude then
				state.boostMagnitude = mag
				state.boostCapOnly = false
			end
			if LAUNCH_BOOST_DURATION > state.boostTimer then state.boostTimer = LAUNCH_BOOST_DURATION end
		end
		state.revCharge = 0
	end
end

return Tick
