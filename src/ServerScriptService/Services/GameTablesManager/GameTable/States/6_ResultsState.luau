local State = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")

local CollectionService = game:GetService("CollectionService")

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum
local PlayerDecisionEnum = Enums.PlayerDecisionEnum
local PlayerResultsEnum = Enums.PlayerResultsEnum

-- GameTable Utils
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)
local GameTableService = require(script.Parent.Parent.GameTableService)

-- Game Services
local CashService = require(game.ServerScriptService.Services.PlayerServices.CashService)
local WinService = require(game.ServerScriptService.Services.PlayerServices.WinsService)
local WinStreakService = require(game.ServerScriptService.Services.PlayerServices.WinStreakService)
local SuperRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.SuperRollService)

-- Chair Services
local KeyService = require(game.ServerScriptService.Services.PlayerServices.Chair.KeyService)

-- Stats Service
local GoldTableStatsService = require(game.ServerScriptService.Services.PlayerServices.GoldTableStatsService)

-- Profiles
local RevengeProfileManager = require(game.ServerScriptService.Services.RevengeProfileManager)

-- New Player Services
local BounceCheckService = require(game.ServerScriptService.Services.PlayerServices.BounceCheckService)
local StarterQuestService = require(game.ServerScriptService.Services.PlayerServices.StarterQuestService)

-- CustomEventService
local CustomEventService = require(game.ServerScriptService.Services.CustomEventService)

-- Remote Events
local MatchResultMessage_RemoteEvent = game.ReplicatedStorage.RemoteEvents.ServerMessage.MatchResultMessage

-- Constants
local COUNT_DOWN_CONNECTION_KEY = "Results_CountDown_Connection"

local PLAYER1_RESULTS_ATTRIBUTE = "Player1_Results"
local PLAYER2_RESULTS_ATTRIBUTE = "Player2_Results"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- CALCULATE RESULTS

function setLost(userId)
	local lostPlayer = Players:GetPlayerByUserId(userId)
	lostPlayer:SetAttribute("Stealer",true)
	task.delay(1,function()
		lostPlayer:SetAttribute("Stealer",false)
	end)
end

local function DetermineResults(GameTable)
	if GameTable.Player1_Decision == PlayerDecisionEnum.SPLIT and GameTable.Player2_Decision == PlayerDecisionEnum.SPLIT then
		GameTable.Player1_Result = PlayerResultsEnum.SUCCESSFUL_SPLIT
		GameTable.Player2_Result = PlayerResultsEnum.SUCCESSFUL_SPLIT
	
	elseif GameTable.Player1_Decision == PlayerDecisionEnum.STEAL and GameTable.Player2_Decision == PlayerDecisionEnum.STEAL then
		GameTable.Player1_Result = PlayerResultsEnum.FAILED_STEAL
		GameTable.Player2_Result = PlayerResultsEnum.FAILED_STEAL
		
	elseif GameTable.Player1_Decision == PlayerDecisionEnum.STEAL and GameTable.Player2_Decision == PlayerDecisionEnum.SPLIT then
		GameTable.Player1_Result = PlayerResultsEnum.SUCCESSFUL_STEAL
		GameTable.Player2_Result = PlayerResultsEnum.FAILED_SPLIT
		
		--setLost(GameTable.Player1_UserId)

	elseif GameTable.Player1_Decision == PlayerDecisionEnum.SPLIT and GameTable.Player2_Decision == PlayerDecisionEnum.STEAL then
		GameTable.Player1_Result = PlayerResultsEnum.FAILED_SPLIT
		GameTable.Player2_Result = PlayerResultsEnum.SUCCESSFUL_STEAL
		
		--setLost(GameTable.Player2_UserId)
	end
	
	-- Replicate Results To Clients
	GameTable.Model:SetAttribute(PLAYER1_RESULTS_ATTRIBUTE, GameTable.Player1_Result)
	GameTable.Model:SetAttribute(PLAYER2_RESULTS_ATTRIBUTE, GameTable.Player2_Result) 
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- LOG CUSTOM EVENT - COMPLETED GAME

local function LogCustomEvent_CompletedGame(GameTable)
	local player = Players:GetPlayerByUserId(GameTable.Player1_UserId)
	if not player then return end

	CustomEventService.LogCustomEvent_CompletedGame(
		player,
		GameTable.Player1_Decision,
		GameTable.Player2_Decision,
		GameTable.Player1_AppliedSuperRoll,
		GameTable.Player2_AppliedSuperRoll,
		GameTable.ChosenPrize
	)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function TrackGoldTableStats(GameTable)
	if GameTable:IsGoldTable() then
		GoldTableStatsService.Set_HasPlayedAtGoldTable_UserId(GameTable.Player1_UserId, true)
		GoldTableStatsService.Set_HasPlayedAtGoldTable_UserId(GameTable.Player2_UserId, true)
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Fire Match Completed Bindable Event
local MatchCompleted_BindableEvent = game.ReplicatedStorage.BindableEvents.GameTable.MatchCompleted

local function Fire_MatchCompleted_BindableEvent(GameTable)
	MatchCompleted_BindableEvent:Fire(GameTable)	
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- REVENGE PROFILES

local function CreatePlayerRevengeProfile(player_UserId, player_Result, opponent_UserId, chosenPrize, finalCashAmount)
	
	-- Remove previous revenge profile if it exists
	RevengeProfileManager.RemoveProfile(player_UserId)
	
	-- Create new revenge profile if the player was stolen from
	if player_Result == PlayerResultsEnum.FAILED_SPLIT or player_Result == PlayerResultsEnum.FAILED_STEAL then
		RevengeProfileManager.CreateProfile(player_UserId, player_Result, opponent_UserId, chosenPrize, finalCashAmount)
	end
end

local function CreateRevengeProfiles(GameTable)
	CreatePlayerRevengeProfile(GameTable.Player1_UserId, GameTable.Player1_Result, GameTable.Player2_UserId, GameTable.ChosenPrize, GameTable:GetFinalCashAmount())
	CreatePlayerRevengeProfile(GameTable.Player2_UserId, GameTable.Player2_Result, GameTable.Player1_UserId, GameTable.ChosenPrize, GameTable:GetFinalCashAmount())
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- GAME REWARD LOGIC

local function GivePlayerRewards(player_UserId, player_Result, player_AppliedSuperRoll, finalCashAmount)
	local player = Players:GetPlayerByUserId(player_UserId)
	if player == nil then return end
	
	
	
	-- Successful Split
	if player_Result == PlayerResultsEnum.SUCCESSFUL_SPLIT then
		CashService.IncrementCash(player, finalCashAmount / 2)
		WinService.IncrementWins(player)
		WinStreakService.IncrementWinStreak(player)
		
		-- New players
		BounceCheckService.Update_RecievedBounceCheckReward(player)
		StarterQuestService.HandleSuccessfulSplit(player)
	
	-- Successful Steal
	elseif player_Result == PlayerResultsEnum.SUCCESSFUL_STEAL then
		CashService.IncrementCash(player, finalCashAmount)
		WinService.IncrementWins(player)
		WinStreakService.IncrementWinStreak(player)
		
		-- New players
		BounceCheckService.Update_RecievedBounceCheckReward(player)
		StarterQuestService.HandleSuccessfulSteal(player)
		
	-- Failed Split or Failed Steal
	else
		WinStreakService.ResetWinStreak(player)
	end
	
	-- Get a key for completing a game
	KeyService.IncrementKeys(player)
	
	-- Used super roll
	if player_AppliedSuperRoll then
		-- Currently deducting Super Roll at the start of Decision State
		-- SuperRollService.IncrementSuperRolls(player, -1)
	end
end

local function GiveRewards(GameTable)
	
	-- Cache all the data in local variables in case a player leaves	
	local player1_UserId = GameTable.Player1_UserId
	local player2_UserId = GameTable.Player2_UserId
	
	local player1_Result = GameTable.Player1_Result
	local player2_Result = GameTable.Player2_Result
	
	local player1_AppliedSuperRoll = GameTable.Player1_AppliedSuperRoll
	local player2_AppliedSuperRoll = GameTable.Player2_AppliedSuperRoll
	
	local finalCashAmount = GameTable:GetFinalCashAmount()
	
	task.delay(GameTableConfig.CAMERA_ZOOM_IN_DURATION, function()
		GivePlayerRewards(player1_UserId, player1_Result, player1_AppliedSuperRoll, finalCashAmount)
		GivePlayerRewards(player2_UserId, player2_Result, player2_AppliedSuperRoll, finalCashAmount)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- SEND MATCH RESULT MESSAGE

local function SendPlayerMatchResultMessage(player_UserId, player_Result, opponent_UserId, finalCashAmount)
	local player = Players:GetPlayerByUserId(player_UserId)
	if player == nil then return end
	
	MatchResultMessage_RemoteEvent:FireClient(player, player_Result, opponent_UserId, finalCashAmount)
end

local function SendMatchResultMessages(GameTable)
	
	-- Cache all the data in local variables in case a player leaves	
	local player1_UserId = GameTable.Player1_UserId
	local player2_UserId = GameTable.Player2_UserId

	local player1_Result = GameTable.Player1_Result
	local player2_Result = GameTable.Player2_Result

	local player1_AppliedSuperRoll = GameTable.Player1_AppliedSuperRoll
	local player2_AppliedSuperRoll = GameTable.Player2_AppliedSuperRoll
	
	local finalCashAmount = GameTable:GetFinalCashAmount()
	
	task.delay(GameTableConfig.CAMERA_ZOOM_IN_DURATION + GameTableConfig.CAMERA_ZOOM_OUT_DURATION, function()
		SendPlayerMatchResultMessage(player1_UserId, player1_Result, player2_UserId, finalCashAmount)
		SendPlayerMatchResultMessage(player2_UserId, player2_Result, player1_UserId, finalCashAmount)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = GameTableStateEnum.RESULTS

function State.OnInitialize(GameTable)
	
	GameTable.Player1_Result = nil
	GameTable.Player2_Result = nil
	
	GameTable.Model:SetAttribute(PLAYER1_RESULTS_ATTRIBUTE, "")
	GameTable.Model:SetAttribute(PLAYER2_RESULTS_ATTRIBUTE, "") 
	
	-- Initialize Count Down Connection
	GameTable[COUNT_DOWN_CONNECTION_KEY] = nil
end

function State.OnEnter(GameTable)
	
	-- Determine Results
	DetermineResults(GameTable)
	
	-- Log Custom Event
	LogCustomEvent_CompletedGame(GameTable)
	
	-- Create Revenge Profiles
	CreateRevengeProfiles(GameTable)
	
	-- Fire Match Completed Event
	Fire_MatchCompleted_BindableEvent(GameTable)
	
	-- After A Delay, Reward Players
	GiveRewards(GameTable)
	
	-- After A Delay, Send Match Result Messages To Both Players
	SendMatchResultMessages(GameTable)
	
	-- Lock Seats
	GameTable:_toggleSeatLock(true)
	
	-- Count Down Connection
	local onComplete = function()		
		GameTable:ChangeState(GameTableStateEnum.COMPLETION)
	end
	GameTableService.StartCountdown(GameTable, COUNT_DOWN_CONNECTION_KEY, GameTableConfig.RESULTS_WAIT_TIME, nil, onComplete)
end

function State.OnExit(GameTable)

	-- Unlock Seats
	GameTable:_toggleSeatLock(false)
	
	-- Disconnect Count Down Connection
	GameTable:Disconnect(COUNT_DOWN_CONNECTION_KEY)
end
--------------------------------------------------------------------------------------------------------------


return State
