--!strict
--@title: QuestService
--[[@description:
	Daily quests + play streak. On profile load: rolls a fresh daily SET (a random
	QuestConfig.DailyCount subset of QuestConfig.Pool, stat-diverse, always including one race quest)
	when the UTC date moved on, and advances the streak (yesterday -> +1, gap -> reset to 1).
	RoundService feeds race results into AddRaceResult; every other source calls AddProgress (see
	QuestConfig for the stat -> feeder table). Quest rewards auto-claim the moment a target is hit,
	scaled by the streak multiplier (QuestConfig.StreakBonusPerDay per consecutive day, capped), and
	announce via the QuestCompleted remote for the client toast. All quest state lives in the profile
	(Quests { Day, Set, Progress, Claimed } / Streak), so the panel/sidebar UIs read it straight off
	the replica. Status/Snapshot/Dev* back the /task chat commands and the admin panel's Quests tab.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local QuestConfig = require(Config.QuestConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Analytics = Import("Analytics")

local QuestService = {}

local function todayUTC(): string
	return os.date("!%Y-%m-%d") :: any
end

local function yesterdayUTC(): string
	return os.date("!%Y-%m-%d", os.time() - 86400) :: any
end

-- Streak multiplier for `count` consecutive days (day 1 = x1.0).
function QuestService.streakMultiplier(count: number): number
	local bonus = math.max(0, count - 1) * (QuestConfig.StreakBonusPerDay or 0)
	return 1 + math.min(bonus, QuestConfig.StreakBonusCap or math.huge)
end

-- The stats RoundService/Match feed. Everything else in the pool is reachable in the lobby, which is
-- why the roll seeds one of these deliberately (below) rather than letting chance decide.
local RACE_STATS = { races = true, laps = true, wins = true }

-- Roll a day's set: a random DailyCount subset of the Pool, preferring DISTINCT stats (so a typical
-- set is one race / one spend / one playtime rather than three lap quests), then filling from the
-- leftovers if the pool has fewer stats than slots. Exactly ONE pick is a race quest: this is a
-- racing game, so a set that never mentions racing reads as broken, but the hub place has no round
-- loop, so a set that is mostly racing is a set a solo player can't finish.
local function rollSet(): { string }
	local pool = QuestConfig.Pool
	local count = math.min(QuestConfig.DailyCount or 3, #pool)

	local order: { number } = {}
	for i = 1, #pool do
		order[i] = i
	end
	for i = #order, 2, -1 do
		local j = math.random(i)
		order[i], order[j] = order[j], order[i]
	end

	local ids: { string } = {}
	local usedStats: { [string]: boolean } = {}
	for _, idx in order do
		if RACE_STATS[pool[idx].stat] then
			for stat in RACE_STATS do
				usedStats[stat] = true
			end
			table.insert(ids, pool[idx].id)
			break
		end
	end
	for _, idx in order do
		if #ids >= count then
			break
		end
		local q = pool[idx]
		if not usedStats[q.stat] then
			usedStats[q.stat] = true
			table.insert(ids, q.id)
		end
	end
	for _, idx in order do
		if #ids >= count then
			break
		end
		local id = pool[idx].id
		if not table.find(ids, id) then
			table.insert(ids, id)
		end
	end
	return ids
end

local function streakCountOf(player: Player): number
	local streak = DataService:Get(player, "Streak")
	return if type(streak) == "table" then math.max(1, tonumber(streak.Count) or 1) else 1
end

-- Fresh-day bookkeeping: new quest set + streak advance. Idempotent per day. Also migrates a legacy
-- Quests table that has no Set (old shape) by rolling one.
local function rollDaily(player: Player)
	local today = todayUTC()

	local quests = DataService:Get(player, "Quests")
	local needsRoll = type(quests) ~= "table"
		or quests.Day ~= today
		or type(quests.Set) ~= "table"
		or #quests.Set == 0
	if needsRoll then
		DataService:Set(player, "Quests", {
			Day = today,
			Set = rollSet(),
			Progress = {},
			Claimed = {},
		})
	end

	local streak = DataService:Get(player, "Streak")
	local count = if type(streak) == "table" then tonumber(streak.Count) or 0 else 0
	local lastDay = if type(streak) == "table" then streak.LastDay else nil
	if lastDay ~= today then
		count = if lastDay == yesterdayUTC() then count + 1 else 1
		DataService:Set(player, "Streak", { Count = count, LastDay = today })
	end
end

-- Pay a completed quest's (streak-scaled) reward and announce it. The ONE place a claim pays out, so
-- the race feed and the dev commands reward identically.
local function payAndAnnounce(player: Player, quest: QuestConfig.Quest, streakCount: number, before: number?): number
	local mult = QuestService.streakMultiplier(streakCount)
	local reward = math.floor(quest.volts * mult + 0.5)
	DataService:Increment(player, "Coins", reward)
	Analytics.earnedVolts(player, reward, AnalyticsConfig.Transaction.QuestReward, quest.id)
	-- `before` is where the bar STOOD, so the toast can run it to the end instead of opening full. The
	-- gain that finishes a quest is rarely 1 (a race pays three laps at once), and a card that fills from
	-- the wrong place is the one thing about it a player can catch.
	Network:FireClient("QuestCompleted", player, {
		id = quest.id,
		title = quest.title,
		reward = reward,
		streak = streakCount,
		target = quest.target,
		before = math.clamp(before or quest.target, 0, quest.target),
	})
	return reward
end

-- LIFETIME LADDERS ───────────────────────────────────────────────────────────

-- Four of the seven stats were already lifetime counters before quests existed, kept by the leaderboards
-- and RoundService. Mirroring them into a second tally would mean two numbers that disagree the first
-- time one write lands and the other doesn't, so a ladder reads whichever field actually owns its stat
-- and only the remaining three accumulate in `Lifetime`.
local NATIVE_LIFETIME: { [string]: string } = {
	races = "Races",
	wins = "Wins",
	laps = "Laps",
	playtime = "Playtime", -- SECONDS in the profile; the ladder is written in minutes
}

local function lifetimeOf(player: Player, stat: string): number
	local native = NATIVE_LIFETIME[stat]
	if native then
		local value = tonumber(DataService:Get(player, native)) or 0
		return if stat == "playtime" then math.floor(value / 60) else value
	end
	local totals = DataService:Get(player, "Lifetime")
	return if type(totals) == "table" then tonumber(totals[stat]) or 0 else 0
end

local function bumpLifetime(player: Player, gains: { [string]: number })
	local totals = DataService:Get(player, "Lifetime")
	local next = if type(totals) == "table" then table.clone(totals) else {}
	local changed = false
	for stat, amount in gains do
		if not NATIVE_LIFETIME[stat] and amount > 0 then
			next[stat] = (tonumber(next[stat]) or 0) + amount
			changed = true
		end
	end
	if changed then
		DataService:Set(player, "Lifetime", next)
	end
end

-- A spray won here belongs to ONE kart, which is the `kartId` scope KartShopService.GrantSkin takes.
-- Writing OwnedKartSkins here instead was a second grant path, and the one that never logged where
-- the spray came from.
local function grantSpray(player: Player, kartId: string, sprayId: string): boolean
	return Import("KartShopService").GrantSkin(player, sprayId, AnalyticsConfig.RewardSource.Quest, kartId)
end

-- Pay one ladder step. Deliberately NOT streak-scaled: the streak exists to reward showing up daily and
-- a lifetime step is a one-off, so multiplying it would just pay whoever happened to cross 50 wins on a
-- long streak several times what it pays anyone else.
local function payAchievement(player: Player, ladder: QuestConfig.Ladder, tier: QuestConfig.Tier, before: number)
	local id = QuestConfig.tierId(ladder, tier)
	if tier.volts > 0 then
		DataService:Increment(player, "Coins", tier.volts)
		Analytics.earnedVolts(player, tier.volts, AnalyticsConfig.Transaction.QuestReward, id)
	end
	local spray = if tier.spray and tier.sprayKart then tier.spray else nil
	if spray then
		grantSpray(player, tier.sprayKart :: string, spray)
	end
	-- The wheel lands in the backpack UNSPUN: opening it is the payoff, and a step that rolled it for
	-- you would spend the reveal on a toast nobody was looking at. Lazily imported — InventoryService
	-- credits the "crates" stat back through this module.
	local crateQty = if tier.crate then math.max(1, tier.crateQty or 1) else 0
	if tier.crate and crateQty > 0 then
		Import("InventoryService"):AddItem(player, tier.crate, crateQty, AnalyticsConfig.RewardSource.Quest)
	end
	-- A RENTAL is a token, so it is granted like the wheel above rather than through Grants: which
	-- ability it turns out to be is rolled here, from what this player does not own.
	local rented: string? = nil
	if tier.rental then
		local rental = tier.rental :: any
		rented = Import("TempAbilityService").rollRental(player, rental.rarity)
		if rented then
			Import("InventoryService"):AddTempAbility(
				player, rented, math.floor(rental.minutes * 60), AnalyticsConfig.RewardSource.Quest)
		end
	end
	Network:FireClient("QuestCompleted", player, {
		id = id,
		title = QuestConfig.ladderTitle(ladder, tier),
		reward = tier.volts,
		spray = spray,
		sprayKart = tier.sprayKart,
		crate = tier.crate,
		crateQty = if crateQty > 0 then crateQty else nil,
		rental = rented,
		rentalMinutes = if rented and tier.rental then tier.rental.minutes else nil,
		achievement = true,
		target = tier.target,
		before = math.clamp(before, 0, tier.target),
	})
end

-- Walk every ladder and claim whatever the player's lifetime totals have earned.
--
-- The first pass on a profile is a BASELINE, not a payday: these stats have been counting since the
-- account's first race, so an existing player satisfies most of the ladder the moment it ships. Closing
-- those steps silently keeps the panel honest (it still shows 87/150) without cashing years of play in
-- one login. QuestConfig.GrantRetroactive turns that off and pays the backlog instead.
local function evaluateAchievements(player: Player)
	if not DataService:GetProfile(player) then
		return
	end
	local claimedRaw = DataService:Get(player, "Achievements")
	local claimed = if type(claimedRaw) == "table" then table.clone(claimedRaw) else {}
	local baselined = DataService:Get(player, "AchievementsBaselined") == true
	local silent = not baselined and not QuestConfig.GrantRetroactive
	local changed = false

	-- CLAIMED FIRST, PAID AFTER (docs/economy-security.md, "claim before you grant"). Paying inside the
	-- loop meant the profile still read UNCLAIMED across every yield payAchievement can take — the crate
	-- grant goes through InventoryService — so anything that re-entered here in that window (a gain
	-- landing from another feeder) saw the same step unclaimed, and paid and announced it a second time.
	local earned: { { ladder: QuestConfig.Ladder, tier: QuestConfig.Tier, before: number } } = {}

	for _, ladder in QuestConfig.Achievements do
		local have = lifetimeOf(player, ladder.stat)
		local index = 1
		while true do
			local tier = QuestConfig.tierAt(ladder, index)
			-- Targets only climb, so the first unmet one ends this ladder — which is also what stops the
			-- walk on an endless ladder, where tierAt never runs out.
			if not tier or have < tier.target then
				break
			end
			local id = QuestConfig.tierId(ladder, tier)
			if not claimed[id] then
				claimed[id] = true
				changed = true
				if not silent then
					-- A step's bar starts at the PREVIOUS step's target, which is where the panel row draws it.
					local prev = QuestConfig.tierAt(ladder, index - 1)
					table.insert(earned, { ladder = ladder, tier = tier, before = if prev then prev.target else 0 })
				end
			end
			index += 1
		end
	end

	if changed then
		DataService:Set(player, "Achievements", claimed)
	end
	if not baselined then
		DataService:Set(player, "AchievementsBaselined", true)
	end

	for _, step in earned do
		payAchievement(player, step.ladder, step.tier, step.before)
	end
end

QuestService.EvaluateAchievements = evaluateAchievements

-- Credit a set of stat gains (e.g. { races = 1, laps = 3 }) to today's dailies, auto-claiming
-- + paying any that hit target, then persisting. The ONE place stat gains are applied, so every
-- entry point (races, dev tools) shares the same claim/save logic.
local function applyGains(player: Player, gains: { [string]: number })
	if not DataService:GetProfile(player) then
		return
	end
	rollDaily(player) -- may straddle a UTC midnight; re-check before crediting

	local quests = DataService:Get(player, "Quests")
	if type(quests) ~= "table" or type(quests.Set) ~= "table" then
		return
	end
	local progress = table.clone(quests.Progress or {})
	local claimed = table.clone(quests.Claimed or {})
	local changed = false
	local streakCount = streakCountOf(player)

	-- Collected, not paid on the spot: the claim has to reach the profile BEFORE anything that can yield
	-- (see evaluateAchievements). Paying inside the loop left every completion unclaimed on the profile
	-- until the Set below, so a gain arriving in that window completed the same quest again.
	local finished: { { quest: QuestConfig.Quest, before: number } } = {}

	for _, id in quests.Set do
		local quest = QuestConfig.get(id)
		if not quest or claimed[id] then
			continue
		end
		local gain = gains[quest.stat] or 0
		if gain <= 0 then
			continue
		end
		local was = progress[id] or 0
		progress[id] = math.min(quest.target, was + gain)
		changed = true
		if progress[id] >= quest.target then
			claimed[id] = true
			table.insert(finished, { quest = quest, before = was })
		end
	end

	if changed then
		DataService:Set(player, "Quests", {
			Day = quests.Day,
			Set = quests.Set,
			Progress = progress,
			Claimed = claimed,
		})
	end

	for _, done in finished do
		payAndAnnounce(player, done.quest, streakCount, done.before)
	end

	-- Lifetime ladders ride the same gains. The four native counters are bumped by their own owners
	-- (RoundService, PlaytimeService), which may land just AFTER this call for the race that triggered
	-- it — so a step can be a race late. It self-heals: the next gain, the 30s tick and the next login
	-- all re-evaluate, and claiming is idempotent.
	bumpLifetime(player, gains)
	evaluateAchievements(player)
end

-- Credit a single quest stat ("races" / "laps" / "wins"). Public so any system — a match server,
-- a lobby/training hook, or a dev command — can advance dailies; persists + auto-claims + pays.
function QuestService.AddProgress(player: Player, stat: string, amount: number?)
	applyGains(player, { [stat] = math.max(0, tonumber(amount) or 1) })
end

-- Apply one race's outcome to the player's dailies. `entry` is a scoreAndAward result row.
function QuestService.AddRaceResult(player: Player, entry: any)
	applyGains(player, {
		races = 1,
		laps = math.max(0, tonumber(entry.lap) or 0),
		wins = if entry.won then 1 else 0,
	})
end

-- DEV / ADMIN ----------------------------------------------------------------
-- These back the /task commands (AdminCommands). All go through the same profile shape + claim path
-- as the race feed, so testing them exercises the real system rather than a shortcut.

-- A readable snapshot of the player's current dailies + streak for the console.
function QuestService.Status(player: Player): string
	if not DataService:GetProfile(player) then
		return string.format("%s: no profile loaded", player.Name)
	end
	rollDaily(player)
	local quests = DataService:Get(player, "Quests")
	local streak = DataService:Get(player, "Streak")
	local streakCount = if type(streak) == "table" then tonumber(streak.Count) or 0 else 0
	local progress = if type(quests) == "table" then quests.Progress or {} else {}
	local claimed = if type(quests) == "table" then quests.Claimed or {} else {}

	local lines = { string.format(
		"%s tasks (day %s, streak x%.2f):",
		player.Name,
		if type(quests) == "table" then tostring(quests.Day) else "?",
		QuestService.streakMultiplier(math.max(1, streakCount))
	) }
	if type(quests) == "table" and type(quests.Set) == "table" then
		for slot, id in quests.Set do
			local quest = QuestConfig.get(id)
			if quest then
				table.insert(lines, string.format(
					"  [%d] %s %-8s %s — %d/%d%s (+%d⚡)",
					slot, quest.icon, id, quest.title,
					math.min(quest.target, tonumber(progress[id]) or 0), quest.target,
					if claimed[id] then " ✓DONE" else "", quest.volts
				))
			end
		end
	end
	local claimedTiers = DataService:Get(player, "Achievements")
	claimedTiers = if type(claimedTiers) == "table" then claimedTiers else {}
	table.insert(lines, "  -- lifetime --")
	for _, ladder in QuestConfig.Achievements do
		local tier = QuestConfig.nextTier(ladder, claimedTiers :: any)
		if tier then
			table.insert(lines, string.format(
				"  %s %-9s %s — %d/%d (+%d⚡%s)",
				ladder.icon, ladder.stat, QuestConfig.ladderTitle(ladder, tier),
				lifetimeOf(player, ladder.stat), tier.target, tier.volts,
				if tier.spray then ` +{tier.spray} on {tier.sprayKart}` else ""
			))
		else
			table.insert(lines, string.format("  %s %-9s ✓ ladder complete", ladder.icon, ladder.stat))
		end
	end
	return table.concat(lines, "\n")
end

-- Wipe every ladder claim and re-baseline (dev). With GrantRetroactive off this closes the steps the
-- player already satisfies WITHOUT paying, which is exactly the state a fresh install would be in;
-- `pay` forces the backlog to pay out instead, for testing the reward path.
function QuestService.DevResetAchievements(player: Player, pay: boolean?)
	if not DataService:GetProfile(player) then
		return
	end
	DataService:Set(player, "Achievements", {})
	DataService:Set(player, "AchievementsBaselined", pay == true)
	evaluateAchievements(player)
end

-- Set a lifetime total outright (dev), then re-evaluate. Only the three stats QuestService owns can be
-- written here; races/wins/laps/playtime belong to their own services and are left alone.
function QuestService.DevSetLifetime(player: Player, stat: string, amount: number): boolean
	if not DataService:GetProfile(player) or NATIVE_LIFETIME[stat] then
		return false
	end
	local totals = DataService:Get(player, "Lifetime")
	local next = if type(totals) == "table" then table.clone(totals) else {}
	next[stat] = math.max(0, math.floor(amount))
	DataService:Set(player, "Lifetime", next)
	evaluateAchievements(player)
	return true
end

export type SnapshotQuest = {
	id: string, icon: string, title: string, desc: string, stat: string,
	target: number, have: number, claimed: boolean, volts: number,
}
export type Snapshot = {
	userId: number, name: string, day: string,
	streak: number, multiplier: number, quests: { SnapshotQuest },
}

-- The same view as Status, structured, for the admin panel's Quests tab (AdminActions relays it over
-- AdminQuestState). Nobody's profile but your own replicates, so the panel cannot read this itself.
function QuestService.Snapshot(player: Player): Snapshot?
	if not DataService:GetProfile(player) then
		return nil
	end
	rollDaily(player)
	local quests = DataService:Get(player, "Quests")
	local streak = DataService:Get(player, "Streak")
	local streakCount = math.max(1, streakCountOf(player))
	local progress = if type(quests) == "table" then quests.Progress or {} else {}
	local claimed = if type(quests) == "table" then quests.Claimed or {} else {}

	local rows: { SnapshotQuest } = {}
	if type(quests) == "table" and type(quests.Set) == "table" then
		for _, id in quests.Set do
			local quest = QuestConfig.get(id)
			if quest then
				table.insert(rows, {
					id = quest.id, icon = quest.icon, title = quest.title, desc = quest.desc,
					stat = quest.stat, target = quest.target, volts = quest.volts,
					have = math.min(quest.target, tonumber(progress[id]) or 0),
					claimed = claimed[id] == true,
				})
			end
		end
	end
	return {
		userId = player.UserId,
		name = player.DisplayName,
		day = if type(quests) == "table" then tostring(quests.Day) else "?",
		streak = if type(streak) == "table" then tonumber(streak.Count) or 0 else 0,
		multiplier = QuestService.streakMultiplier(streakCount),
		quests = rows,
	}
end

-- Today's rolled set, in slot order.
function QuestService.SetIds(player: Player): { string }
	if not DataService:GetProfile(player) then
		return {}
	end
	rollDaily(player)
	local quests = DataService:Get(player, "Quests")
	if type(quests) == "table" and type(quests.Set) == "table" then
		return table.clone(quests.Set)
	end
	return {}
end

-- Turn what a dev typed into a quest id: nothing -> the first unclaimed quest, a slot number -> that
-- position in today's set, otherwise the id itself. Nobody should have to read an id off the console
-- and type it back, so every Dev* entry point takes a token rather than a bare id.
function QuestService.ResolveId(player: Player, token: string?): string?
	local ids = QuestService.SetIds(player)
	local slot = tonumber(token)
	if slot then
		return ids[math.floor(slot)]
	end
	if token then
		return if table.find(ids, token) then token else nil
	end
	local quests = DataService:Get(player, "Quests")
	local claimed = if type(quests) == "table" then quests.Claimed or {} else {}
	for _, id in ids do
		if not claimed[id] then
			return id
		end
	end
	return nil
end

-- Force one of today's quests to complete (progress -> target, pay + announce). Returns false if the
-- id isn't in today's set or is already claimed.
function QuestService.DevComplete(player: Player, id: string): boolean
	if not DataService:GetProfile(player) then
		return false
	end
	rollDaily(player)
	local quests = DataService:Get(player, "Quests")
	local quest = QuestConfig.get(id)
	if not (quest and type(quests) == "table" and type(quests.Set) == "table" and table.find(quests.Set, id)) then
		return false
	end
	local claimed = table.clone(quests.Claimed or {})
	if claimed[id] then
		return false
	end
	local progress = table.clone(quests.Progress or {})
	local was = tonumber(progress[id]) or 0
	progress[id] = quest.target
	claimed[id] = true
	DataService:Set(player, "Quests", { Day = quests.Day, Set = quests.Set, Progress = progress, Claimed = claimed })
	payAndAnnounce(player, quest, streakCountOf(player), was) -- claim first, exactly as the real feed does
	return true
end

-- Set one of today's quests to a raw progress value; if it reaches target it claims + pays like the
-- real feed. Returns false if the id isn't in today's set.
function QuestService.DevSetProgress(player: Player, id: string, amount: number): boolean
	if not DataService:GetProfile(player) then
		return false
	end
	rollDaily(player)
	local quests = DataService:Get(player, "Quests")
	local quest = QuestConfig.get(id)
	if not (quest and type(quests) == "table" and type(quests.Set) == "table" and table.find(quests.Set, id)) then
		return false
	end
	local progress = table.clone(quests.Progress or {})
	local claimed = table.clone(quests.Claimed or {})
	local was = tonumber(progress[id]) or 0
	progress[id] = math.clamp(math.floor(amount), 0, quest.target)
	local completed = progress[id] >= quest.target and not claimed[id]
	if completed then
		claimed[id] = true
	end
	DataService:Set(player, "Quests", { Day = quests.Day, Set = quests.Set, Progress = progress, Claimed = claimed })
	if completed then
		payAndAnnounce(player, quest, streakCountOf(player), was) -- claim first, exactly as the real feed does
	end
	return true
end

-- Clear today's progress/claims, KEEPING the current set (retest the same quests). `reroll` swaps in
-- a fresh random set instead.
function QuestService.DevReset(player: Player, reroll: boolean?)
	if not DataService:GetProfile(player) then
		return
	end
	local quests = DataService:Get(player, "Quests")
	local set = if not reroll and type(quests) == "table" and type(quests.Set) == "table" and #quests.Set > 0
		then quests.Set
		else rollSet()
	DataService:Set(player, "Quests", { Day = todayUTC(), Set = set, Progress = {}, Claimed = {} })
end

-- Force the streak count (dev), stamped as played today so the multiplier takes effect immediately.
function QuestService.DevSetStreak(player: Player, count: number)
	if not DataService:GetProfile(player) then
		return
	end
	DataService:Set(player, "Streak", { Count = math.max(0, math.floor(count)), LastDay = todayUTC() })
end

function QuestService:Init()
	Network.getRemoteEvent("QuestCompleted")
end

function QuestService:Start()
	local Players = game:GetService("Players")

	DataService.ProfileLoaded:Connect(function(player)
		rollDaily(player)
		evaluateAchievements(player) -- also the baseline pass for a profile that predates the ladders
	end)
	for _, player in Players:GetPlayers() do
		if DataService:GetProfile(player) then
			rollDaily(player)
			evaluateAchievements(player)
		end
	end

	-- Sitting in the lobby produces no gains, so without this a player who crosses UTC midnight keeps
	-- yesterday's set (and loses the streak advance) until they race or rejoin. rollDaily is idempotent
	-- per day, so a coarse tick is enough.
	task.spawn(function()
		local day = todayUTC()
		while true do
			task.wait(30)
			local rolled = todayUTC() ~= day
			if rolled then
				day = todayUTC()
			end
			for _, player in Players:GetPlayers() do
				if DataService:GetProfile(player) then
					if rolled then
						rollDaily(player)
					end
					-- Every tick, not just on the day flip: the native lifetime counters are written by
					-- other services, so nothing would otherwise notice a step being crossed until the
					-- player's next quest gain.
					evaluateAchievements(player)
				end
			end
		end
	end)
end

return QuestService
