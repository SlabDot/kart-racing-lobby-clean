local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Constants
local STATS_INSTANCE_NAME = "GuaranteedJackpots"
local SavedDataPath = "GuaranteedJackpots"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS
local function UpdatePlayerStats(player)
	PlayerStatsService.UpdateStats(player, STATS_INSTANCE_NAME, module.GetGuaranteedJackpots(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

function module.OnPlayerAdded(player)
	PlayerStatsService.CreateStats(player, "IntValue", STATS_INSTANCE_NAME, 0)
	UpdatePlayerStats(player)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS
function module.GetGuaranteedJackpots(player)
	return SavedDataManger.Get(player, SavedDataPath)
end

function module.SetGuaranteedJackpots(player, newAmount)
	SavedDataManger.Set(player, SavedDataPath, newAmount)
	UpdatePlayerStats(player)
end

function module.IncrementGuaranteedJackpots(player, incrementAmount)
	SavedDataManger.Increment(player, SavedDataPath, incrementAmount)
	UpdatePlayerStats(player)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS With Player UserId
function module.GetGuaranteedJackpots_UserId(player_UserId)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return 0 end

	return module.GetGuaranteedJackpots(player)
end

function module.IncrementGuaranteedJackpots_UserId(player_UserId, incrementAmount)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end

	module.IncrementGuaranteedJackpots(player, incrementAmount)
end
--------------------------------------------------------------------------------------------------------------

return module
