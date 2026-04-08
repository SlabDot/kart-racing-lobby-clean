local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)
local ProductManager = require(Framework.SavedData.ProductManager)

-- Configs
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)
local Chair_LootTableConfig = require(game.ReplicatedStorage.Services.Configs.Chair_LootTableConfig)

-- Chair Services
local ChairUtils = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairUtils)
local KeyService = require(game.ServerScriptService.Services.PlayerServices.Chair.KeyService)

-- Bindable Events
local GainedChair_BindableEvent = game.ServerScriptService.Services.PlayerServices.Chair.ChairCollectionService.GainedChair

-- Remote Events
local GainedChair_RemoteEvent = game.ReplicatedStorage.RemoteEvents.Chair.GainedChair

-- Constants
local STATS_INSTANCES_FOLDER_NAME = "ChairCollection"
local STATS_INSTANCE_NAME = "_CollectionAmount"

local SavedDataPath = "ChairCollection"

local CHAIR_PRICE = 10   -- 10 Keys
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function GetStatsInstanceName_Chair(chairName)
	return chairName .. STATS_INSTANCE_NAME
end

local function GetSavedDataPath_Chair(chairName)
	return SavedDataPath .. "." .. chairName
end

local function UpdateStatsInstance(player, chairName)
	if not ChairConfig[chairName] then return end
	
	PlayerStatsService.UpdateStats(
		player, 
		GetStatsInstanceName_Chair(chairName), 
		module.GetCollectionAmount(player, chairName),
		STATS_INSTANCES_FOLDER_NAME
	)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

function module.OnPlayerAdded(player)
	
	-- Create all Stats Instances and update them
	for chairName, chairConfig in pairs(ChairConfig) do
		PlayerStatsService.CreateStats(player, "IntValue", GetStatsInstanceName_Chair(chairName), 0, STATS_INSTANCES_FOLDER_NAME)
		UpdateStatsInstance(player, chairName)
	end
	
	-- Reset Everything
	--for chairName, chairConfig in pairs(ChairConfig) do
	--	module.SetCollectionAmount(player, chairName, 0)
	--end
	--KeyService.IncrementKeys(player, 1000)
	
	-- Give chair To Person who felt scammed by the Event
	local playerId = 2615292121
	if player.UserId == playerId then
		if module.GetCollectionAmount(player, "Gaming") == 0 then
			module.IncrementCollectionAmount(player, "Gaming", 1)
		end
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

function module.GetCollectionAmount(player, chairName)
	if not ChairConfig[chairName] then return 0 end
	
	return SavedDataManger.Get(player, GetSavedDataPath_Chair(chairName))
end

function module.SetCollectionAmount(player, chairName, newAmount)
	if not ChairConfig[chairName] then return end
	
	SavedDataManger.Set(player, GetSavedDataPath_Chair(chairName), newAmount)
	UpdateStatsInstance(player, chairName)
end

function module.IncrementCollectionAmount(player, chairName, incrementAmount)
	if not ChairConfig[chairName] then return end
	
	SavedDataManger.Increment(player, GetSavedDataPath_Chair(chairName), incrementAmount)
	UpdateStatsInstance(player, chairName)
	
	-- Let other server scripts know player gained a chair
	GainedChair_BindableEvent:Fire(player, chairName)
	
	-- Let client know they gained chair
	GainedChair_RemoteEvent:FireClient(player, chairName)
end

function module.OwnsChair(player, chairName)
	if not ChairConfig[chairName] then return false end
	
	return module.GetCollectionAmount(player, chairName) > 0
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS With Player UserId

function module.GetCollectionAmount_UserId(player_UserId, chairName)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return 0 end
	
	return module.GetCollectionAmount(player, chairName)
end

function module.IncrementCollectionAmount_UserId(player_UserId, chairName, incrementAmount)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end	
	
	module.IncrementCollectionAmount(player, chairName, incrementAmount)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Completing Chair Crate purchase with Keys
local function Handle_RequestPurchaseChair_Keys_RemoteFunction()
	game.ReplicatedStorage.RemoteEvents.Chair.RequestPurchaseChair_Keys.OnServerInvoke = function(player)

		-- Validate player
		if not player then 
			return false 
		end

		-- Validate Keys
		if KeyService.GetKeys(player) < CHAIR_PRICE then 
			return false
		end

		-- Purchase successful
		KeyService.IncrementKeys(player, -CHAIR_PRICE)

		-- Choose a chair
		local chosenChairName = Chair_LootTableConfig.GetRandomLoot(Chair_LootTableConfig.NormalTable)

		-- Increment it
		module.IncrementCollectionAmount(player, chosenChairName, 1)

		-- Return results
		return true, chosenChairName
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local OwnerConfig = require(game.ServerScriptService.Services.OwnerConfig)

-- Prompting Chair Crate Developer Product Purchase
local function Handle_RequestChairCrate_RemoteEvent()
	game.ReplicatedStorage.RemoteEvents.DeveloperProducts.RequestChairCrate.OnServerEvent:Connect(function(player,isPremium)	
		
		-- Is Owner
		if OwnerConfig.IsOwner(player) then
			-- Choose a chair
			
			local chosenChairName = Chair_LootTableConfig.GetRandomLoot(Chair_LootTableConfig.NormalTable)

			-- Increment it
			module.IncrementCollectionAmount(player, chosenChairName, 1)

			-- Fire event to let player know
			game.ReplicatedStorage.RemoteEvents.ServerMessage.SuccessfullyBoughtChairCrateMessage:FireClient(player, chosenChairName)
			return 
		end
		
		local productId = isPremium and 3555607882 or 3528707732
		ProductManager.ProductPurchaseRequested(player, productId)
	end)
end

-- Completing Chair Crate Purchase as a Developer Product
local function Handle_PlayerBoughtChairCrate_BindableEvent()
	game.ReplicatedStorage.BindableEvents.DeveloperProducts.PlayerBoughtChairCrate.Event:Connect(function(player, isPremium)
		
		-- Choose a chair
		local chairTable = isPremium and Chair_LootTableConfig.PremiumTable or Chair_LootTableConfig.NormalTable
		--warn(isPremium,chairTable)
		local chosenChairName = Chair_LootTableConfig.GetRandomLoot(chairTable)

		-- Increment it
		module.IncrementCollectionAmount(player, chosenChairName, 1)
		
		-- Fire event to let player know
		game.ReplicatedStorage.RemoteEvents.ServerMessage.SuccessfullyBoughtChairCrateMessage:FireClient(player, chosenChairName)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	
	-- Completing Chair Crate purchase with Keys
	Handle_RequestPurchaseChair_Keys_RemoteFunction()
	
	-- Prompting Chair Crate Developer Product Purchase
	Handle_RequestChairCrate_RemoteEvent()
	
	-- Completing Chair Crate Purchase as a Developer Product
	Handle_PlayerBoughtChairCrate_BindableEvent()
end
--------------------------------------------------------------------------------------------------------------


return module
