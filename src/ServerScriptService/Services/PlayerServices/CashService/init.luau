local CashService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players            = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local LeaderStatsService = require(Framework.LeaderStatsService.LeaderStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Constants
local STATS_INSTANCE_NAME = "Cash"
local SavedDataPath = "Cash"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function UpdateLeaderStats(player)	
	LeaderStatsService.UpdateStats(player, STATS_INSTANCE_NAME, CashService.GetCash(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoving FUNCTIONS

function CashService.OnPlayerAdded(player)
	LeaderStatsService.CreateStats(player, "IntValue", STATS_INSTANCE_NAME, 0)
	UpdateLeaderStats(player)
	
	-- CashService.SetCash(player, 0)
	-- CashService.IncrementCash(player, 99999999999999)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

function CashService.GetCash(player)
	return SavedDataManger.Get(player, SavedDataPath)
end

function CashService.SetCash(player, newAmount)
	newAmount = math.round(newAmount)
	
	SavedDataManger.Set(player, SavedDataPath, newAmount)
	UpdateLeaderStats(player)
end

function CashService.IncrementCash(player, incrementAmount, Untouch)
	--[[if not Untouch then
		if MarketplaceService:UserOwnsGamePassAsync(player.UserId, game.ReplicatedStorage.IDs.x2Cash.Value) then
			incrementAmount *= 2
		end
		if MarketplaceService:UserOwnsGamePassAsync(player.UserId, game.ReplicatedStorage.IDs.VIPassID.Value) then
			incrementAmount *= 2
		end
	end]]
	
	
	incrementAmount = math.round(incrementAmount)
	
	SavedDataManger.Increment(player, SavedDataPath, incrementAmount, Untouch)
	UpdateLeaderStats(player)
end
--------------------------------------------------------------------------------------------------------------

return CashService
