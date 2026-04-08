--------------------------------------------------------------------------------------------------------------
-- DataManager
local DataManager = require(script.Parent.Parent.SavedDataManager)

-- Super Roll
local SuperRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.SuperRollService)
local PlayerBoughtSpecialRoll_BindableEvent = game.ReplicatedStorage.BindableEvents.GameTable.PlayerBoughtSpecialRoll

-- Guaranteed Jackpot
local GuaranteedJackpotService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.GuaranteedJackpotService)

-- Revenge
local PlayerBoughtRevenge_BindableEvent = game.ReplicatedStorage.BindableEvents.DeveloperProducts.PlayerBoughtRevenge

-- Spinner Ticket
local EventSpinnerTicketService = require(game.ServerScriptService.Services.PlayerServices.Event.EventSpinnerTicketService) 
--------------------------------------------------------------------------------------------------------------


return {
	-- [Deverloper Product ID] = function() which awards the product
			
	-- Buy Super Roll
	[3513052936] = function(receiptInfo, player, profile)
		SuperRollService.IncrementSuperRolls(player, 1)
		SuperRollService.SetBoughtSuperRollBefore(player, true)
		PlayerBoughtSpecialRoll_BindableEvent:Fire(player)
	end,
	
	-- Buy Guaranteed Jackpot
	[3519874988] = function(receiptInfo, player, profile)
		GuaranteedJackpotService.IncrementGuaranteedJackpots(player, 1)
		PlayerBoughtSpecialRoll_BindableEvent:Fire(player)
	end,
	
	-- Buy Revenge [1]
	[3515559803] = function(receiptInfo, player, profile)
		PlayerBoughtRevenge_BindableEvent:Fire(player)
	end,
	
	-- Buy Revenge [2]
	[3515560250] = function(receiptInfo, player, profile)
		PlayerBoughtRevenge_BindableEvent:Fire(player)
	end,
	
	-- Buy Revenge [3]
	[3515560660] = function(receiptInfo, player, profile)
		PlayerBoughtRevenge_BindableEvent:Fire(player)
	end,
	
	-- Buy Revenge [4]
	[3515560978] = function(receiptInfo, player, profile)
		PlayerBoughtRevenge_BindableEvent:Fire(player)
	end,
	
	-- Buy Revenge [5]
	[3515561580] = function(receiptInfo, player, profile)
		PlayerBoughtRevenge_BindableEvent:Fire(player)
	end,
	
	-- Buy Revenge [6]
	[3539406807] = function(receiptInfo, player, profile)
		PlayerBoughtRevenge_BindableEvent:Fire(player)
	end,
	
	-- Buy Revenge [7]
	[3515561921] = function(receiptInfo, player, profile)
		PlayerBoughtRevenge_BindableEvent:Fire(player)
	end,
	
	
	-- Buy Chair Crate
	[3528707732] = function(receiptInfo, player, profile)
		game.ReplicatedStorage.BindableEvents.DeveloperProducts.PlayerBoughtChairCrate:Fire(player)
	end,
	
	-- Buy Premium Chair Crate
	[3555607882] = function(receiptInfo, player, profile)
		game.ReplicatedStorage.BindableEvents.DeveloperProducts.PlayerBoughtChairCrate:Fire(player, true)
	end,

	
	-- Buy Server Super Rolls
	[3529966237] = function(receiptInfo, player, profile)
		game.ReplicatedStorage.BindableEvents.DeveloperProducts.PlayerBoughtServerSuperRolls:Fire(player)
	end,
	
	-- Buy Server Jackpots
	[3529966859] = function(receiptInfo, player, profile)
		game.ReplicatedStorage.BindableEvents.DeveloperProducts.PlayerBoughtServerJackpots:Fire(player)
	end,
	
	-- Buy 1 Spin
	[3537167068] = function(receiptInfo, player, profile)
		EventSpinnerTicketService.Increment_EventSpinnerTickets(player, 10)
	end,
	
	-- Buy 5 Spin
	[3537217703] = function(receiptInfo, player, profile)
		EventSpinnerTicketService.Increment_EventSpinnerTickets(player, 50)
	end,
	
	
	-- skip all daily
	[3555674936] = function(receiptInfo, player, profile)
		player:SetAttribute("SkipAll",true)
	end,

	--skip and make day2 claimable
	[3569691829] = function(receiptInfo, player, profile)
		game.ReplicatedStorage.BindableEvents.SkipEasterDay:Fire(player, 2)
	end,

	--skip and make day3 claimable
	[3569695424] = function(receiptInfo, player, profile)
		game.ReplicatedStorage.BindableEvents.SkipEasterDay:Fire(player, 3)
	end,

	--skip and make day4 claimable
	[3569695524] = function(receiptInfo, player, profile)
		game.ReplicatedStorage.BindableEvents.SkipEasterDay:Fire(player, 4)
	end,

	--skip and make day5 claimable
	[3569695607] = function(receiptInfo, player, profile)
		game.ReplicatedStorage.BindableEvents.SkipEasterDay:Fire(player, 5)
	end,

	--skip and make day6 claimable
	[3569700297] = function(receiptInfo, player, profile)
		game.ReplicatedStorage.BindableEvents.SkipEasterDay:Fire(player, 6)
	end,

	--skip and make day7 claimable
	[3569700341] = function(receiptInfo, player, profile)
		game.ReplicatedStorage.BindableEvents.SkipEasterDay:Fire(player, 7)
	end,
}
