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
	  3. Drift state update: input.drift held + grounded + above
	     DriftMinSpeed -> state.drift = true. Otherwise false. When
	     drift is false, velDirAngle exponentially eases toward yaw
	     with tau stats.DriftReleaseTau so motion direction realigns
	     with facing as grip returns rather than snapping.
	  4. Integrator: branches grounded vs airborne. Sets justLeftGround
	     flag for the air branch's ramp launch this same tick. Yaw
	     amplifies during drift; slip = yaw - velDirAngle is bounded
	     at DriftMaxSlipAngle.
	  5. Bookkeeping: clear wallHitFlag.
]]

local Types = require(script.Parent.Types)
local KartConfigs = require(script.Parent.KartConfigs)
local SurfaceQuery = require(script.Parent.SurfaceQuery)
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
		onGround = true,
		drift = false,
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
		groundYBias = 0,
		pendingImpulse = Vector3.zero,
		pendingSeparation = Vector3.zero,
		collidedThisTick = false,
		bounceStunTicksRemaining = 0,
		sustainTimer = 0,
		sustainBonus = 0,
	}
end

function Tick.toSnapshot(
	state: Types.KartState,
	tickNum: number,
	appliedClientTick: number,
	stalled: boolean,
	stallCount: number,
	clientLagOffset: number,
	kartId: string,
	appliedSteer: number
): Types.Snapshot
	return {
		tick = tickNum,
		kartId = kartId,
		position = state.position,
		yaw = state.yaw,
		velDirAngle = state.velDirAngle,
		velocity = state.velocity,
		drift = state.drift,
		boostRemaining = state.boostTimer,
		coins = state.coins,
		surfaceName = state.surfaceName,
		onGround = state.onGround,
		verticalVel = state.verticalVel,
		airHorizontalVel = state.airHorizontalVel,
		steer = appliedSteer,
		lastGroundNormal = state.lastGroundNormal,
		appliedClientTick = appliedClientTick,
		stalled = stalled,
		stallCount = stallCount,
		clientLagOffset = clientLagOffset,
		collidedThisTick = state.collidedThisTick,
		sustainTimer = state.sustainTimer,
		sustainBonus = state.sustainBonus,
	}
end

function Tick.run(
	state: Types.KartState,
	input: Types.Input,
	world: Types.World,
	stats: KartConfigs.Stats
): ()
	local dt = stats.FixedDt

	local surface = SurfaceQuery.sample(state.position, state.yaw, state.velocity, state.velDirAngle, stats, world.rcParams)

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

	-- Drift gating: continuous, no edge detection. Below DriftMinSpeed, off
	-- the ground, bounce-stunned after a kart impact, or with the input released,
	-- drift is false. Forward velocity (>0) only -- no reverse drift.
	if input.drift and surface.onGround and state.bounceStunTicksRemaining == 0 then
		if state.drift then
			state.drift = state.velocity > stats.DriftMinSpeed * 0.8
		else
			state.drift = state.velocity > stats.DriftMinSpeed
		end
	else
		state.drift = false
	end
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
