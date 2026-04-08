local SuperRollService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Constants
local SUPER_ROLLS_STATS_INSTANCE_NAME = "SuperRolls"
local SuperRolls_SavedDataPath = "SuperRolls"

local BOUGHT_SUPER_ROLL_BEFORE_STATS_INSTANCE_NAME = "BoughtSuperRollBefore"
local BoughtSuperRollBefore_SavedDataPath = "BoughtSuperRollBefore"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function UpdatePlayerStats(player)	
	PlayerStatsService.UpdateStats(player, SUPER_ROLLS_STATS_INSTANCE_NAME, SuperRollService.GetSuperRolls(player))
	PlayerStatsService.UpdateStats(player, BOUGHT_SUPER_ROLL_BEFORE_STATS_INSTANCE_NAME, SuperRollService.BoughtSuperRollBefore(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

function SuperRollService.OnPlayerAdded(player)
	PlayerStatsService.CreateStats(player, "IntValue", SUPER_ROLLS_STATS_INSTANCE_NAME, 0)
	PlayerStatsService.CreateStats(player, "BoolValue", BOUGHT_SUPER_ROLL_BEFORE_STATS_INSTANCE_NAME, false)
	
	UpdatePlayerStats(player)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

function SuperRollService.GetSuperRolls(player)
	return SavedDataManger.Get(player, SuperRolls_SavedDataPath)
end

function SuperRollService.SetSuperRolls(player, newAmount)
	SavedDataManger.Set(player, SuperRolls_SavedDataPath, newAmount)
	UpdatePlayerStats(player)
end

function SuperRollService.IncrementSuperRolls(player, incrementAmount)
	SavedDataManger.Increment(player, SuperRolls_SavedDataPath, incrementAmount)
	UpdatePlayerStats(player)
end

function SuperRollService.BoughtSuperRollBefore(player)
	return SavedDataManger.Get(player, BoughtSuperRollBefore_SavedDataPath)
end

function SuperRollService.SetBoughtSuperRollBefore(player, newBoolValue)
	SavedDataManger.Set(player, BoughtSuperRollBefore_SavedDataPath, newBoolValue)
	UpdatePlayerStats(player)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS With Player UserId

function SuperRollService.GetSuperRolls_UserId(player_UserId)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return 0 end

	return SuperRollService.GetSuperRolls(player)
end

function SuperRollService.IncrementSuperRolls_UserId(player_UserId, incrementAmount)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end
	
	SuperRollService.IncrementSuperRolls(player, incrementAmount)
end
--------------------------------------------------------------------------------------------------------------

return SuperRollService
