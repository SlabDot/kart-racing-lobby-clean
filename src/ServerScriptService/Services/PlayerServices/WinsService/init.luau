local WinsService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local LeaderStatsService = require(Framework.LeaderStatsService.LeaderStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Constants
local LEADERSTATS_INSTANCE_NAME = "Wins"
local SAVED_DATA_PATH = "Wins"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function UpdateLeaderStats(player)	
	LeaderStatsService.UpdateStats(player, LEADERSTATS_INSTANCE_NAME, WinsService.GetWins(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

function WinsService.OnPlayerAdded(player)
	LeaderStatsService.CreateStats(player, "IntValue", LEADERSTATS_INSTANCE_NAME, 0)
	UpdateLeaderStats(player)
	
	--WinsService.SetWins(player, 0)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

function WinsService.GetWins(player)
	return SavedDataManger.Get(player, SAVED_DATA_PATH)
end

function WinsService.SetWins(player, newAmount)
	SavedDataManger.Set(player, SAVED_DATA_PATH, newAmount)
	UpdateLeaderStats(player)
end

function WinsService.IncrementWins(player, incrementAmount)
	SavedDataManger.Increment(player, SAVED_DATA_PATH, incrementAmount)
	UpdateLeaderStats(player)
end
--------------------------------------------------------------------------------------------------------------

return WinsService
