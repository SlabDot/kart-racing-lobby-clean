local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Constants
local STATS_INSTANCE_NAME = "LuckyRolls"
local SavedDataPath = "LuckyRolls"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS
local function UpdatePlayerStats(player)
	PlayerStatsService.UpdateStats(player, STATS_INSTANCE_NAME, module.GetLuckyRolls(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

function module.OnPlayerAdded(player)
	PlayerStatsService.CreateStats(player, "IntValue", STATS_INSTANCE_NAME, 0)
	UpdatePlayerStats(player)
	
	-- module.IncrementLuckyRolls(player, 1)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS
function module.GetLuckyRolls(player)
	return SavedDataManger.Get(player, SavedDataPath)
end

function module.SetLuckyRolls(player, newAmount)
	SavedDataManger.Set(player, SavedDataPath, newAmount)
	UpdatePlayerStats(player)
end

function module.IncrementLuckyRolls(player, incrementAmount)
	SavedDataManger.Increment(player, SavedDataPath, incrementAmount)
	UpdatePlayerStats(player)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS With Player UserId
function module.GetLuckyRolls_UserId(player_UserId)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return 0 end
	
	return module.GetLuckyRolls(player)
end

function module.IncrementLuckyRolls_UserId(player_UserId, incrementAmount)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end
	
	module.IncrementLuckyRolls(player, incrementAmount)
end
--------------------------------------------------------------------------------------------------------------


return module
