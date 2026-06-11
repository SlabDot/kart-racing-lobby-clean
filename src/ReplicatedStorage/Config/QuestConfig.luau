--!strict
--@title: QuestConfig
--[[@description:
	Daily quest definitions + the play-streak bonus, shared by QuestService
	(progress/rewards, server) and QuestsController (panel UI, client).

	Each quest tracks one race stat (`stat` is fed by QuestService from race
	results): "races" = races played, "laps" = laps completed, "wins" = races won.
	Rewards auto-claim the moment the target is hit, multiplied by the streak:
	consecutive UTC days played add StreakBonusPerDay each (capped), so the more
	days in a row you show up, the more every quest pays.
]]

return {
	Daily = {
		{ id = "play3", icon = "🏁", title = "Roll Out", desc = "Play 3 races", stat = "races", target = 3, volts = 150 },
		{ id = "laps9", icon = "🔄", title = "Lap Hound", desc = "Complete 9 laps", stat = "laps", target = 9, volts = 200 },
		{ id = "win1", icon = "🏆", title = "Top Volt", desc = "Win a race", stat = "wins", target = 1, volts = 300 },
	},

	-- Streak day 1 = x1.0, day 2 = x1.1, ... capped at x2.0 (StreakBonusCap).
	StreakBonusPerDay = 0.10,
	StreakBonusCap = 1.0,
}
