local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local PlayerDecisionEnum = Enums.PlayerDecisionEnum

-- Services
local SuperRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.SuperRollService)
local FriendsTrackerService = require(game.ServerScriptService.Services.PlayerServices.FriendsTrackerService)

-- Configs
local DailyQuestConfig = require(game.ReplicatedStorage.Services.Configs.DailyQuestConfig)

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Constants
local STATS_INSTANCES_FOLDER_NAME = "DailyQuest"

local LAST_RESET_SIN = "LastReset"

local FRIEND_DUELS_SIN = "FriendDuels"
local PLAY_TIME_START_SIN = "PlayTimeStart"
local MATCHES_PLAYED_SIN = "MatchesPlayed"

local RECEIVED_REWARD_SIN = "ReceivedReward"

-- Saved Data Path
local SavedDataPath = "DailyQuest"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function GetSavedDataPath(statsInstanceName)
	return SavedDataPath .. "." .. statsInstanceName
end

local function UpdateStatsInstance(player, statsInstanceName)
	PlayerStatsService.UpdateStats(player, statsInstanceName, module.Get(player, statsInstanceName), STATS_INSTANCES_FOLDER_NAME)
end

local function UpdatePlayerStats(player)
	UpdateStatsInstance(player, LAST_RESET_SIN)
	UpdateStatsInstance(player, FRIEND_DUELS_SIN)
	UpdateStatsInstance(player, PLAY_TIME_START_SIN)
	UpdateStatsInstance(player, MATCHES_PLAYED_SIN)
	UpdateStatsInstance(player, RECEIVED_REWARD_SIN)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

local function ResetLogic(player)
	local currentTime = os.time()
	local lastMidnight = currentTime - (currentTime % DailyQuestConfig.ResetInterval)
	local playerLastReset = module.Get(player, LAST_RESET_SIN)
	
	-- It's a new day for the player
	if playerLastReset < lastMidnight then
		
		module.Set(player, LAST_RESET_SIN, currentTime)
		
		module.Set(player, FRIEND_DUELS_SIN, 0)
		module.Set(player, MATCHES_PLAYED_SIN, 0)
		
		module.Set(player, RECEIVED_REWARD_SIN, 0) -- false
	end
	
	-- Reset play time start
	module.Set(player, PLAY_TIME_START_SIN, Utils.Now())
end

function module.OnPlayerAdded(player)
	
	local function CreateStatsInstance(player, statsInstanceName)
		PlayerStatsService.CreateStats(player, "IntValue", statsInstanceName, 0, STATS_INSTANCES_FOLDER_NAME)
	end
	
	-- Create Stats Instances
	CreateStatsInstance(player, LAST_RESET_SIN)
	CreateStatsInstance(player, FRIEND_DUELS_SIN)
	CreateStatsInstance(player, PLAY_TIME_START_SIN)
	CreateStatsInstance(player, MATCHES_PLAYED_SIN)
	CreateStatsInstance(player, RECEIVED_REWARD_SIN)
	
	-- Update Player Stats
	UpdatePlayerStats(player)
	
	ResetLogic(player)
	
	-- Testing
	--module.Set(player, FRIEND_DUELS_SIN, 1)
	--module.Set(player, MATCHES_PLAYED_SIN, 5)
	--module.Set(player, PLAY_TIME_START_SIN, Utils.Now() - DailyQuestConfig.Quests.PlayTime.Goal + 3)
	--module.Set(player, RECEIVED_REWARD_SIN, 0) -- false
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

function module.Get(player, statsInstanceName)
	return SavedDataManger.Get(player, GetSavedDataPath(statsInstanceName))
end

function module.Set(player, statsInstanceName, newAmount)
	SavedDataManger.Set(player, GetSavedDataPath(statsInstanceName), newAmount)
	UpdateStatsInstance(player, statsInstanceName)
end

function module.Increment(player, statsInstanceName, incrementAmount)
	SavedDataManger.Increment(player, GetSavedDataPath(statsInstanceName), incrementAmount)
	UpdateStatsInstance(player, statsInstanceName)
end
------------------------------------------------------------------------------------------------------



------------------------------------------------------------------------------------------------------
local function CompletedAMatch_UserId(player_UserId)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end
	
	if module.Get(player, MATCHES_PLAYED_SIN) >= DailyQuestConfig.Quests.MatchesPlayed.Goal then return end
	module.Increment(player, MATCHES_PLAYED_SIN)
end

local function CompletedAFriendDuel_UserId(player1_UserId, player2_UserId)
	local player1 = Players:GetPlayerByUserId(player1_UserId)
	if not player1 then return end
	
	local player2 = Players:GetPlayerByUserId(player2_UserId)
	if not player2 then return end
	
	if not FriendsTrackerService.AreFriends(player1, player2) then return end 
	
	if module.Get(player1, FRIEND_DUELS_SIN) < DailyQuestConfig.Quests.FriendDuels.Goal then 
		module.Increment(player1, FRIEND_DUELS_SIN) 
	end
	
	if module.Get(player2, FRIEND_DUELS_SIN) < DailyQuestConfig.Quests.FriendDuels.Goal then 
		module.Increment(player2, FRIEND_DUELS_SIN) 
	end
end


-- Match Completed Bindable Event
local MatchCompleted_BindableEvent = game.ReplicatedStorage.BindableEvents.GameTable.MatchCompleted

local function SetUp_MatchCompleted_BindableEvent()
	MatchCompleted_BindableEvent.Event:Connect(function(GameTable)

		-- Variables from Game Table
		local Player1_UserId = GameTable.Player1_UserId
		local Player2_UserId = GameTable.Player2_UserId
		
		local Player1_Decision = GameTable.Player1_Decision
		local Player2_Decision = GameTable.Player2_Decision
		
		-- Chose split
		if Player1_Decision == PlayerDecisionEnum.SPLIT then CompletedAMatch_UserId(Player1_UserId) end
		if Player2_Decision == PlayerDecisionEnum.SPLIT then CompletedAMatch_UserId(Player2_UserId) end
		
		-- Played with friend
		CompletedAFriendDuel_UserId(Player1_UserId, Player2_UserId)
	end)
end
------------------------------------------------------------------------------------------------------



------------------------------------------------------------------------------------------------------
-- Request Claim Reward Remote Event
local RequestClaimReward_RemoteEvent = game.ReplicatedStorage.RemoteEvents.DailyQuest.RequestClaimReward

local function SetUp_RequestClaimReward_RemoteEvent()
	RequestClaimReward_RemoteEvent.OnServerEvent:Connect(function(player)

		-- Validate Player
		if not player then return end 

		-- Received reward already
		if module.Get(player, RECEIVED_REWARD_SIN) >= 1 then return end

		-- Validate completed quests
		if module.Get(player, FRIEND_DUELS_SIN) < DailyQuestConfig.Quests.FriendDuels.Goal then return end
		if module.Get(player, MATCHES_PLAYED_SIN) < DailyQuestConfig.Quests.MatchesPlayed.Goal then return end
		if Utils.Now() < module.Get(player, PLAY_TIME_START_SIN) + DailyQuestConfig.Quests.PlayTime.Goal then return end

		-- Give reward
		SuperRollService.IncrementSuperRolls(player)
		module.Increment(player, RECEIVED_REWARD_SIN)
	end)
end

------------------------------------------------------------------------------------------------------



------------------------------------------------------------------------------------------------------
function module.Initialize()
	
	SetUp_MatchCompleted_BindableEvent()
	
	SetUp_RequestClaimReward_RemoteEvent()
end
------------------------------------------------------------------------------------------------------

return module
