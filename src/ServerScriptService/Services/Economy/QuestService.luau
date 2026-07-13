--!strict
--@title: QuestService
--[[@description:
	Daily quests + play streak. On profile load: rolls a fresh daily set when the
	UTC date moved on, and advances the streak (yesterday -> +1, gap -> reset to
	1). RoundService feeds race results into AddRaceResult; quest rewards
	auto-claim the moment a target is hit, scaled by the streak multiplier
	(QuestConfig.StreakBonusPerDay per consecutive day, capped), and announce via
	the QuestCompleted remote for the client toast. All quest state lives in the
	profile (Quests / Streak), so the panel UI reads it straight off the replica.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local QuestConfig = require(Config.QuestConfig)

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")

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

-- Fresh-day bookkeeping: new quest set + streak advance. Idempotent per day.
local function rollDaily(player: Player)
	local today = todayUTC()

	local quests = DataService:Get(player, "Quests")
	if type(quests) ~= "table" or quests.Day ~= today then
		DataService:Set(player, "Quests", {
			Day = today,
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

-- Credit a set of stat gains (e.g. { races = 1, laps = 3 }) to today's dailies, auto-claiming
-- + paying (streak-scaled) any that hit target, then persisting. The ONE place quest progress
-- is written, so every entry point (races, dev tools, future lobby tasks) shares the same
-- claim/save logic.
local function applyGains(player: Player, gains: { [string]: number })
	if not DataService:GetProfile(player) then
		return
	end
	rollDaily(player) -- may straddle a UTC midnight; re-check before crediting

	local quests = DataService:Get(player, "Quests")
	if type(quests) ~= "table" then
		return
	end
	local progress = table.clone(quests.Progress or {})
	local claimed = table.clone(quests.Claimed or {})
	local changed = false

	local streak = DataService:Get(player, "Streak")
	local streakCount = if type(streak) == "table" then tonumber(streak.Count) or 1 else 1
	local mult = QuestService.streakMultiplier(streakCount)

	for _, quest in QuestConfig.Daily do
		if claimed[quest.id] then
			continue
		end
		local gain = gains[quest.stat] or 0
		if gain <= 0 then
			continue
		end
		progress[quest.id] = math.min(quest.target, (progress[quest.id] or 0) + gain)
		changed = true
		if progress[quest.id] >= quest.target then
			claimed[quest.id] = true
			local reward = math.floor(quest.volts * mult + 0.5)
			DataService:Increment(player, "Coins", reward)
			Network:FireClient("QuestCompleted", player, {
				id = quest.id,
				title = quest.title,
				reward = reward,
				streak = streakCount,
			})
		end
	end

	if changed then
		DataService:Set(player, "Quests", {
			Day = quests.Day,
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

function QuestService:Init()
	Network.getRemoteEvent("QuestCompleted")
end

function QuestService:Start()
	DataService.ProfileLoaded:Connect(function(player)
		rollDaily(player)
	end)
	for _, player in game:GetService("Players"):GetPlayers() do
		if DataService:GetProfile(player) then
			rollDaily(player)
		end
	end
end

return QuestService
