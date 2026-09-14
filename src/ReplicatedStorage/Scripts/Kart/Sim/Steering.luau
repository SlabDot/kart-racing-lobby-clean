--!strict
--!native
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
local LiveAttr = require(script.Parent.Parent.Util.LiveAttr)

-- Over every kart's authored yaw rates, bots included; Kart_SteerRateMul tunes it live.
local STEER_RATE_MUL = 1.25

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
	return base * rampGate * LiveAttr.num("Kart_SteerRateMul", STEER_RATE_MUL)
end

function Steering.computeYawRate(state: Types.KartState, input: Types.Input, stats: KartConfigs.Stats, ignoreReverse: boolean?): number
	-- Reverse-steer inversion (turning the wheel backward swings the tail the other
	-- way) is a GROUND concept. In the AIR there's no reverse, so the airborne caller
	-- passes ignoreReverse=true to keep A/D intuitive — else a balloon/jump taken while
	-- reversing flies with swapped steering (state.velocity stays negative the whole float).
	local reverseSign = if (not ignoreReverse) and state.velocity < -0.01 then -1 else 1
	-- Use the eased steer (ramped toward the raw key in the integrator) so the
	-- yaw builds in over a beat instead of snapping the instant A/D is pressed.
	return state.steerSmoothed * Steering.yawRateMagAt(state.velocity, stats) * reverseSign
end

return Steering
