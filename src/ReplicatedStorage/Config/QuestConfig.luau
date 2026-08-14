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
		earn                 Analytics.earnedVolts — every source, minus quest payouts themselves
		crates               InventoryService:OpenCrate
		abilities            AbilityService.tryActivate, on a cast that passed every gate
		playtime             PlaytimeService, in whole minutes connected
		levels               Analytics.levelUp — account levels and per-kart levels alike

	Everything but the race family is reachable solo in the lobby, which is what makes a daily set
	completable on a place that has no round loop.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local IconConfig = require(script.Parent.IconConfig)
local Format = require(ReplicatedStorage.Scripts.Format)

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
-- `crate` is an ItemConfig crate id (the wheels) dropped straight into the backpack, unspun.
export type Tier = {
	target: number,
	volts: number,
	spray: string?,
	sprayKart: string?,
	crate: string?,
	crateQty: number?,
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
	-- SIZED AGAINST A RACE. Under Config/Rewards a race pays ~21 Volts all in (placement + laps +
	-- overtime + a few ability hits), so a quest is priced at roughly HALF what the activity behind it
	-- earns on its own -- a daily tops up the session it asks for, it does not double it. A full set is
	-- ~90 Volts, ~130 on a maxed streak, against a cheapest kart of 200 and a Mythic spray of 300.
	-- The spend quests deliberately pay back only ~5% of what they ask you to spend: a sink that
	-- refunds itself is not a sink.
	--
	-- Cut ~40% on 2026-08-14: a set was paying ~145/day (~290 on a maxed streak) on top of a race
	-- economy that had itself inflated -- see the level-up drips in Config/Rewards, cut the same day.
	Pool = {
		{ id = "play3", icon = "🏁", title = "Roll Out", desc = "Play 3 races", stat = "races", target = 3, volts = 25 },
		{ id = "play5", icon = "🏎️", title = "Daily Driver", desc = "Play 5 races", stat = "races", target = 5, volts = 35 },
		{ id = "laps6", icon = "🔄", title = "Warm Up", desc = "Complete 6 laps", stat = "laps", target = 6, volts = 20 },
		{ id = "laps9", icon = "🔄", title = "Lap Hound", desc = "Complete 9 laps", stat = "laps", target = 9, volts = 25 },
		-- NOT 🛞: the tyre is a 2020 codepoint and Windows 10's emoji font has no glyph for it, so the
		-- quest badge drew an empty box. Every glyph in this table has to exist on the oldest client.
		{ id = "laps15", icon = "🔁", title = "Distance Demon", desc = "Complete 15 laps", stat = "laps", target = 15, volts = 35 },
		{ id = "win1", icon = "🏆", title = "Top Volt", desc = "Win a race", stat = "wins", target = 1, volts = 30 },
		{ id = "win2", icon = "👑", title = "Double Up", desc = "Win 2 races", stat = "wins", target = 2, volts = 55 },
		{ id = "spend250", icon = "💸", title = "Big Spender", desc = "Spend 250 Volts", stat = "spend", target = 250, volts = 15 },
		{ id = "spend750", icon = "🛍️", title = "Shopaholic", desc = "Spend 750 Volts", stat = "spend", target = 750, volts = 35 },
		{ id = "crate1", icon = "📦", title = "Unboxing", desc = "Open a pack", stat = "crates", target = 1, volts = 20 },
		{ id = "crate3", icon = "🎁", title = "Pack Rat", desc = "Open 3 packs", stat = "crates", target = 3, volts = 40 },
		{ id = "cast10", icon = "✨", title = "Button Masher", desc = "Use 10 abilities", stat = "abilities", target = 10, volts = 20 },
		{ id = "cast25", icon = "🎇", title = "Ability Addict", desc = "Use 25 abilities", stat = "abilities", target = 25, volts = 35 },
		{ id = "time15", icon = "⏳", title = "Stick Around", desc = "Play for 15 minutes", stat = "playtime", target = 15, volts = 15 },
		{ id = "time40", icon = "🕒", title = "Long Haul", desc = "Play for 40 minutes", stat = "playtime", target = 40, volts = 35 },
		-- Earn quests pay a flat cut of what they ask for; the reward is not counted back toward them
		-- (Analytics.earnedVolts skips quest payouts), so one can never finish itself.
		{ id = "earn150", icon = "⚡", title = "Cashing In", desc = "Earn 150 Volts", stat = "earn", target = 150, volts = 20 },
		{ id = "earn400", icon = "⚡", title = "Good Day's Work", desc = "Earn 400 Volts", stat = "earn", target = 400, volts = 35 },
		{ id = "level2", icon = "⭐", title = "Levelling Up", desc = "Gain 2 levels", stat = "levels", target = 2, volts = 20 },
		{ id = "level5", icon = "⭐", title = "Grinder", desc = "Gain 5 levels", stat = "levels", target = 5, volts = 40 },
	} :: { Quest },

	-- How many quests make up a day's set.
	DailyCount = 3,

	-- Streak day 1 = x1.0, day 2 = x1.1, ... capped at x1.5 (StreakBonusCap). The cap was x2.0, which
	-- made a week-long streak worth more per day than the racing the quests are meant to season.
	StreakBonusPerDay = 0.10,
	StreakBonusCap = 0.5,

	-- LIFETIME LADDERS ────────────────────────────────────────────────────────
	-- Never reset, never rerolled, claimed once each. A ladder shows only its NEXT unclaimed step, so
	-- these 57 steps occupy 9 rows in the panel: finishing "Win 3 races" turns that row into
	-- "Win 5 races" rather than adding one.
	--
	-- Sized against the dailies deliberately. A day of dailies is ~90-180 Volts, so the ENTIRE set below
	-- is a few weeks of dailies spread across 500 wins and 1500 races, by which point racing itself has
	-- paid many times that. It is a slow drip on top of the daily loop, never a replacement for it: the
	-- early steps are deliberately smaller than one daily.
	--
	-- The wheels are priced INTO the step, not on top of it: a basic wheel is 49 Volts on the shelf, so
	-- a step that hands one over pays ~50 Volts less than it otherwise would.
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
				{ target = 50, volts = 300, spray = "Slime", sprayKart = "Kart5" },
				{ target = 100, volts = 400, crate = "crate_basic" },
				-- Hardest ladder in the game, so it carries the best spray.
				{ target = 250, volts = 900, spray = "Rainbow", sprayKart = "Kart5" },
				-- THE ONLY GOLD WHEEL ANYONE EARNS. It is a 149 R$ item and every pull is an ability
				-- skin, so it sits on the single deepest step in the game and nowhere else — a second
				-- one anywhere would make the Robux shelf the slower way to get one.
				{ target = 500, volts = 1200, crate = "crate_gold" },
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
				{ target = 300, volts = 350, crate = "crate_basic" },
				{ target = 750, volts = 800, spray = "Diamond", sprayKart = "Kart5" },
				{ target = 1500, volts = 1500 },
			},
		},
		{
			stat = "laps", icon = "🔁", title = "Odometer", desc = "Complete %d laps",
			tiers = {
				{ target = 20, volts = 25 },
				{ target = 60, volts = 50 },
				{ target = 150, volts = 100 },
				{ target = 400, volts = 220 },
				{ target = 1000, volts = 300, crate = "crate_basic" },
				{ target = 2500, volts = 700 },
				{ target = 6000, volts = 1250, crate = "crate_basic", crateQty = 3 },
			},
		},
		{
			stat = "spend", icon = "💸", title = "Big Money", desc = "Spend %d Volts",
			tiers = {
				{ target = 500, volts = 25 },
				{ target = 2500, volts = 60 },
				-- Pays back 1.5% of what it took to get here, and less every step after. A spend ladder
				-- that pays well is a loop that prints Volts, so this one leans on the spray instead.
				{ target = 10000, volts = 150, spray = "Hazard", sprayKart = "Kart5" },
				{ target = 25000, volts = 200, crate = "crate_basic" },
				{ target = 75000, volts = 500 },
				{ target = 200000, volts = 850, crate = "crate_basic", crateQty = 3 },
			},
		},
		{
			stat = "crates", icon = "📦", title = "Unboxer", desc = "Open %d packs",
			tiers = {
				{ target = 3, volts = 30 },
				{ target = 10, volts = 75 },
				{ target = 30, volts = 175 },
				{ target = 75, volts = 250, crate = "crate_basic" },
				{ target = 200, volts = 600 },
				{ target = 500, volts = 1050, crate = "crate_basic", crateQty = 3 },
			},
		},
		{
			stat = "abilities", icon = "✨", title = "Trigger Happy", desc = "Use %d abilities",
			tiers = {
				{ target = 50, volts = 25 },
				{ target = 200, volts = 60 },
				{ target = 750, volts = 150 },
				{ target = 2000, volts = 200, crate = "crate_basic" },
				{ target = 6000, volts = 500 },
				{ target = 15000, volts = 850, crate = "crate_basic", crateQty = 3 },
			},
		},
		{
			stat = "playtime", icon = "⏳", title = "Regular", desc = "Play for %d minutes",
			tiers = {
				{ target = 30, volts = 25 },
				{ target = 120, volts = 60 },
				{ target = 480, volts = 150 },
				{ target = 1200, volts = 200, crate = "crate_basic" },
				{ target = 3000, volts = 600, spray = "SugarRush", sprayKart = "Kart5" },
				{ target = 8000, volts = 1200 },
			},
		},
		{
			stat = "earn", icon = "⚡", title = "Payday", desc = "Earn %d Volts",
			tiers = {
				{ target = 1000, volts = 30 },
				{ target = 5000, volts = 75 },
				{ target = 20000, volts = 150, crate = "crate_basic" },
				{ target = 75000, volts = 450 },
				{ target = 250000, volts = 1000 },
			},
		},
		{
			stat = "levels", icon = "⭐", title = "Tuned Up", desc = "Gain %d levels",
			tiers = {
				{ target = 5, volts = 40 },
				{ target = 15, volts = 90 },
				{ target = 40, volts = 150, crate = "crate_basic" },
				{ target = 100, volts = 450 },
				{ target = 250, volts = 1000 },
			},
		},
	} :: { Ladder },

	-- Wins/Races/Laps/Playtime are counted from the player's FIRST EVER race, not from the day this
	-- shipped, so an existing account already satisfies most of the ladder. Leaving this false marks
	-- those steps claimed on first sight WITHOUT paying: the panel shows the true standing (87/150) and
	-- the player earns from here. Flip it to true to pay the whole backlog out at once — on a live
	-- account that is thousands of Volts and a fistful of sprays in one login.
	-- The baseline is ONE-SHOT (profile flag AchievementsBaselined), so a tier APPENDED after an account
	-- has been baselined pays for real the moment it is crossed — including one an existing account
	-- already satisfies. That is why every step added above sits past the old top target: appending a
	-- cheap early step would hand every veteran free Volts on their next login.
	GrantRetroactive = false,
}

-- STAT MARKS. The same art the garage stat sheet draws for the same measurement (see ItemStatsConfig)
-- — a quest counting laps and the kart sheet counting laps are the same idea, and two drawings for it
-- is how a UI stops looking like one game.
--
-- Every mark in a list has to be DISTINCT or two rows read as the same stat twice, which is why the
-- two Volts quests take the two different bolt drawings we own (the currency mark for spending it, the
-- glyph for earning it, direction carried by the label) and why abilities takes the burst rather than
-- the star — `levels` already has the star, under its LEVEL name.
QuestConfig.StatIcons = {
	races = IconConfig.RACES,
	wins = IconConfig.TROPHY,
	laps = IconConfig.LAPS,
	spend = IconConfig.VOLTS,
	earn = IconConfig.LIGHTNING,
	crates = IconConfig.GIFT,
	abilities = IconConfig.BUMP,
	playtime = IconConfig.HOURGLASS,
	levels = IconConfig.LEVEL,
} :: { [string]: string }

-- When today's set rolls over. QuestService rolls on the UTC DATE, and a UTC day starts on an exact
-- multiple of 86400 since the epoch -- so the boundary is arithmetic rather than a calendar walk, and
-- the panel can count down to it without the server sending anything.
local DAY = 86400

function QuestConfig.resetsAt(now: number): number
	return (now // DAY + 1) * DAY
end

-- What a row ASKS FOR, with no number in it. Every surface that draws a quest draws its counter right
-- next to the words ("Complete Laps  9/15"), so the number in `desc` was simply the same fact said
-- twice -- and the two disagreed on a ladder step, where the title's target moves and the counter is
-- lifetime. `desc` stays the full sentence for the places with no counter: the completion toast, the
-- admin tab, the console.
QuestConfig.Objectives = {
	races = "Play Races",
	wins = "Win Races",
	laps = "Complete Laps",
	spend = "Spend Volts",
	earn = "Earn Volts",
	crates = "Open Packs",
	abilities = "Use Abilities",
	playtime = "Play Minutes",
	levels = "Gain Levels",
} :: { [string]: string }

-- Falls back to the full sentence rather than to a blank row: a stat added above without an objective
-- reads redundantly, which is a great deal better than reading as nothing.
function QuestConfig.objective(def: { stat: string, desc: string }?): string
	if not def then
		return ""
	end
	return QuestConfig.Objectives[def.stat] or def.desc
end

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

-- The mark a quest or a ladder wears. A per-row `image` overrides its stat's, so a one-off quest can
-- carry its own art without a StatIcons entry.
function QuestConfig.iconFor(def: { image: string?, stat: string }?): string?
	if not def then
		return nil
	end
	if type(def.image) == "string" and #def.image > 0 then
		return def.image
	end
	return QuestConfig.StatIcons[def.stat]
end

-- `%d` in a ladder desc is filled with the GROUPED target ("Spend 200,000 Volts"), so it is spelled
-- through %s — the deep steps run to six figures and read as noise without the separators.
function QuestConfig.ladderTitle(ladder: Ladder, tier: Tier): string
	return (ladder.desc:gsub("%%d", Format.comma(tier.target)))
end

return QuestConfig
