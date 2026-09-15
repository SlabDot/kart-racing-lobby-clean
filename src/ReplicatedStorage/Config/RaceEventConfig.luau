--!strict
--@title: RaceEventConfig
--[[@description:
	THE RUNNING ORDER of a hard race's events, as a curve rather than a list of switches.

	Each act is an envelope (rise, hold, fall) over one event's INTENSITY, so every act has a peak.
	Times are FRACTIONS of the race, because the clock varies by mode.
]]

local RaceEventConfig = {}

RaceEventConfig.Enabled = true

-- `at` is where the act STARTS as a fraction of the race, and rise/hold/fall are fractions of the race
-- too. An act is at full intensity for `hold` and spends the rest arriving and leaving.
export type Act = { event: string, at: number, rise: number, hold: number, fall: number }

RaceEventConfig.Plan = {
	{ event = "ozn", at = 0.08, rise = 0.06, hold = 0.22, fall = 0.08 },
	-- Ends before the finish: a field bombed across the line is a result nobody feels they earned.
	{ event = "ozn", at = 0.46, rise = 0.05, hold = 0.25, fall = 0.08 },
} :: { Act }

-- The raid stays OPEN at zero intensity for the whole race: ships patrolling, taking nobody, dropping
-- nothing. A lull should be a breath, not the sky switching off and on.
RaceEventConfig.KeepSkyAlive = true

-- How often the curve is read. It only has to be smooth to a human watching bombs arrive.
RaceEventConfig.TickSeconds = 0.5

return table.freeze(RaceEventConfig)
