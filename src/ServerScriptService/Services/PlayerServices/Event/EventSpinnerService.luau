local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Configs
local EventSpinnerConfig = require(game.ReplicatedStorage.Services.Configs.EventSpinnerConfig)

-- Game Services
local EventSpinnerTicketService = require(game.ServerScriptService.Services.PlayerServices.Event.EventSpinnerTicketService)

-- Game Services
local CashService              = require(game.ServerScriptService.Services.PlayerServices.CashService)

-- Special Rolls Services
local LuckyRollService         = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.LuckyRollService)
local SuperRollService         = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.SuperRollService)
local GuaranteedJackpotService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.GuaranteedJackpotService)

-- Chair Services
local ChairConfig              = require(game.ReplicatedStorage.Services.Configs.ChairConfig)
local ChairCollectionService   = require(game.ServerScriptService.Services.PlayerServices.Chair.ChairCollectionService)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function GiveRewards(player, chosenIndex)
	task.delay(EventSpinnerConfig.SPIN_DURATION, function()
		
		-- Check if player is still available
		if not player then return end
		if player.Parent ~= Players then return end
		
		if chosenIndex == 6 then
			ChairCollectionService.IncrementCollectionAmount(player, "Easter", 1)
		
		elseif chosenIndex == 4 then
			-- GuaranteedJackpotService.IncrementGuaranteedJackpots(player, 1)
			CashService.IncrementCash(player, 100000)
		
		elseif chosenIndex == 1 then
			SuperRollService.IncrementSuperRolls(player, 1)
		
		elseif chosenIndex == 3 then
			LuckyRollService.IncrementLuckyRolls(player, 1)
		
		elseif chosenIndex == 2 then
			CashService.IncrementCash(player, 10000)

		elseif chosenIndex == 5 then
			CashService.IncrementCash(player, 1000)
		end
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Request Event Spinner Purchase Remote Function
local RequestEventSpinnerPurchase_RemoteFunction = game.ReplicatedStorage.RemoteEvents.Event.RequestEventSpinnerPurchase

local function SetUp_RequestEventSpinnerPurchase_RemoteFunction()
	RequestEventSpinnerPurchase_RemoteFunction.OnServerInvoke = function(player) 
	
		-- Validate player
		if not player then 
			return false 
		end
		
		-- Validate player has enough tickets
		if EventSpinnerTicketService.Get_EventSpinnerTickets(player) < EventSpinnerConfig.SPIN_COST then
			return false
		end
		
		-- Deduct tickets
		EventSpinnerTicketService.Increment_EventSpinnerTickets(player, -EventSpinnerConfig.SPIN_COST)
		
		-- Spin the wheel
		local chosenIndex = EventSpinnerConfig.GetRandomRewardIndex()
		GiveRewards(player, chosenIndex)
		
		-- Return result
		return true, chosenIndex
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	SetUp_RequestEventSpinnerPurchase_RemoteFunction()
end
--------------------------------------------------------------------------------------------------------------

return module
