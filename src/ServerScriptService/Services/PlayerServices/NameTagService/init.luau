local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Config
local NameTagConfig = require(game.ReplicatedStorage.Services.Configs.NameTagConfig)

-- Game Services
local CashService = require(game.ServerScriptService.Services.PlayerServices.CashService)
local GuaranteedJackpotService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.GuaranteedJackpotService)
local SuperRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.SuperRollService)
local LuckyRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.LuckyRollService)

-- Funnel Service
local FunnelService = require(game.ServerScriptService.Services.FunnelService)

-- Bindable Events
local NameTagLevelUpdated_BinableEvent = script.NameTagLevelUpdated

-- Remote Functions
local RequestNameTagUpgrade_RemoteFunction = game.ReplicatedStorage.RemoteEvents.Shop.RequestNameTagUpgrade

-- Constants
local LEVEL_STATS_INSTANCE_NAME = "NameTag_Level"
local NameTag_Level_SavedDataPath = "NameTag_Level"
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function UpdatePlayerStats(player)
	PlayerStatsService.UpdateStats(player, LEVEL_STATS_INSTANCE_NAME, module.GetLevel(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

function module.OnPlayerAdded(player)
	PlayerStatsService.CreateStats(player, "IntValue", LEVEL_STATS_INSTANCE_NAME, 0)
	UpdatePlayerStats(player)
	
	-- module.SetLevel(player, 0)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS
function module.GetLevel(player)
	return SavedDataManger.Get(player, NameTag_Level_SavedDataPath)
end

function module.SetLevel(player, newLevel)
	SavedDataManger.Set(player, NameTag_Level_SavedDataPath, newLevel)
	UpdatePlayerStats(player)
end

function module.IncrementLevel(player, incrementAmount)
	SavedDataManger.Increment(player, NameTag_Level_SavedDataPath, incrementAmount)
	UpdatePlayerStats(player)
end

function module.GetLuckBoost(player)
	local currentNameTagConfig = NameTagConfig[module.GetLevel(player)]
	if not currentNameTagConfig then
		return 0
	end
	return currentNameTagConfig.LuckBoost
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()

	-- Connect To Request Name Tag Upgrade Remote Function
	RequestNameTagUpgrade_RemoteFunction.OnServerInvoke = function(player)
		
		-- Validate player
		if not player then 
			return false 
		end
		
		-- Validate player level
		local currentLevel = module.GetLevel(player)
		if currentLevel >= #NameTagConfig then 
			return false 
		end
		
		-- Validate player cash
		local upgradedNameTagConfig = NameTagConfig[currentLevel + 1]
		local upgradePrice = upgradedNameTagConfig.Price
		if CashService.GetCash(player) < upgradePrice then 
			return false 
		end
		
		-- Upgrade
		module.IncrementLevel(player, 1)
		
		-- Subtract cash
		CashService.IncrementCash(player, -upgradePrice, true)
		
		-- Fire Bindable Event
		NameTagLevelUpdated_BinableEvent:Fire(player, module.GetLevel(player))
		
		-- Funnel Log
		FunnelService.HandleFunnel_NameTagUpgrade(player, module.GetLevel(player))
		
		-- Reward Special Rolls
		if upgradedNameTagConfig.GuaranteedJackpots then
			GuaranteedJackpotService.IncrementGuaranteedJackpots(player, upgradedNameTagConfig.GuaranteedJackpots)
		end
		
		if upgradedNameTagConfig.SuperRolls then
			SuperRollService.IncrementSuperRolls(player, upgradedNameTagConfig.SuperRolls)
		end
		
		if upgradedNameTagConfig.LuckyRolls then
			LuckyRollService.IncrementLuckyRolls(player, upgradedNameTagConfig.LuckyRolls)
		end
		
		return true
	end
end
--------------------------------------------------------------------------------------------------------------


return module
