local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Constants
local STATS_INSTANCE_NAME = "Keys"
local SavedDataPath = "Keys"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function UpdatePlayerStats(player)
	PlayerStatsService.UpdateStats(player, STATS_INSTANCE_NAME, module.GetKeys(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

function module.OnPlayerAdded(player)
	PlayerStatsService.CreateStats(player, "IntValue", STATS_INSTANCE_NAME, 0)
	UpdatePlayerStats(player)
	
	-- module.IncrementKeys(player, 1000)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

function module.GetKeys(player)
	return SavedDataManger.Get(player, SavedDataPath)
end

function module.SetKeys(player, newAmount)
	SavedDataManger.Set(player, SavedDataPath, newAmount)
	UpdatePlayerStats(player)
end

function module.IncrementKeys(player, incrementAmount)
	SavedDataManger.Increment(player, SavedDataPath, incrementAmount)
	UpdatePlayerStats(player)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS With Player UserId

function module.GetKeys_UserId(player_UserId)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return 0 end
	
	return module.GetKeys(player)
end

function module.IncrementKeys_UserId(player_UserId, incrementAmount)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end
	
	module.IncrementKeys(player, incrementAmount)
end
--------------------------------------------------------------------------------------------------------------

return module
