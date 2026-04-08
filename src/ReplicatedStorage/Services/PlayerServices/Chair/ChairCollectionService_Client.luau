local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer

-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Chair Services
local ChairUtils = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairUtils)
local KeyService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.KeyService_Client)

-- Bindable Events
local ServerMessage_BindableEvent = game.ReplicatedStorage.BindableEvents.ServerMessage.ServerMessage

-- Remote Functions
local RequestPurchaseChair_Keys_RemoteFunction = game.ReplicatedStorage.RemoteEvents.Chair.RequestPurchaseChair_Keys

-- Remote Events
local RequestChairCrate_RemoteEvent = game.ReplicatedStorage.RemoteEvents.DeveloperProducts.RequestChairCrate

-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local STATS_INSTANCES_FOLDER_NAME = "ChairCollection"
local STATS_INSTANCE_NAME = "_CollectionAmount"

local CHAIR_PRICE = 10   -- 10 Keys
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

local function GetStatsInstance(player, StatsInstanceName)
	if not player then return end                                -- No player

	local playerstats = player:WaitForChild(PLAYERSTATS_FOLDER_NAME)
	if not playerstats then return end                           -- No playerstats

	local Folder = playerstats:WaitForChild(STATS_INSTANCES_FOLDER_NAME)
	if not Folder then return end                                -- No Folder

	local statsInstance = Folder:WaitForChild(StatsInstanceName)
	return statsInstance
end

function module.GetStatsInstance_Chair(player, chairName)
	return GetStatsInstance(player, chairName .. STATS_INSTANCE_NAME)
end

function module.Get_ChairCollectionAmount(player, chairName)
	local statsInstance = module.GetStatsInstance_Chair(player, chairName)
	if not statsInstance then return 0 end

	return statsInstance.Value
end

function module.OwnsChair(player, chairName)
	return module.Get_ChairCollectionAmount(player, chairName) > 0
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.GetChairPrice()
	return CHAIR_PRICE
end

function module.GetTotalCashMultiplier_Chair(player, chairName)
	local collectionAmount = module.Get_ChairCollectionAmount(player, chairName)
	return ChairUtils.GetTotalCashMultiplier_Chair(player, chairName, collectionAmount)
end

function module.GetTotalBonusCashMultiplier_Chair(player, chairName)
	local collectionAmount = module.Get_ChairCollectionAmount(player, chairName)
	return ChairUtils.GetTotalBonusCashMultiplier_Chair(player, chairName, collectionAmount)
end

function module.RequestPurchaseChair_Keys(isPremium)
	local isPremiumPurchase = isPremium == true

	if isPremiumPurchase then
		RequestChairCrate_RemoteEvent:FireServer(true)
		return
	end

	-- Not enough keys
	local keysValue = tonumber(KeyService_Client.Get_Keys(LocalPlayer)) or 0
	if keysValue < CHAIR_PRICE then
		local missingKeysText = ColorConfig.ColorText(CHAIR_PRICE - keysValue, ColorConfig.BAD_COLOR3)
		local keysText = ColorConfig.ColorText("Keys", ColorConfig.KEY_COLOR3)
		local message = "Need " .. missingKeysText ..  " More " .. keysText
		ServerMessage_BindableEvent:Fire(message)
		UISounds.PlaySound_FailedPurchase()

		-- Try to buy a chair crate developer product
		RequestChairCrate_RemoteEvent:FireServer(isPremiumPurchase)
		return
	end

	-- Send Request To Server
	local success, result, chairName = pcall(function()
		return RequestPurchaseChair_Keys_RemoteFunction:InvokeServer()
	end)

	-- Received Results From Server
	if success and result and chairName then

		local currentChairConfig = ChairConfig[chairName]
		if not currentChairConfig then return end

		-- Success
		local totalCashMultiplier = module.GetTotalCashMultiplier_Chair(LocalPlayer, chairName)
		local totalCashMultiplierText = " (" .. totalCashMultiplier .. "x Cash Multiplier)"

		local message = ColorConfig.ColorText("+1 " .. currentChairConfig.DisplayName .. totalCashMultiplierText, ColorConfig.GOOD_COLOR3)

		-- Disable Server Message From ChairCrate. We have Collection Notification Gui Instead
		-- ServerMessage_BindableEvent:Fire(message)
		-- UISounds.PlaySound_ChairShop_SuccessfulPurchase()
	else

		-- Failed
		local message = ColorConfig.ColorText("Failed Purchase", ColorConfig.BAD_COLOR3)
		ServerMessage_BindableEvent:Fire(message)
		UISounds.PlaySound_ChairShop_FailedPurchase()
	end
end
--------------------------------------------------------------------------------------------------------------

return module
