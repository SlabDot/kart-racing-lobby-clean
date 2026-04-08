local RevengeProfileManager = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Framework Services
local ProductManager = require(game.ServerScriptService.Framework.SavedData.ProductManager)

-- Enum
local Enums = require(game.ReplicatedStorage.Services.Enums)
local RevengeEnum = Enums.RevengeEnum

-- Game Services
local CashService = require(game.ServerScriptService.Services.PlayerServices.CashService)
local WinStreakService = require(game.ServerScriptService.Services.PlayerServices.WinStreakService)

-- Remote Events
local RequestRevenge_RemoteEvent = game.ReplicatedStorage.RemoteEvents.DeveloperProducts.RequestRevenge
local RevengeMessage_RemoteEvent = game.ReplicatedStorage.RemoteEvents.ServerMessage.RevengeMessage

-- Bindable Events
local PlayerBoughtRevenge_BindableEvent = game.ReplicatedStorage.BindableEvents.DeveloperProducts.PlayerBoughtRevenge

-- Variables
local profiles = {} -- [Player_UserId] = RevengeProfile
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function RevengeProfileManager.CreateProfile(stealer_UserId: number, stealer_GameResult, victim_UserId: number, chosenPrize: number, finalCashAmount: number)
	local profile = {
		Stealer_UserId = stealer_UserId,
		Stealer_GameResult = stealer_GameResult,
		Victim_UserId = victim_UserId,
		ChosenPrize = chosenPrize,
		FinalCashAmount = finalCashAmount,
		RevengeClaimed = false,
	}
	
	profiles[stealer_UserId] = profile
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

function RevengeProfileManager.GetRevengeProfile(stealer_UserId: number)
	return profiles[stealer_UserId]
end

function RevengeProfileManager.RemoveProfile(stealer_UserId: number)
	profiles[stealer_UserId] = nil
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function RevengeProfileManager.ActivateRevenge(player)
	
	-- Validate Player
	if not player then return end                             -- No Player

	-- Validate revengeProfile
	local revengeProfile = RevengeProfileManager.GetRevengeProfile(player.UserId)
	if not revengeProfile then return end                     -- No Revenge Profile
	if revengeProfile.RevengeClaimed == true then return end  -- Already Claimed
	
	-- Mark revenge profile as claimed
	revengeProfile.RevengeClaimed = true

	-- Stealer Player Logic
	CashService.IncrementCash(player, revengeProfile.FinalCashAmount)
	WinStreakService.RestoreLastWinStreak(player)
	RevengeMessage_RemoteEvent:FireClient(player, RevengeEnum.STEALER, revengeProfile.Victim_UserId, revengeProfile.FinalCashAmount)
	
	-- Victim Player Logic
	local victimPlayer = Players:GetPlayerByUserId(revengeProfile.Victim_UserId)
	if victimPlayer then
		CashService.IncrementCash(victimPlayer, -revengeProfile.FinalCashAmount, true)
		
		-- Prevent Victim from falling into debt
		if CashService.GetCash(victimPlayer) < 0 then
			CashService.SetCash(victimPlayer, 0)
		end
		
		RevengeMessage_RemoteEvent:FireClient(victimPlayer, RevengeEnum.VICTIM, revengeProfile.Stealer_UserId, revengeProfile.FinalCashAmount)
	end
end

--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- REVENGE PRODUCTS

local RevengeProducts = {
	[3515559803] = {250, 500, 1_000, 2_500, 5_000},
	[3515560250] = {10_000, 25_000},
	[3515560660] = {100_000, 150_000},
	[3515560978] = {200_000, 250_000},
	[3515561580] = {1_000_000, 2_500_000},
	[3539406807] = {5_000_000},
	[3515561921] = {10_000_000, 25_000_000},
}

local function GetRevengeProductId(chosenPrize: number): number?
	for productId, amounts in pairs(RevengeProducts) do
		for _, amount in ipairs(amounts) do
			if amount == chosenPrize then
				return productId
			end
		end
	end
	return nil
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OwnerConfig
local OwnerConfig = require(game.ServerScriptService.Services.OwnerConfig)

function RevengeProfileManager.Initialize()
	RequestRevenge_RemoteEvent.OnServerEvent:Connect(function(player)
		
		-- Validate Player
		if not player then return end                             -- No Player
		
		-- Validate revengeProfile
		local revengeProfile = RevengeProfileManager.GetRevengeProfile(player.UserId)
		if not revengeProfile then return end                     -- No Revenge Profile
		if revengeProfile.RevengeClaimed == true then return end  -- Already Claimed
		
		-- Validate productId
		local revengeProductId = GetRevengeProductId(revengeProfile.ChosenPrize)
		if not revengeProductId then return end                   -- No Product ID
		
		-- Validate that other player is still here
		--local otherPlayer = Players:GetPlayerByUserId(revengeProfile.Victim_UserId)
		--if not otherPlayer then return end
		
		-- Is Owner
		--if OwnerConfig.IsOwner(player) then
		--	RevengeProfileManager.ActivateRevenge(player)
		--	return
		--end
	
		ProductManager.ProductPurchaseRequested(player, revengeProductId)
	end)
	
	PlayerBoughtRevenge_BindableEvent.Event:Connect(function(player)
		RevengeProfileManager.ActivateRevenge(player)
	end)
end
--------------------------------------------------------------------------------------------------------------

return RevengeProfileManager
