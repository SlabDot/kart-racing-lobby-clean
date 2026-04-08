local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Configs
local OwnerConfig = require(game.ServerScriptService.Services.OwnerConfig)

-- Product Manager
local ProductManager = require(game.ServerScriptService.Framework.SavedData.ProductManager)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Server Super Rolls

local SuperRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.SuperRollService)

local function BoughtSeverSuperRollsLogic(player)
	local allPlayers = Players:GetPlayers()

	for _, currentPlayer in ipairs(allPlayers) do
		SuperRollService.IncrementSuperRolls(currentPlayer, 1)
	end

	local buyer_UserId = player.UserId
	local numberOfRolls = #allPlayers

	game.ReplicatedStorage.RemoteEvents.ServerMessage.ServerSuperRollsMessage:FireAllClients(buyer_UserId, numberOfRolls)
end

local function SetUp_RequestServerSuperRolls()
	game.ReplicatedStorage.RemoteEvents.DeveloperProducts.RequestServerSuperRolls.OnServerEvent:Connect(function(player)
		
		-- Is Owner
		if OwnerConfig.IsOwner(player) then
			BoughtSeverSuperRollsLogic(player)
			return
		end
		
		ProductManager.ProductPurchaseRequested(player, 3529966237)
	end)
end

local function SetUp_PlayerBoughtServerSuperRolls()
	game.ReplicatedStorage.BindableEvents.DeveloperProducts.PlayerBoughtServerSuperRolls.Event:Connect(function(player)
		BoughtSeverSuperRollsLogic(player)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Server Jackpots

local GuaranteedJackpotService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.GuaranteedJackpotService)

local function BoughtSeverJackpotsLogic(player)
	local allPlayers = Players:GetPlayers()
	
	for _, currentPlayer in ipairs(allPlayers) do
		GuaranteedJackpotService.IncrementGuaranteedJackpots(currentPlayer, 1)
	end

	local buyer_UserId = player.UserId
	local numberOfRolls = #allPlayers
	
	game.ReplicatedStorage.RemoteEvents.ServerMessage.ServerJackpotsMessage:FireAllClients(buyer_UserId, numberOfRolls)
end

local function SetUp_RequestServerJackpots()
	game.ReplicatedStorage.RemoteEvents.DeveloperProducts.RequestServerJackpots.OnServerEvent:Connect(function(player)
		
		-- Is Owner
		--if OwnerConfig.IsOwner(player) then
		--	BoughtSeverJackpotsLogic(player)
		--	return
		--end
		
		ProductManager.ProductPurchaseRequested(player, 3529966859)
	end)
end

local function SetUp_PlayerBoughtServerJackpots()
	game.ReplicatedStorage.BindableEvents.DeveloperProducts.PlayerBoughtServerJackpots.Event:Connect(function(player)
		BoughtSeverJackpotsLogic(player)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	
	-- Server Super Rolls
	SetUp_RequestServerSuperRolls()
	SetUp_PlayerBoughtServerSuperRolls()
	
	-- Server Jackpots
	SetUp_RequestServerJackpots()
	SetUp_PlayerBoughtServerJackpots()
end
--------------------------------------------------------------------------------------------------------------


return module
