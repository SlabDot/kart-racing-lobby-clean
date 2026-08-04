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
local function payAndAnnounce(player: Player, quest: QuestConfig.Quest, streakCount: number): number
	local mult = QuestService.streakMultiplier(streakCount)
	local reward = math.floor(quest.volts * mult + 0.5)
	DataService:Increment(player, "Coins", reward)
	Analytics.earnedVolts(player, reward, AnalyticsConfig.Transaction.QuestReward, quest.id)
	Network:FireClient("QuestCompleted", player, {
		id = quest.id,
		title = quest.title,
		reward = reward,
		streak = streakCount,
	})
	return reward
end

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

	for _, id in quests.Set do
		local quest = QuestConfig.get(id)
		if not quest or claimed[id] then
			continue
		end
		local gain = gains[quest.stat] or 0
		if gain <= 0 then
			continue
		end
		progress[id] = math.min(quest.target, (progress[id] or 0) + gain)
		changed = true
		if progress[id] >= quest.target then
			claimed[id] = true
			payAndAnnounce(player, quest, streakCount)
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
	return table.concat(lines, "\n")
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
	progress[id] = quest.target
	claimed[id] = true
	payAndAnnounce(player, quest, streakCountOf(player))
	DataService:Set(player, "Quests", { Day = quests.Day, Set = quests.Set, Progress = progress, Claimed = claimed })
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
	progress[id] = math.clamp(math.floor(amount), 0, quest.target)
	if progress[id] >= quest.target and not claimed[id] then
		claimed[id] = true
		payAndAnnounce(player, quest, streakCountOf(player))
	end
	DataService:Set(player, "Quests", { Day = quests.Day, Set = quests.Set, Progress = progress, Claimed = claimed })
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
	end)
	for _, player in Players:GetPlayers() do
		if DataService:GetProfile(player) then
			rollDaily(player)
		end
	end

	-- Sitting in the lobby produces no gains, so without this a player who crosses UTC midnight keeps
	-- yesterday's set (and loses the streak advance) until they race or rejoin. rollDaily is idempotent
	-- per day, so a coarse tick is enough.
	task.spawn(function()
		local day = todayUTC()
		while true do
			task.wait(30)
			if todayUTC() ~= day then
				day = todayUTC()
				for _, player in Players:GetPlayers() do
					if DataService:GetProfile(player) then
						rollDaily(player)
					end
				end
			end
		end
	end)
end

return QuestService
