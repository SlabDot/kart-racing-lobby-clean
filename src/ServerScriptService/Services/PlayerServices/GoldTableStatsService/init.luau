local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Constants
local HAS_PLAYED_AT_GOLD_TABLE_STATS_INSTANCE_NAME = "HasPlayedAtGoldTable"
local HasPlayedAtGoldTable_SavedDataPath = "HasPlayedAtGoldTable"

local GOLD_TABLE_TAG = "GoldTable"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS
local function UpdatePlayerStats(player)
	PlayerStatsService.UpdateStats(player, HAS_PLAYED_AT_GOLD_TABLE_STATS_INSTANCE_NAME, module.Get_HasPlayedAtGoldTable(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

function module.OnPlayerAdded(player)
	PlayerStatsService.CreateStats(player, "BoolValue", HAS_PLAYED_AT_GOLD_TABLE_STATS_INSTANCE_NAME, false)
	UpdatePlayerStats(player)

	-- module.Set_HasPlayedAtGoldTable(player, false)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS
function module.Get_HasPlayedAtGoldTable(player)
	return SavedDataManger.Get(player, HasPlayedAtGoldTable_SavedDataPath)
end

function module.Set_HasPlayedAtGoldTable(player, newValue)
	SavedDataManger.Set(player, HasPlayedAtGoldTable_SavedDataPath, newValue)
	UpdatePlayerStats(player)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS With Player UserId
function module.Get_HasPlayedAtGoldTable_UserId(player_UserId)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return false end
	
	return module.Get_HasPlayedAtGoldTable(player)
end

function module.Set_HasPlayedAtGoldTable_UserId(player_UserId, newValue)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end
	
	module.Set_HasPlayedAtGoldTable(player, newValue)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Match Completed Bindable Event
local MatchCompleted_BindableEvent = game.ReplicatedStorage.BindableEvents.GameTable.MatchCompleted

local function SetUp_MatchCompleted_BindableEvent()
	MatchCompleted_BindableEvent.Event:Connect(function(GameTable)
		
		-- Not a gold table
		if not CollectionService:HasTag(GameTable.Model, GOLD_TABLE_TAG) then return end

		-- Variables from Game Table
		local Player1_UserId = GameTable.Player1_UserId
		local Player2_UserId = GameTable.Player2_UserId

		-- Logic
		module.Set_HasPlayedAtGoldTable_UserId(Player1_UserId, true)
		module.Set_HasPlayedAtGoldTable_UserId(Player2_UserId, true)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	SetUp_MatchCompleted_BindableEvent()
end
--------------------------------------------------------------------------------------------------------------

return module
