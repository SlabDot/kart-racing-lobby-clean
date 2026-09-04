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
		levels               Analytics.levelUp, kart scope — a kart's own level, not the account's
		playerlevels         Analytics.levelUp, account scope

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
-- `rental` is a TEMPORARY ability (docs/trading.md): an ability of that tier, rolled per player, as a
-- token whose clock only starts when it is used -- so it can be saved, or traded away.
export type Tier = {
	target: number,
	volts: number,
	spray: string?,
	sprayKart: string?,
	crate: string?,
	crateQty: number?,
	rental: { rarity: string?, minutes: number }?,
}

-- A lifetime ladder: one stat, climbing targets, only ever ONE step live at a time. The id of a step
-- is "<stat><target>" (wins50), derived rather than written out — see QuestConfig.tierId.
--
-- `endless` runs the ladder past its last authored step forever: another `every` of the stat pays
-- `volts`, again and again, so a ladder never becomes a dead row for the people still playing. It is
-- deliberately FLAT — a repeat that scaled would turn the oldest account into a Volts printer.
export type Ladder = {
	stat: string,
	icon: string,
	image: string?,
	title: string,
	-- "%d" is the step's target: "Win %d races" -> "Win 20 races".
	desc: string,
	tiers: { Tier },
	endless: { every: number, volts: number }?,
}

local QuestConfig = {
	-- The catalogue a daily set is drawn from.
	--
	-- SIZED AGAINST A RACE. Under Config/Rewards a race pays ~21 Volts all in (placement + laps +
	-- overtime + a few ability hits), so a quest is priced WELL UNDER what the activity behind it earns
	-- on its own -- a daily seasons the session it asks for, it does not pay for it. A full set is
	-- ~35 Volts, ~52 on a maxed streak, against a cheapest kart of 200 and a Mythic spray of 300.
	-- The spend quests deliberately pay back only ~2% of what they ask you to spend: a sink that
	-- refunds itself is not a sink.
	--
	-- Cut 2.5x on 2026-08-15, on top of the ~40% cut the day before: a three-race daily was still
	-- paying more than the three races did.
	Pool = {
		{ id = "play3", icon = "🏁", title = "Roll Out", desc = "Play 3 races", stat = "races", target = 3, volts = 10 },
		{ id = "play5", icon = "🏎️", title = "Daily Driver", desc = "Play 5 races", stat = "races", target = 5, volts = 14 },
		{ id = "laps6", icon = "🔄", title = "Warm Up", desc = "Complete 6 laps", stat = "laps", target = 6, volts = 8 },
		{ id = "laps9", icon = "🔄", title = "Lap Hound", desc = "Complete 9 laps", stat = "laps", target = 9, volts = 10 },
		-- NOT 🛞: the tyre is a 2020 codepoint and Windows 10's emoji font has no glyph for it, so the
		-- quest badge drew an empty box. Every glyph in this table has to exist on the oldest client.
		{ id = "laps15", icon = "🔁", title = "Distance Demon", desc = "Complete 15 laps", stat = "laps", target = 15, volts = 14 },
		-- A win already pays the best placement bonus in Config/Rewards; the daily on top of it is a nod,
		-- not a second prize.
		{ id = "win1", icon = "🏆", title = "Top Volt", desc = "Win a race", stat = "wins", target = 1, volts = 6 },
		{ id = "win2", icon = "👑", title = "Double Up", desc = "Win 2 races", stat = "wins", target = 2, volts = 12 },
		{ id = "spend250", icon = "💸", title = "Big Spender", desc = "Spend 250 Volts", stat = "spend", target = 250, volts = 6 },
		{ id = "spend750", icon = "🛍️", title = "Shopaholic", desc = "Spend 750 Volts", stat = "spend", target = 750, volts = 14 },
		{ id = "crate1", icon = "📦", title = "Unboxing", desc = "Open a Wheel", stat = "crates", target = 1, volts = 8 },
		{ id = "crate3", icon = "📦", title = "Wheel Deal", desc = "Open 3 Wheels", stat = "crates", target = 3, volts = 16 },
		{ id = "cast10", icon = "✨", title = "Button Masher", desc = "Use 10 abilities", stat = "abilities", target = 10, volts = 8 },
		{ id = "cast25", icon = "🎇", title = "Ability Addict", desc = "Use 25 abilities", stat = "abilities", target = 25, volts = 14 },
		{ id = "time15", icon = "⏳", title = "Stick Around", desc = "Play for 15 minutes", stat = "playtime", target = 15, volts = 6 },
		{ id = "time40", icon = "🕒", title = "Long Haul", desc = "Play for 40 minutes", stat = "playtime", target = 40, volts = 14 },
		-- Earn quests pay a flat cut of what they ask for; the reward is not counted back toward them
		-- (Analytics.earnedVolts skips quest payouts), so one can never finish itself.
		{ id = "earn150", icon = "⚡", title = "Cashing In", desc = "Earn 150 Volts", stat = "earn", target = 150, volts = 8 },
		{ id = "earn400", icon = "⚡", title = "Good Day's Work", desc = "Earn 400 Volts", stat = "earn", target = 400, volts = 14 },
		{ id = "level2", icon = "🏎️", title = "Tuning Up", desc = "Gain 2 kart levels", stat = "levels", target = 2, volts = 8 },
		{ id = "level5", icon = "🏎️", title = "Grinder", desc = "Gain 5 kart levels", stat = "levels", target = 5, volts = 16 },
		{ id = "plevel1", icon = "⭐", title = "Levelling Up", desc = "Gain a player level", stat = "playerlevels", target = 1, volts = 8 },
		{ id = "plevel3", icon = "⭐", title = "Climbing", desc = "Gain 3 player levels", stat = "playerlevels", target = 3, volts = 16 },
	} :: { Quest },

	-- How many quests make up a day's set.
	DailyCount = 3,

	-- Streak day 1 = x1.0, day 2 = x1.1, ... capped at x1.5 (StreakBonusCap). The cap was x2.0, which
	-- made a week-long streak worth more per day than the racing the quests are meant to season.
	StreakBonusPerDay = 0.10,
	StreakBonusCap = 0.5,

	-- LIFETIME LADDERS ────────────────────────────────────────────────────────
	-- Never reset, never rerolled, claimed once each. A ladder shows only its NEXT unclaimed step, so
	-- these 64 steps occupy 9 rows in the panel: finishing "Win 3 races" turns that row into
	-- "Win 5 races" rather than adding one.
	--
	-- BACK-LOADED. The early steps are deliberately smaller than one daily (~35-52 Volts) — a new account
	-- must earn from racing, not from tripping over a ladder in its first hour. The weight sits at the far
	-- end instead: 1500 races or 500 wins is months of play, so those steps pay like the milestone they
	-- are. Everything before them is a breadcrumb pointing at them.
	--
	-- ONE REWARD PER STEP. A step pays Volts, or a spray, or a wheel — never two at once. The panel has
	-- room for a single chip and a toast that lists three things reads as none of them, so a step that
	-- carries an item pays `volts = 0` and the item is the whole prize. Ladders alternate: item steps
	-- punctuate the Volts steps rather than riding along with them.
	--
	-- The streak multiplier does NOT apply here (see QuestService.payAchievement). Streak rewards
	-- showing up daily; a lifetime step is already a one-off.
	-- EVEN STEPS. A target is ~2.5x the one before it, so the row in front of you always asks for about
	-- the same amount of work again — never the 500 -> 2500 cliff the first pass had, where one step was
	-- an evening and the next was a fortnight. The ratio is per ladder, sized to how fast its stat moves:
	-- levels crawl compared to laps, so that one ramps at ~1.6x over more steps.
	Achievements = {
		{
			stat = "wins", icon = "🏆", title = "Winner's Circle", desc = "Win %d races",
			tiers = {
				{ target = 3, volts = 6 },
				{ target = 6, volts = 12 },
				{ target = 12, volts = 25 },
				{ target = 25, volts = 60 },
				{ target = 50, volts = 0, spray = "Slime", sprayKart = "Kart5" },
				{ target = 100, volts = 250 },
				-- Hardest ladder in the game, so it carries the best spray.
				{ target = 250, volts = 0, spray = "Rainbow", sprayKart = "Kart5" },
				-- THE ONLY GOLD WHEEL ANYONE EARNS. It is a 149 R$ item and every pull is an ability
				-- skin, so it sits on the single deepest step in the game and nowhere else — a second
				-- one anywhere would make the Robux shelf the slower way to get one.
				{ target = 500, volts = 0, crate = "crate_gold" },
			},
			endless = { every = 250, volts = 300 },
		},
		{
			stat = "races", icon = "🏁", title = "Road Warrior", desc = "Play %d races",
			tiers = {
				{ target = 5, volts = 5 },
				{ target = 12, volts = 12 },
				{ target = 30, volts = 25 },
				{ target = 75, volts = 60 },
				{ target = 180, volts = 0, spray = "Error404", sprayKart = "Kart5" },
				{ target = 400, volts = 180 },
				{ target = 900, volts = 0, spray = "Diamond", sprayKart = "Kart5" },
				{ target = 1500, volts = 700 },
			},
			endless = { every = 750, volts = 350 },
		},
		{
			stat = "laps", icon = "🔁", title = "Odometer", desc = "Complete %d laps",
			tiers = {
				{ target = 20, volts = 5 },
				{ target = 50, volts = 12 },
				{ target = 125, volts = 30 },
				{ target = 300, volts = 0, crate = "crate_basic" },
				{ target = 750, volts = 150 },
				{ target = 2000, volts = 0, crate = "crate_basic", crateQty = 3 },
				{ target = 5000, volts = 600 },
			},
			endless = { every = 2500, volts = 300 },
		},
		{
			stat = "spend", icon = "💸", title = "Big Money", desc = "Spend %d Volts",
			tiers = {
				{ target = 500, volts = 5 },
				{ target = 1500, volts = 12 },
				{ target = 4000, volts = 30 },
				-- Pays back nothing in Volts on purpose. A spend ladder that pays well is a loop that
				-- prints Volts, so this one leans on the spray instead.
				{ target = 12000, volts = 0, spray = "Hazard", sprayKart = "Kart5" },
				{ target = 35000, volts = 150 },
				{ target = 100000, volts = 0, crate = "crate_basic", crateQty = 3 },
				{ target = 300000, volts = 600 },
			},
			endless = { every = 150000, volts = 300 },
		},
		{
			stat = "crates", icon = "📦", title = "Unboxer", desc = "Open %d Wheels",
			tiers = {
				{ target = 3, volts = 6 },
				{ target = 8, volts = 15 },
				{ target = 20, volts = 35 },
				{ target = 50, volts = 0, crate = "crate_basic" },
				{ target = 125, volts = 0, crate = "crate_basic", crateQty = 3 },
				{ target = 300, volts = 500 },
			},
			endless = { every = 150, volts = 250 },
		},
		{
			stat = "abilities", icon = "✨", title = "Trigger Happy", desc = "Use %d abilities",
			tiers = {
				{ target = 50, volts = 5 },
				{ target = 150, volts = 12 },
				{ target = 400, volts = 0, crate = "crate_basic" },
				-- Fifteen minutes of an Epic for the people who actually cast things: the ladder hands
				-- them one they probably do not own instead of more Volts on top of the Volts.
				{ target = 1200, volts = 100, rental = { rarity = "Epic", minutes = 15 } },
				{ target = 3500, volts = 0, crate = "crate_basic", crateQty = 3 },
				{ target = 10000, volts = 600 },
			},
			endless = { every = 5000, volts = 300 },
		},
		{
			stat = "playtime", icon = "⏳", title = "Regular", desc = "Play for %d minutes",
			tiers = {
				{ target = 30, volts = 5 },
				{ target = 90, volts = 12 },
				{ target = 250, volts = 0, crate = "crate_basic" },
				{ target = 700, volts = 100, rental = { rarity = "Rare", minutes = 30 } },
				{ target = 2000, volts = 0, spray = "SugarRush", sprayKart = "Kart5" },
				{ target = 5000, volts = 600 },
			},
			endless = { every = 2500, volts = 300 },
		},
		{
			stat = "earn", icon = "⚡", title = "Payday", desc = "Earn %d Volts",
			tiers = {
				{ target = 1000, volts = 6 },
				{ target = 3000, volts = 15 },
				{ target = 9000, volts = 0, crate = "crate_basic" },
				{ target = 25000, volts = 120 },
				{ target = 70000, volts = 300 },
				{ target = 200000, volts = 700 },
			},
			endless = { every = 100000, volts = 350 },
		},
		{
			-- The shallowest ramp of the nine (~1.6x a step, not 2.5x). A level is slower to come by than
			-- a race or a lap — it takes several of each — so this ladder gets more, closer steps rather
			-- than the same six spread over the same span.
			stat = "levels", icon = "⭐", title = "Tuned Up", desc = "Gain %d kart levels",
			tiers = {
				{ target = 3, volts = 5 },
				{ target = 6, volts = 10 },
				{ target = 10, volts = 20 },
				{ target = 15, volts = 0, crate = "crate_basic" },
				{ target = 25, volts = 60 },
				{ target = 40, volts = 120 },
				{ target = 60, volts = 200 },
				{ target = 100, volts = 0, crate = "crate_basic", crateQty = 3 },
				{ target = 150, volts = 500 },
				{ target = 250, volts = 800 },
			},
			endless = { every = 50, volts = 200 },
		},
		{
			-- Tops out far below the kart ladder despite sounding like the same stat: a kart level is one
			-- kart's XP and there are eight of them, while an account level costs 25 XP more than the last
			-- one forever (Progression.xpToNext), so level 100 here is the harder side of the pair.
			stat = "playerlevels", icon = "⭐", title = "Levelling Up", desc = "Gain %d player levels",
			tiers = {
				{ target = 3, volts = 6 },
				{ target = 6, volts = 12 },
				{ target = 10, volts = 25 },
				{ target = 20, volts = 0, crate = "crate_basic" },
				{ target = 35, volts = 90 },
				{ target = 60, volts = 200 },
				{ target = 100, volts = 0, crate = "crate_basic", crateQty = 3 },
				{ target = 150, volts = 600 },
			},
			endless = { every = 25, volts = 200 },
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
-- glyph for earning it, direction carried by the label), why abilities takes the burst rather than the
-- star, and why the two level stats split the star and the kart mark between them.
QuestConfig.StatIcons = {
	races = IconConfig.RACES,
	wins = IconConfig.TROPHY,
	laps = IconConfig.LAPS,
	spend = IconConfig.VOLTS,
	earn = IconConfig.LIGHTNING,
	crates = IconConfig.CRATE,
	abilities = IconConfig.BUMP,
	playtime = IconConfig.HOURGLASS,
	levels = IconConfig.KART,
	playerlevels = IconConfig.LEVEL,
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
	crates = "Open Wheels",
	abilities = "Use Abilities",
	playtime = "Play Minutes",
	levels = "Gain Kart Levels",
	playerlevels = "Gain Player Levels",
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

-- Step `index` of a ladder, authored or endless. The ONE walker both the panel and QuestService count
-- through, so an endless ladder is a config field rather than a special case in either. Returns nil past
-- the last authored step on a ladder with no `endless`.
function QuestConfig.tierAt(ladder: Ladder, index: number): Tier?
	local authored = ladder.tiers[index]
	if authored then
		return authored
	end
	local endless = ladder.endless
	local last = ladder.tiers[#ladder.tiers]
	if not (endless and last) then
		return nil
	end
	return { target = last.target + endless.every * (index - #ladder.tiers), volts = endless.volts }
end

-- The step a player is ON: the first one they haven't claimed. Returns nil once a ladder is finished,
-- which is how the panel knows to drop the row — an endless ladder never does.
function QuestConfig.nextTier(ladder: Ladder, claimed: { [string]: boolean }): Tier?
	local index = 1
	while true do
		local tier = QuestConfig.tierAt(ladder, index)
		if not tier or not claimed[QuestConfig.tierId(ladder, tier)] then
			return tier
		end
		index += 1
	end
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
