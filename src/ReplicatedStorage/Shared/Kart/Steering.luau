--!strict
--@title: Steering
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Pure speed-and-state -> yaw rate function.

	Yaw rate is tight at low speed, gentle near top; SteerCurveExp in
	stats controls how fast the falloff happens. Drift amplification
	is applied by the Integrator (multiplies this base rate by
	DriftYawMultiplier when state.drift is true). Air physics uses
	stats.AirYawRateMultiplier directly in the airborne branch.
]]

local Types = require(script.Parent.Types)
local KartConfigs = require(script.Parent.KartConfigs)

local Steering = {}

local function clamp01(x: number): number
	if x < 0 then return 0 end
	if x > 1 then return 1 end
	return x
end

function Steering.yawRateMagAt(speed: number, stats: KartConfigs.Stats): number
	local absSpeed = math.abs(speed)
	local t = clamp01(absSpeed / stats.BaseTopSpeed)
	local k = t ^ stats.SteerCurveExp
	local base = stats.LowSpeedYawRate + (stats.HighSpeedYawRate - stats.LowSpeedYawRate) * k
	local rampGate = clamp01(absSpeed / stats.YawRateRampSpeed)
	return base * rampGate
end

function Steering.computeYawRate(state: Types.KartState, input: Types.Input, stats: KartConfigs.Stats): number
	local reverseSign = if state.velocity < -0.01 then -1 else 1
	-- Use the eased steer (ramped toward the raw key in the integrator) so the
	-- yaw builds in over a beat instead of snapping the instant A/D is pressed.
	return state.steerSmoothed * Steering.yawRateMagAt(state.velocity, stats) * reverseSign
end

return Steering
