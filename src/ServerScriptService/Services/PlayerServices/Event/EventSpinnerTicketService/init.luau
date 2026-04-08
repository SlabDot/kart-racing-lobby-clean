local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Constants
local STATS_INSTANCE_NAME = "EventSpinnerTickets"
local SavedDataPath = "EventSpinnerTickets"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function UpdatePlayerStats(player)
	PlayerStatsService.UpdateStats(player, STATS_INSTANCE_NAME, module.Get_EventSpinnerTickets(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS
function module.OnPlayerAdded(player)	
	PlayerStatsService.CreateStats(player, "IntValue", STATS_INSTANCE_NAME, 0)
	UpdatePlayerStats(player)
	
	-- module.Increment_EventSpinnerTickets(player, 10000)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

function module.Get_EventSpinnerTickets(player)
	return SavedDataManger.Get(player, SavedDataPath)
end

function module.Set_EventSpinnerTickets(player, newAmount)
	SavedDataManger.Set(player, SavedDataPath, newAmount)
	UpdatePlayerStats(player)
end

function module.Increment_EventSpinnerTickets(player, incrementAmount)
	--warn(player,incrementAmount)
	SavedDataManger.Increment(player, SavedDataPath, incrementAmount)
	UpdatePlayerStats(player)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS with Player UserId

function module.Get_EventSpinnerTickets_UserId(player_UserId)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return 0 end
	
	return module.Get_EventSpinnerTickets(player)
end

function module.Increment_EventSpinnerTickets_UserId(player_UserId, incrementAmount)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end
	
	module.Increment_EventSpinnerTickets(player, incrementAmount)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Event
local EventConfig = require(game.ReplicatedStorage.Services.Configs.EventConfig)
local EventState = game.ReplicatedStorage.EventState

local function IsEventActive()
	return EventState:GetAttribute(EventConfig.Attributes.IS_EVENT_ACTIVE)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Match Completed Bindable Event
local MatchCompleted_BindableEvent = game.ReplicatedStorage.BindableEvents.GameTable.MatchCompleted

local function SetUp_MatchCompleted_BindableEvent()
	MatchCompleted_BindableEvent.Event:Connect(function(GameTable)
		
		-- Check if Event is Active
		if not IsEventActive() then return end
		
		-- Variables from Game Table
		local Player1_UserId = GameTable.Player1_UserId
		local Player2_UserId = GameTable.Player2_UserId
		
		-- Logic
		module.Increment_EventSpinnerTickets_UserId(Player1_UserId)
		module.Increment_EventSpinnerTickets_UserId(Player2_UserId)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	SetUp_MatchCompleted_BindableEvent()
end
--------------------------------------------------------------------------------------------------------------

return module
