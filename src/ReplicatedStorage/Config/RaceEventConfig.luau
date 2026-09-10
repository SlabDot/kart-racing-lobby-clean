--!strict
--@title: RaceEventConfig
--[[@description:
	THE RUNNING ORDER of a hard race's events, as a curve rather than a list of switches.

	Each act is an envelope -- rise, hold, fall -- over one event's INTENSITY, and the acts overlap on
	purpose: the raid is thinning out while the rocks are arriving, and the rocks are thinning out
	while the raid comes back. That crossing is the point. Cutting one off and starting the other after
	a silence gave a race two loud stretches with a hole between them, and a hole is the one thing a
	driver notices as "nothing is happening".

	It also gives each act a PEAK. A flat rate has no loudest moment, so nothing ever builds and
	nothing ever lets go, and the whole event reads as a texture you drive through.

	TIMES ARE FRACTIONS OF THE RACE, not seconds: hard races run anywhere from five to ten minutes
	depending on the mode, and a plan written in seconds either finishes halfway through the long ones
	or gets cut off by the flag on the short ones.
]]

local RaceEventConfig = {}

RaceEventConfig.Enabled = true

-- `at` is where the act STARTS as a fraction of the race, and rise/hold/fall are fractions of the race
-- too. An act is at full intensity for `hold` and spends the rest arriving and leaving.
export type Act = { event: string, at: number, rise: number, hold: number, fall: number }

RaceEventConfig.Plan = {
	-- Clean racing first: a hard map has boulders, ramps and a line to learn before the sky joins in.
	{ event = "ozn", at = 0.10, rise = 0.08, hold = 0.14, fall = 0.10 },
	-- The rocks arrive INTO the raid's fade, so the pressure moves from the sky to the road without
	-- ever leaving. One good chase, then it thins.
	{ event = "boulder", at = 0.34, rise = 0.05, hold = 0.10, fall = 0.08 },
	-- ...and the raid comes back the same way, into the rocks' fade, for the loudest stretch of the
	-- race. It ends before the finish: a field being bombed across the line is a result nobody feels
	-- they earned.
	{ event = "ozn", at = 0.55, rise = 0.07, hold = 0.16, fall = 0.10 },
} :: { Act }

-- The raid stays OPEN at zero intensity for the whole race: ships patrolling, taking nobody, dropping
-- nothing. A lull should be a breath, not the sky switching off and on.
RaceEventConfig.KeepSkyAlive = true

-- How often the curve is read. It only has to be smooth to a human watching bombs arrive.
RaceEventConfig.TickSeconds = 0.5

return table.freeze(RaceEventConfig)
