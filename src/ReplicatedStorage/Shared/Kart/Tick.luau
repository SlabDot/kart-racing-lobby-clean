--!strict
--@title: Tick
--@author: wharkk
--@date: 04/30/26
--[[@description:
	Per-tick orchestrator. Same function runs on server (authoritative)
	and on driver client (predictor); only the client writes the
	visible CFrame, so the two never fight over Workspace state.

	Order each tick:
	  1. Sample surface (raycast).
	  2. Boost panel rising-edge: only when actually touching the
	     ground. Going airborne clears lastBoostSurface so re-landing
	     on the same panel re-triggers. Boost is a max-rule on
	     boostMagnitude AND boostTimer, no instant velocity kick.
	  3. Drift state machine (Mario-Kart style):
	      - Rising edge of input.drift while grounded + |steer|>0 +
	        speed > DriftMinSpeed: kick verticalVel to DriftHopSpeed
	        and lock driftDir = sign(input.steer). driftCharge resets.
	      - While input.drift held + grounded + driftDir != 0 + speed
	        > DriftMinSpeed (hysteresis 0.8x): state.drift = true and
	        driftCharge accumulates per dt, weighted by how well the
	        live steer aligns with driftDir (inward = full rate,
	        outward = DriftChargeOutwardScale * rate). driftTier
	        latches at DriftTier{1,2,3}Charge thresholds.
	      - Falling edge of input.drift (release) OR any drift-end
	        condition (slow, off ground, stunned): if driftTier > 0,
	        fire a release boost via the boost max-rule sized from
	        DriftReleaseBoost{1,2,3}Magnitude/Duration. driftDir,
	        driftCharge, driftTier all reset.
	     When drift is false, velDirAngle exponentially eases toward
	     yaw with tau stats.DriftReleaseTau so motion direction realigns
	     with facing as grip returns rather than snapping.
	  4. Integrator: branches grounded vs airborne. Sets justLeftGround
	     flag for the air branch's ramp launch this same tick. Yaw
	     amplifies during drift; slip = yaw - velDirAngle is bounded
	     at DriftMaxSlipAngle.
	  5. Bookkeeping: clear wallHitFlag.
]]

local Types = require(script.Parent.Types)
local KartConfigs = require(script.Parent.KartConfigs)
local SurfaceFollow = require(script.Parent.SurfaceFollow)
local Integrator = require(script.Parent.Integrator)
local MathUtil = require(script.Parent.MathUtil)

local Tick = {}

function Tick.initialState(rootCFrame: CFrame, coins: number?): Types.KartState
	local _, yaw, _ = rootCFrame:ToOrientation()
	return {
		position = rootCFrame.Position,
		yaw = yaw,
		velDirAngle = yaw,
		velocity = 0,
		-- onGround starts FALSE so the first integrator tick's surface query
		-- decides reality. With onGround=true the stick-ground hack in the
		-- integrator (within 3 studs of resting Y, force grounded) snaps the
		-- kart down to ground level on tick 1 -- but if the kart was spawned
		-- in air (floating spawn part, no ground below), that incorrectly
		-- pins it instead of letting gravity take over.
		onGround = false,
		drift = false,
		driftDir = 0,
		driftCharge = 0,
		driftTier = 0,
		prevDriftInput = false,
		boostTimer = 0,
		boostMagnitude = 0,
		coins = coins or 0,
		surfaceName = nil,
		lastBoostSurface = nil,
		wallHitFlag = false,
		verticalVel = 0,
		airHorizontalVel = nil,
		justLeftGround = false,
		lastGroundNormal = Vector3.yAxis,
		rampTickCount = 0,
		lastGroundInstance = nil,
		pendingImpulse = Vector3.zero,
		pendingSeparation = Vector3.zero,
		collidedThisTick = false,
		bounceStunTicksRemaining = 0,
		sustainTimer = 0,
		sustainBonus = 0,
	}
end

function Tick.run(
	state: Types.KartState,
	input: Types.Input,
	world: Types.World,
	stats: KartConfigs.Stats
): ()
	local dt = stats.FixedDt

	local surface = SurfaceFollow.sample(state.position, state.yaw, state.velocity, state.velDirAngle, stats, world.rcParams)

	-- Boost panel rising-edge. Generic max-rule on boost magnitude / timer.
	if surface.onGround then
		if surface.boostHit
			and surface.instance ~= nil
			and surface.instance ~= state.lastBoostSurface
		then
			local mag = surface.boostPower
			local dur = surface.boostDuration
			if mag > 0 and dur > 0 then
				if mag > state.boostMagnitude then state.boostMagnitude = mag end
				if dur > state.boostTimer then state.boostTimer = dur end
			end
		end
		state.lastBoostSurface = surface.instance
	else
		state.lastBoostSurface = nil
	end

	-- ===== Mario-Kart drift state machine =====
	-- Edge detection vs last tick. prevDriftInput is updated at the end
	-- of this block so the integrator (and FX layers) see this tick's
	-- decision before the edge memory advances.
	local risingEdge = input.drift and not state.prevDriftInput
	local fallingEdge = not input.drift and state.prevDriftInput

	-- Rising edge: hop and arm. Steer at hop time is NOT required --
	-- the lock happens at the rising edge if steer is already non-zero,
	-- otherwise late-locks below on the first steer the player gives
	-- while still holding drift. Lets the player tap drift before
	-- committing to a direction, which is much more forgiving than
	-- requiring perfect simultaneous press.
	if risingEdge
		and surface.onGround
		and state.bounceStunTicksRemaining == 0
		and state.velocity > stats.DriftMinSpeed
	then
		state.driftCharge = 0
		state.driftTier = 0
		state.verticalVel = stats.DriftHopSpeed
		if math.abs(input.steer) > 0.1 then
			state.driftDir = if input.steer > 0 then 1 else -1
		else
			-- Armed but not locked. The late-lock branch below will set
			-- driftDir on the first non-zero steer that arrives while
			-- drift is still held. Until then the kart hops and arcs
			-- naturally with no drift yaw amp.
			state.driftDir = 0
		end
		-- Force this tick through the airborne branch so the hop's
		-- verticalVel survives -- the grounded branch unconditionally
		-- writes verticalVel = 0 at end of step, which would eat the hop
		-- if we stayed grounded. The integrator's stick-ground logic
		-- (verticalVel < 5 forces re-ground) won't fire because
		-- DriftHopSpeed is set above 5.
		surface.onGround = false
	end

	-- Live re-lock while drift is held. Three cases:
	--   1. Armed but not locked yet (driftDir == 0): first non-zero
	--      steer commits the direction.
	--   2. Locked but the player held the opposite key: flip driftDir
	--      so the kart can S-curve left -> right without releasing
	--      and re-hopping. driftCharge is preserved across the flip;
	--      losing charge for a direction swap would punish exactly
	--      the maneuver this enables. (MK is stricter here -- this is
	--      intentionally more forgiving.)
	-- Both gated on drift still held (prevDriftInput true so we're
	-- past the rising edge) and no stun.
	if input.drift
		and state.prevDriftInput
		and math.abs(input.steer) > 0.1
		and state.bounceStunTicksRemaining == 0
	then
		local steerSign = if input.steer > 0 then 1 else -1
		if state.driftDir == 0 or state.driftDir ~= steerSign then
			state.driftDir = steerSign
		end
	end

	-- Powerslide-active gate. driftDir != 0 means "armed". The hop puts
	-- the kart briefly airborne (verticalVel > 5 clears stick-ground), so
	-- state.drift stays false during the hop air; the arming persists
	-- and powerslide kicks back on when the kart lands. Hysteresis on
	-- the speed bound prevents flickering near DriftMinSpeed.
	local stunned = state.bounceStunTicksRemaining ~= 0
	local powerslideActive = false
	if input.drift
		and state.driftDir ~= 0
		and surface.onGround
		and not stunned
	then
		local speedGate = if state.drift then stats.DriftMinSpeed * 0.8 else stats.DriftMinSpeed
		powerslideActive = state.velocity > speedGate
	end
	state.drift = powerslideActive

	-- Charge accumulation. Weight = how well live steer aligns with
	-- the locked driftDir. Aligned (or neutral) earns full rate; opposed
	-- earns the outward-scale rate so straightening the line still
	-- contributes a little but not as much. Only accumulates while
	-- powerslide is active -- hop airtime doesn't earn charge.
	if state.drift then
		local alignment
		if math.abs(input.steer) < 0.1 then
			alignment = 1.0  -- neutral steer still earns charge (auto-arc)
		elseif input.steer * state.driftDir > 0 then
			alignment = 1.0  -- inward
		else
			alignment = stats.DriftChargeOutwardScale  -- outward
		end
		state.driftCharge = state.driftCharge + stats.DriftChargeRate * alignment * dt
		-- Latch tier from charge thresholds.
		if state.driftCharge >= stats.DriftTier3Charge then
			state.driftTier = 3
		elseif state.driftCharge >= stats.DriftTier2Charge then
			state.driftTier = 2
		elseif state.driftCharge >= stats.DriftTier1Charge then
			state.driftTier = 1
		else
			state.driftTier = 0
		end
	end

	-- End-of-drift detection. Conditions that DISARM (clear driftDir):
	--   - input.drift released (falling edge)
	--   - bounce-stunned by a kart impact
	--   - grounded again but speed dropped below the soft floor
	-- Airborne alone does NOT disarm; the hop deliberately makes the
	-- kart airborne for a few frames, and the player can also tap drift
	-- across a small bump and expect the slide to resume on landing.
	-- Award the release boost via the existing max-rule on
	-- boostMagnitude / boostTimer so it composes cleanly with panel
	-- boost / sustain.
	-- More forgiving than 0.5x: only disarm if the kart has actually
	-- stopped rolling (< 25% of DriftMinSpeed). Lets the player ride
	-- the slide through tight slow corners without losing the lock.
	local groundedTooSlow = surface.onGround
		and state.velocity < stats.DriftMinSpeed * 0.25
	local hadDriftDir = state.driftDir ~= 0
	local driftEnded = hadDriftDir and (fallingEdge or stunned or groundedTooSlow)
	if driftEnded then
		-- Only the clean release path (falling edge of input.drift)
		-- earns the boost. Stun-driven cancel (bumped by another kart
		-- or hit a wall hard) loses the charge -- matches MK behavior
		-- where you have to commit to the full slide-then-release.
		local awardBoost = fallingEdge and not stunned
		local mag, dur = 0, 0
		if awardBoost then
			if state.driftTier == 1 then
				mag, dur = stats.DriftReleaseBoost1Magnitude, stats.DriftReleaseBoost1Duration
			elseif state.driftTier == 2 then
				mag, dur = stats.DriftReleaseBoost2Magnitude, stats.DriftReleaseBoost2Duration
			elseif state.driftTier == 3 then
				mag, dur = stats.DriftReleaseBoost3Magnitude, stats.DriftReleaseBoost3Duration
			end
		end
		if mag > 0 and dur > 0 then
			if mag > state.boostMagnitude then state.boostMagnitude = mag end
			if dur > state.boostTimer then state.boostTimer = dur end
		end
		state.driftDir = 0
		state.driftCharge = 0
		state.driftTier = 0
	end

	state.prevDriftInput = input.drift
	-- Skip the velDirAngle->yaw ease while bounce-stunned or while moving backward of yaw post-bounce. cos(yaw - velDirAngle) < 0 means motion is more than 90deg off forward. Without this gate the impulse-set direction collapses back to yaw before the player has time to decelerate it, making the bounce feel like a brief deflection instead of a real reverse.
	if not state.drift and state.bounceStunTicksRemaining == 0 then
		local skipEase = state.velocity > 1e-3 and math.cos(state.yaw - state.velDirAngle) < 0
		if not skipEase then
			local arc = MathUtil.shortestArcDelta(state.yaw, state.velDirAngle)
			local alpha = 1 - math.exp(-stats.FixedDt / stats.DriftReleaseTau)
			state.velDirAngle = state.velDirAngle + arc * alpha
		end
	end

	Integrator.step(state, input, surface, stats, dt, world)
end

return Tick
