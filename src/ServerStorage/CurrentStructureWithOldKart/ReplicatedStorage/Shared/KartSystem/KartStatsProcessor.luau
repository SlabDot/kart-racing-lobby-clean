--@title: kart_stats_processor
--@author: wharkk
--@date: 04/20/26
--[[@description:
	Normalizes raw kart stats into 0..1 ratios for UI bars. Each kart's
	bars are relative to the best value across the fleet, so the "top"
	kart always hits 1.0 on its strongest axis.

	The driving system itself still reads raw values from the stats table.
	This module is UI only.

	USAGE:
		-- Returns a table keyed by stats_key with normalized bars
		KartStatsProcessor.Process(karts: { [string]: table }): { [string]: table }

		Each output entry has:
			TopSpeed, TopSpeedNorm
			Acceleration, AccelerationNorm
			Braking, BrakingNorm
			Handling, HandlingNorm
]]

local KartStatsProcessor = {}

local function computeHandling(stats)
	local turn = stats.TurnSpeed or 1
	local friction = stats.BodyFriction or 0
	local lowBias = stats.LowSpeedTurnBias or 0.4
	return (turn * 0.5) + (friction * 0.3) + (lowBias * 0.2)
end

local function getBestValues(karts)
	local best = { MaxSpeed = 0, Acceleration = 0, BrakeForce = 0, Handling = 0 }
	for _, stats in karts do
		best.MaxSpeed = math.max(best.MaxSpeed, stats.MaxSpeed or 0)
		best.Acceleration = math.max(best.Acceleration, stats.Acceleration or 0)
		best.BrakeForce = math.max(best.BrakeForce, stats.BrakeForce or 0)
		best.Handling = math.max(best.Handling, computeHandling(stats))
	end
	
	return best
end

local function safeDivide(value, divisor)
	if divisor <= 0 then
		return 0
	end
	
	return value / divisor
end

function KartStatsProcessor.Process(karts)
	local best = getBestValues(karts)
	local output = {}
	for key, stats in karts do
		local handling = computeHandling(stats)
		output[key] = {
			TopSpeed = stats.MaxSpeed or 0,
			TopSpeedNorm = safeDivide(stats.MaxSpeed or 0, best.MaxSpeed),
			Acceleration = stats.Acceleration or 0,
			AccelerationNorm = safeDivide(stats.Acceleration or 0, best.Acceleration),
			Braking = stats.BrakeForce or 0,
			BrakingNorm = safeDivide(stats.BrakeForce or 0, best.BrakeForce),
			Handling = handling,
			HandlingNorm = safeDivide(handling, best.Handling),
		}
	end
	
	return output
end

return KartStatsProcessor
