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
	-- The panel row draws an ImageLabel, not the emoji — `icon` is still what the console and the admin
	-- tab print. Blank keeps whatever the art ships, so a missing id costs nothing.
	image: string?,
	title: string,
	desc: string,
	stat: string,
	target: number,
	volts: number,
}

-- One step of a ladder. `spray` is a KartShopConfig paint id granted FOR ONE KART (`sprayKart`) —
-- not unlocked across the garage, so a spray earned here stays tied to the kart it was won on.
export type Tier = {
	target: number,
	volts: number,
	spray: string?,
	sprayKart: string?,
}

-- A lifetime ladder: one stat, climbing targets, only ever ONE step live at a time. The id of a step
-- is "<stat><target>" (wins50), derived rather than written out — see QuestConfig.tierId.
export type Ladder = {
	stat: string,
	icon: string,
	image: string?,
	title: string,
	-- "%d" is the step's target: "Win %d races" -> "Win 20 races".
	desc: string,
	tiers: { Tier },
}

local QuestConfig = {
	-- The catalogue a daily set is drawn from.
	--
	-- SIZED AGAINST A RACE. Under Config/Rewards a race pays ~15-25 Volts all in (placement + laps + a
	-- few ability hits), so a quest is priced at roughly what the activity behind it earns on its own --
	-- a daily doubles the session it asks for, it does not replace it. A full set is ~90-180 Volts, or
	-- up to double that on a maxed streak, against a cheapest paint of 300 and a cheapest kart of 200.
	-- The spend quests deliberately pay back only ~10% of what they ask you to spend: a sink that
	-- refunds itself is not a sink.
	Pool = {
		{ id = "play3", icon = "🏁", title = "Roll Out", desc = "Play 3 races", stat = "races", target = 3, volts = 40 },
		{ id = "play5", icon = "🏎️", title = "Daily Driver", desc = "Play 5 races", stat = "races", target = 5, volts = 60 },
		{ id = "laps6", icon = "🔄", title = "Warm Up", desc = "Complete 6 laps", stat = "laps", target = 6, volts = 30 },
		{ id = "laps9", icon = "🔄", title = "Lap Hound", desc = "Complete 9 laps", stat = "laps", target = 9, volts = 40 },
		-- NOT 🛞: the tyre is a 2020 codepoint and Windows 10's emoji font has no glyph for it, so the
		-- quest badge drew an empty box. Every glyph in this table has to exist on the oldest client.
		{ id = "laps15", icon = "🔁", title = "Distance Demon", desc = "Complete 15 laps", stat = "laps", target = 15, volts = 60 },
		{ id = "win1", icon = "🏆", title = "Top Volt", desc = "Win a race", stat = "wins", target = 1, volts = 50 },
		{ id = "win2", icon = "👑", title = "Double Up", desc = "Win 2 races", stat = "wins", target = 2, volts = 90 },
		{ id = "spend250", icon = "💸", title = "Big Spender", desc = "Spend 250 Volts", stat = "spend", target = 250, volts = 25 },
		{ id = "spend750", icon = "🛍️", title = "Shopaholic", desc = "Spend 750 Volts", stat = "spend", target = 750, volts = 60 },
		{ id = "crate1", icon = "📦", title = "Unboxing", desc = "Open a pack", stat = "crates", target = 1, volts = 30 },
		{ id = "crate3", icon = "🎁", title = "Pack Rat", desc = "Open 3 packs", stat = "crates", target = 3, volts = 70 },
		{ id = "cast10", icon = "✨", title = "Button Masher", desc = "Use 10 abilities", stat = "abilities", target = 10, volts = 30 },
		{ id = "cast25", icon = "🎇", title = "Ability Addict", desc = "Use 25 abilities", stat = "abilities", target = 25, volts = 55 },
		{ id = "time15", icon = "⏳", title = "Stick Around", desc = "Play for 15 minutes", stat = "playtime", target = 15, volts = 25 },
		{ id = "time40", icon = "🕒", title = "Long Haul", desc = "Play for 40 minutes", stat = "playtime", target = 40, volts = 55 },
	} :: { Quest },

	-- How many quests make up a day's set.
	DailyCount = 3,

	-- Streak day 1 = x1.0, day 2 = x1.1, ... capped at x2.0 (StreakBonusCap).
	StreakBonusPerDay = 0.10,
	StreakBonusCap = 1.0,

	-- LIFETIME LADDERS ────────────────────────────────────────────────────────
	-- Never reset, never rerolled, claimed once each. A ladder shows only its NEXT unclaimed step, so
	-- these 25 steps occupy 7 rows in the panel: finishing "Win 3 races" turns that row into
	-- "Win 5 races" rather than adding one.
	--
	-- Sized against the dailies deliberately. A day of dailies is ~90-180 Volts, so the ENTIRE set below
	-- is ~2.6k Volts + 3 sprays — a couple of weeks of dailies, but spread over 50 wins and 150 races,
	-- by which point racing itself has paid several times that. It is a slow drip on top of the daily
	-- loop, never a replacement for it: the early steps are deliberately smaller than one daily.
	--
	-- The streak multiplier does NOT apply here (see QuestService.payAchievement). Streak rewards
	-- showing up daily; a lifetime step is already a one-off.
	Achievements = {
		{
			stat = "wins", icon = "🏆", title = "Winner's Circle", desc = "Win %d races",
			tiers = {
				{ target = 3, volts = 40 },
				{ target = 5, volts = 50 },
				{ target = 10, volts = 90 },
				{ target = 20, volts = 150 },
				-- Top of the hardest ladder, so it carries the best spray.
				{ target = 50, volts = 300, spray = "Slime", sprayKart = "Kart5" },
			},
		},
		{
			stat = "races", icon = "🏁", title = "Road Warrior", desc = "Play %d races",
			tiers = {
				{ target = 5, volts = 25 },
				{ target = 15, volts = 50 },
				{ target = 30, volts = 90 },
				{ target = 75, volts = 150 },
				{ target = 150, volts = 250, spray = "Error404", sprayKart = "Kart5" },
			},
		},
		{
			stat = "laps", icon = "🔁", title = "Odometer", desc = "Complete %d laps",
			tiers = {
				{ target = 20, volts = 25 },
				{ target = 60, volts = 50 },
				{ target = 150, volts = 100 },
				{ target = 400, volts = 220 },
			},
		},
		{
			stat = "spend", icon = "💸", title = "Big Money", desc = "Spend %d Volts",
			tiers = {
				{ target = 500, volts = 25 },
				{ target = 2500, volts = 60 },
				-- Pays back 1.5% of what it took to get here. A spend ladder that pays well is a loop that
				-- prints Volts, so this one leans on the spray for its payoff.
				{ target = 10000, volts = 150, spray = "Hazard", sprayKart = "Kart5" },
			},
		},
		{
			stat = "crates", icon = "📦", title = "Unboxer", desc = "Open %d packs",
			tiers = {
				{ target = 3, volts = 30 },
				{ target = 10, volts = 75 },
				{ target = 30, volts = 175 },
			},
		},
		{
			stat = "abilities", icon = "✨", title = "Trigger Happy", desc = "Use %d abilities",
			tiers = {
				{ target = 50, volts = 25 },
				{ target = 200, volts = 60 },
				{ target = 750, volts = 150 },
			},
		},
		{
			stat = "playtime", icon = "⏳", title = "Regular", desc = "Play for %d minutes",
			tiers = {
				{ target = 30, volts = 25 },
				{ target = 120, volts = 60 },
				{ target = 480, volts = 150 },
			},
		},
	} :: { Ladder },

	-- Wins/Races/Laps/Playtime are counted from the player's FIRST EVER race, not from the day this
	-- shipped, so an existing account already satisfies most of the ladder. Leaving this false marks
	-- those steps claimed on first sight WITHOUT paying: the panel shows the true standing (87/150) and
	-- the player earns from here. Flip it to true to pay the whole backlog out at once — on a live
	-- account that is thousands of Volts and a fistful of sprays in one login.
	GrantRetroactive = false,
}

local byId: { [string]: Quest } = {}
for _, q in QuestConfig.Pool do
	byId[q.id] = q
end

-- Quest definition for an id (nil if it's not in the catalogue, e.g. a retired id left in an old set).
function QuestConfig.get(id: string): Quest?
	return byId[id]
end

-- A ladder step's id. Derived from the stat + target rather than authored, so adding a step is one
-- row in the table above and nothing else. Reordering a ladder is safe; CHANGING a target renames the
-- step, which reads as a brand new (unclaimed) one to anyone who already finished the old target.
function QuestConfig.tierId(ladder: Ladder, tier: Tier): string
	return `{ladder.stat}{tier.target}`
end

-- The step a player is ON: the first one they haven't claimed. Returns nil once a ladder is finished,
-- which is how the panel knows to drop the row.
function QuestConfig.nextTier(ladder: Ladder, claimed: { [string]: boolean }): Tier?
	for _, tier in ladder.tiers do
		if not claimed[QuestConfig.tierId(ladder, tier)] then
			return tier
		end
	end
	return nil
end

function QuestConfig.ladderTitle(ladder: Ladder, tier: Tier): string
	return string.format(ladder.desc, tier.target)
end

return QuestConfig
