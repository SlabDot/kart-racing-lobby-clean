--!strict
--@title: Steering
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Pure speed-and-state -> yaw rate. Tight at low speed, gentle near top
	(SteerCurveExp shapes the falloff). Drift and air multipliers are applied by the
	Integrator, not here.
]]

local Types = require(script.Parent.Parent.Types)
local KartConfigs = require(script.Parent.Parent.Config.KartConfigs)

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

function Steering.computeYawRate(state: Types.KartState, input: Types.Input, stats: KartConfigs.Stats, ignoreReverse: boolean?): number


	return state.steerSmoothed * Steering.yawRateMagAt(state.velocity, stats) * reverseSign
end

return Steering
