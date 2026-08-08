--!strict
--@title: QuestConfig
--[[@description:
	Daily quest definitions + play-streak bonus, shared by QuestService (server) and the task UIs
	(client). `Pool` is the full catalogue; each UTC day QuestService rolls a random `DailyCount`
	subset per player (stat-diverse when it can) and stores the chosen ids in the profile
	(Quests.Set), so the panel/sidebar render whatever that day's set is. Each quest tracks one
	`stat` and auto-claims when the target is hit. Rewards scale by streak: consecutive UTC days
	played add StreakBonusPerDay each, capped at StreakBonusCap.

	Stats and who feeds them (all through QuestService.AddProgress):
		races / laps / wins  RoundService + Match, per finished race
		spend                Analytics.spentVolts — every Volts sink funnels through it
		crates               InventoryService:OpenCrate
		abilities            AbilityService.tryActivate, on a cast that passed every gate
		playtime             PlaytimeService, in whole minutes connected

	Everything but the race family is reachable solo in the lobby, which is what makes a daily set
	completable on a place that has no round loop.
]]

export type Quest = {
	id: string,
	icon: string,
	title: string,
	desc: string,
	stat: string,
	target: number,
	volts: number,
}

local QuestConfig = {
	-- The catalogue a daily set is drawn from.
	Pool = {
		{ id = "play3", icon = "🏁", title = "Roll Out", desc = "Play 3 races", stat = "races", target = 3, volts = 150 },
		{ id = "play5", icon = "🏎️", title = "Daily Driver", desc = "Play 5 races", stat = "races", target = 5, volts = 240 },
		{ id = "laps6", icon = "🔄", title = "Warm Up", desc = "Complete 6 laps", stat = "laps", target = 6, volts = 150 },
		{ id = "laps9", icon = "🔄", title = "Lap Hound", desc = "Complete 9 laps", stat = "laps", target = 9, volts = 200 },
		-- NOT 🛞: the tyre is a 2020 codepoint and Windows 10's emoji font has no glyph for it, so the
		-- quest badge drew an empty box. Every glyph in this table has to exist on the oldest client.
		{ id = "laps15", icon = "🔁", title = "Distance Demon", desc = "Complete 15 laps", stat = "laps", target = 15, volts = 300 },
		{ id = "win1", icon = "🏆", title = "Top Volt", desc = "Win a race", stat = "wins", target = 1, volts = 300 },
		{ id = "win2", icon = "👑", title = "Double Up", desc = "Win 2 races", stat = "wins", target = 2, volts = 520 },
		{ id = "spend250", icon = "💸", title = "Big Spender", desc = "Spend 250 Volts", stat = "spend", target = 250, volts = 120 },
		{ id = "spend750", icon = "🛍️", title = "Shopaholic", desc = "Spend 750 Volts", stat = "spend", target = 750, volts = 300 },
		{ id = "crate1", icon = "📦", title = "Unboxing", desc = "Open a pack", stat = "crates", target = 1, volts = 150 },
		{ id = "crate3", icon = "🎁", title = "Pack Rat", desc = "Open 3 packs", stat = "crates", target = 3, volts = 320 },
		{ id = "cast10", icon = "✨", title = "Button Masher", desc = "Use 10 abilities", stat = "abilities", target = 10, volts = 150 },
		{ id = "cast25", icon = "🎇", title = "Ability Addict", desc = "Use 25 abilities", stat = "abilities", target = 25, volts = 260 },
		{ id = "time15", icon = "⏳", title = "Stick Around", desc = "Play for 15 minutes", stat = "playtime", target = 15, volts = 140 },
		{ id = "time40", icon = "🕒", title = "Long Haul", desc = "Play for 40 minutes", stat = "playtime", target = 40, volts = 300 },
	} :: { Quest },

	-- How many quests make up a day's set.
	DailyCount = 3,

	-- Streak day 1 = x1.0, day 2 = x1.1, ... capped at x2.0 (StreakBonusCap).
	StreakBonusPerDay = 0.10,
	StreakBonusCap = 1.0,
}

local byId: { [string]: Quest } = {}
for _, q in QuestConfig.Pool do
	byId[q.id] = q
end

-- Quest definition for an id (nil if it's not in the catalogue, e.g. a retired id left in an old set).
function QuestConfig.get(id: string): Quest?
	return byId[id]
end

return QuestConfig
