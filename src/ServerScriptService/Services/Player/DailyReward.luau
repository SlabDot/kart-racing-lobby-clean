-- 5-day mixed-reward streak. Money or LuckyBlock per day.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local DataStoreService = game:GetService("DataStoreService")
local DataUtil = require(game.ServerScriptService.Lib.DataUtil)
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local DailyReward = {}

local DAY_IN_SECONDS = 86400
local dailyStore = DataStoreService:GetDataStore("DailyRewards_V2")

local REWARDS = {
	[1] = { Type = "Money", Value = 5000, Display = "$5,000" },
	[2] = { Type = "LuckyBlock", Value = "Rare", Display = "Rare Lucky Block" },
	[3] = { Type = "LuckyBlock", Value = "Epic", Display = "Epic Lucky Block" },
	[4] = { Type = "Money", Value = 250000, Display = "$250,000" },
	[5] = { Type = "LuckyBlock", Value = "Mythic", Display = "Mythic Lucky Block!" },
}

local checkDailyFunc
local claimDailyEvent
local notify
local giveLuckyBlock

local function loadData(userId)
	local raw, ok = DataUtil.safeGet(dailyStore, "Player_" .. userId)
	if ok and type(raw) == "table" then return raw end
	return { LastClaim = 0, Streak = 1 }
end

local function nextStreakValue(streak)
	local n = streak + 1
	if n > 5 then n = 1 end
	return n
end

function DailyReward.Init()
	checkDailyFunc = Remotes.CheckDailyReward
	claimDailyEvent = Remotes.ClaimDailyReward
	-- Generic notification remote (authored elsewhere — not declared in Remotes).
	notify = ReplicatedStorage:FindFirstChild("ShowNotification")
		or ReplicatedStorage:FindFirstChild("Notify")
end

function DailyReward.Start()
	-- Late-bind the lucky block bindable (ProductHandler creates it on Init).
	giveLuckyBlock = ServerScriptService:WaitForChild("GiveLuckyBlockTool", 10)

	if checkDailyFunc then
		checkDailyFunc.OnServerInvoke = function(player)
			local data = loadData(player.UserId)
			local elapsed = os.time() - data.LastClaim
			local nextStreak = nextStreakValue(data.Streak)

			if elapsed >= DAY_IN_SECONDS then
				if elapsed >= (DAY_IN_SECONDS * 2) and data.LastClaim ~= 0 then
					data.Streak = 1; nextStreak = 2
				end
				return {
					isReady = true,
					streak = data.Streak,
					reward = REWARDS[data.Streak].Display,
					nextStreak = nextStreak,
					nextReward = REWARDS[nextStreak].Display,
				}
			else
				return {
					isReady = false,
					streak = data.Streak,
					reward = REWARDS[data.Streak].Display,
					timeRemaining = DAY_IN_SECONDS - elapsed,
				}
			end
		end
	end

	if claimDailyEvent then
		claimDailyEvent.OnServerEvent:Connect(function(player)
			local data = loadData(player.UserId)
			local elapsed = os.time() - data.LastClaim
			if elapsed < DAY_IN_SECONDS then
				if notify then notify:FireClient(player, "Your daily reward isn't ready yet!") end
				return
			end
			if elapsed >= (DAY_IN_SECONDS * 2) and data.LastClaim ~= 0 then data.Streak = 1 end

			local reward = REWARDS[data.Streak]
			if reward.Type == "Money" then
				local leaderstats = player:FindFirstChild("leaderstats")
				local money = leaderstats and (leaderstats:FindFirstChild("Money") or leaderstats:FindFirstChild("Cash"))
				if money then money.Value += reward.Value end
			elseif reward.Type == "LuckyBlock" then
				if giveLuckyBlock then giveLuckyBlock:Invoke(player, reward.Value) end
			end

			DataUtil.safeSet(dailyStore, "Player_" .. player.UserId, {
				LastClaim = os.time(),
				Streak = nextStreakValue(data.Streak),
			})

			if notify then notify:FireClient(player, "Claimed Day " .. data.Streak .. ": " .. reward.Display) end
		end)
	end
end

return DailyReward
