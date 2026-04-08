local ProductManager = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

-- References
local DataManager = require(script.Parent.SavedDataManager)
local ProductFunctions = require(script.Products)

-- Constants
local MAX_CACHE_SIZE = 100
local BLOCKED_PRODUCT_IDS = {}
--------------------------------------------------------------------------------------------------------------

-- Prompts a player to buy a Developer Product
function ProductManager.ProductPurchaseRequested(player, productId)

	-- Sanity check on productId
	if ProductFunctions[productId] == nil then
		warn("No product function for ProductId:", productId, "| Player:", player.Name, player.UserId)
		return
	end

	-- Prompt a purchase
	MarketplaceService:PromptProductPurchase(player, productId)

end


-- Waits until purchaseId has been stored in the Profile before confirming ProductPurchaseDecision
local function CheckPurchaseIdAsync(profile, purchaseId, grantProductFunction) : Enum.ProductPurchaseDecision

	-- Check if profile is active
	if profile:IsActive() == true then

		-- Get cache of previous purchaseIds
		local purchaseIdCache = profile.Data.PurchaseIdCache
		if purchaseIdCache == nil then
			purchaseIdCache = {}
			profile.Data.PurchaseIdCache = purchaseIdCache
		end

		-- Grant product if not previously logged
		if table.find(purchaseIdCache, purchaseId) == nil then

			-- Grant product
			local success, result = pcall(grantProductFunction)

			-- If pcall failed:
			if success == false then
				warn("Failed to grant product:", profile.Key, purchaseId, result)
				return Enum.ProductPurchaseDecision.NotProcessedYet
			end

			-- If pcall succeded (log purchaseId to cache):

			-- Remove outdated purchaseIds
			while #purchaseIdCache >= MAX_CACHE_SIZE do
				table.remove(purchaseIdCache, 1)
			end

			table.insert(purchaseIdCache, purchaseId)

		end

		-- At this point, product has been confirmed granted
		-- Verify that the product has been logged in the DataStore
		local function isPurchaseSaved() : boolean
			local savedCache = profile.LastSavedData.PurchaseIdCache
			return if savedCache ~= nil then table.find(savedCache, purchaseId) ~= nil else false
		end

		-- Initial purchaseId saved check:
		if isPurchaseSaved() == true then
			return Enum.ProductPurchaseDecision.PurchaseGranted
		end

		-- Periodically check if the purchaseId is saved UNTIL it is, OR the profile's session ends
		while profile:IsActive() == true do

			-- Get a copy of current LastSavedData
			local lastSavedDataCopy = profile.LastSavedData

			-- Manually save the profile
			profile:Save()

			-- Wait until the profile has been saved
			if profile.LastSavedData == lastSavedDataCopy then
				profile.OnAfterSave:Wait()
			end

			-- Check if purchaseId has been saved
			if isPurchaseSaved() == true then
				return Enum.ProductPurchaseDecision.PurchaseGranted
			end

			-- Wait a period of time and try again
			if profile:IsActive() == true then
				task.wait(10)
			end

		end

	end

	-- Fall back to return NotProcessedYet
	return Enum.ProductPurchaseDecision.NotProcessedYet

end

local Troll_IDs = {
	["Fire"] = game.ReplicatedStorage.RemoteEvents.TrollEvent.IDs.Fire.Value,
	["Jumpscare"] = game.ReplicatedStorage.RemoteEvents.TrollEvent.IDs.Jumpscare.Value,
	["Clown"] = game.ReplicatedStorage.RemoteEvents.TrollEvent.IDs.Clown.Value,
}

local moneyrain = require(game.ServerScriptService.MoneyRain)

-- MarketplaceService callback to verify product has been granted
local function ProcessReceipt(receiptInfo)

	local player = Players:GetPlayerByUserId(receiptInfo.PlayerId)

	-- Make sure player is in game
	if player ~= nil then
		if BLOCKED_PRODUCT_IDS[receiptInfo.ProductId] then
			warn("Blocked developer product:", receiptInfo.ProductId, "| Player:", player.Name, player.UserId)
			return Enum.ProductPurchaseDecision.PurchaseGranted
		end
		
		
		-- Helper: resolve the troll target from the buyer's TrollUi.Target StringValue.
		-- Returns the Player instance + a log-friendly reason on failure.
		local function ResolveTrollTarget(trollName)
			print("[Troll]", trollName, "ProcessReceipt begin. Buyer:", player.Name)
			local pg = player:FindFirstChild("PlayerGui")
			if not pg then return nil, "buyer has no PlayerGui" end
			local trollUi = pg:FindFirstChild("TrollUi")
			if not trollUi then return nil, "buyer has no PlayerGui.TrollUi" end
			local targetValue = trollUi:FindFirstChild("Target")
			if not targetValue then return nil, "buyer's TrollUi has no 'Target' StringValue" end
			local targetName = targetValue.Value
			print("[Troll]", trollName, "Target.Value =", targetName)
			if targetName == nil or targetName == "" then
				return nil, "Target.Value is empty"
			end
			local target = game.Players:FindFirstChild(targetName)
			if not target then
				return nil, "no Player named '" .. tostring(targetName) .. "' in game (left?)"
			end
			if not target.Character then
				return nil, targetName .. " has no Character (respawning?)"
			end
			return target, nil
		end

		if receiptInfo.ProductId == Troll_IDs.Fire then
			local target, reason = ResolveTrollTarget("Fire")
			if not target then
				warn("[Troll] Fire aborted —", reason, "| Buyer:", player.Name)
				return Enum.ProductPurchaseDecision.PurchaseGranted
			end

			local hrp = target.Character:FindFirstChild("HumanoidRootPart")
			if not hrp then
				warn("[Troll] Fire aborted — target", target.Name, "has no HumanoidRootPart")
				return Enum.ProductPurchaseDecision.PurchaseGranted
			end

			local fire = Instance.new("Fire")
			fire.Parent = hrp
			fire.Size *= 2.5
			fire.Heat *= 2.5
			game.Debris:AddItem(fire, 10)
			print("[Troll] Fire applied. Buyer:", player.Name, "Target:", target.Name)

			return Enum.ProductPurchaseDecision.PurchaseGranted

		elseif receiptInfo.ProductId == Troll_IDs.Jumpscare then
			local target, reason = ResolveTrollTarget("Jumpscare")
			if not target then
				warn("[Troll] Jumpscare aborted —", reason, "| Buyer:", player.Name)
				return Enum.ProductPurchaseDecision.PurchaseGranted
			end

			local jumpscareTemplate = game.ReplicatedStorage.RemoteEvents.TrollEvent:FindFirstChild("TROLL JUMPSCARE")
			if not jumpscareTemplate then
				warn("[Troll] Jumpscare aborted — ReplicatedStorage.RemoteEvents.TrollEvent.'TROLL JUMPSCARE' missing")
				return Enum.ProductPurchaseDecision.PurchaseGranted
			end

			local sg = jumpscareTemplate:Clone()
			game.Debris:AddItem(sg, 3)
			sg.Parent = target.PlayerGui
			print("[Troll] Jumpscare applied. Buyer:", player.Name, "Target:", target.Name)

			return Enum.ProductPurchaseDecision.PurchaseGranted

		elseif receiptInfo.ProductId == Troll_IDs.Clown then
			local target, reason = ResolveTrollTarget("Clown")
			if not target then
				warn("[Troll] Clown aborted —", reason, "| Buyer:", player.Name)
				return Enum.ProductPurchaseDecision.PurchaseGranted
			end

			local accTemplate = game.ReplicatedStorage.RemoteEvents.TrollEvent:FindFirstChild("ClownAccessory")
			if not accTemplate then
				warn("[Troll] Clown aborted — ReplicatedStorage.RemoteEvents.TrollEvent.ClownAccessory missing")
				return Enum.ProductPurchaseDecision.PurchaseGranted
			end

			local humanoid = target.Character:FindFirstChildOfClass("Humanoid")
			if not humanoid then
				warn("[Troll] Clown aborted — target", target.Name, "has no Humanoid")
				return Enum.ProductPurchaseDecision.PurchaseGranted
			end

			local acc = accTemplate:Clone()
			humanoid:AddAccessory(acc)
			game.Debris:AddItem(acc, 10)
			print("[Troll] Clown applied. Buyer:", player.Name, "Target:", target.Name)

			return Enum.ProductPurchaseDecision.PurchaseGranted

		end
		
		if receiptInfo.ProductId == game.ReplicatedStorage.IDs.MoneyRain.Value then

			moneyrain.Rain(30)


			return Enum.ProductPurchaseDecision.PurchaseGranted

		end
		
		if receiptInfo.ProductId == game.ReplicatedStorage.IDs.Chair67.Value then
			local ChairCollectionService = require(game.ServerScriptService.Services.PlayerServices.Chair.ChairCollectionService)
			
			ChairCollectionService.IncrementCollectionAmount(player, "67Chair", 1)
			


			return Enum.ProductPurchaseDecision.PurchaseGranted

		end
		
		if receiptInfo.ProductId == 3563171728 then
			game.ReplicatedStorage.ChairShopState:SetAttribute("OverrideSeed",os.time())
		end
		




		local profile = DataManager.Profiles[player]

		-- Wait for profile to exist
		while profile == nil and player.Parent == Players do
			task.wait()
			profile = DataManager.Profiles[player]
		end

		-- Make sure profile exists
		if profile ~= nil then

			-- Sanity check on productId
			if ProductFunctions[receiptInfo.ProductId] == nil then
				warn("No product function for ProductId:", receiptInfo.ProductId, "| Player:", player.Name, player.UserId)
				return Enum.ProductPurchaseDecision.NotProcessedYet
			end

			-- Grant product and return result
			local productPurchaseDecision = CheckPurchaseIdAsync(
				profile,
				receiptInfo.PurchaseId,
				function()
					ProductFunctions[receiptInfo.ProductId](receiptInfo, player, profile)	-- calling product function
				end
			)

			return productPurchaseDecision

		end

	end

	return Enum.ProductPurchaseDecision.NotProcessedYet

end


-- Connect ProcessReceipt Callback
MarketplaceService.ProcessReceipt = ProcessReceipt

--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OwnerConfig
local OwnerConfig = require(game.ServerScriptService.Services.OwnerConfig)
local PlayerBoughtSpecialRoll_BindableEvent = game.ReplicatedStorage.BindableEvents.GameTable.PlayerBoughtSpecialRoll

-- Super Roll
local SuperRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.SuperRollService)

ReplicatedStorage.RemoteEvents.DeveloperProducts.RequestSuperRoll.OnServerEvent:Connect(function(player)
	
	-- Is Owner
	if OwnerConfig.IsOwner(player) then
		SuperRollService.IncrementSuperRolls(player, 1)
		SuperRollService.SetBoughtSuperRollBefore(player, true)
		PlayerBoughtSpecialRoll_BindableEvent:Fire(player)
		return
	end
	
	ProductManager.ProductPurchaseRequested(player, 3513052936)
end)


-- Guaranteed Jackpot
local GuaranteedJackpotService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.GuaranteedJackpotService)

ReplicatedStorage.RemoteEvents.DeveloperProducts.RequestJackpot.OnServerEvent:Connect(function(player)
	
	-- Is Owner
	if OwnerConfig.IsOwner(player) then
		GuaranteedJackpotService.IncrementGuaranteedJackpots(player, 1)
		PlayerBoughtSpecialRoll_BindableEvent:Fire(player)
		return
	end
	
	ProductManager.ProductPurchaseRequested(player, 3519874988)
end)

--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
ReplicatedStorage.RemoteEvents.DeveloperProducts.Request1EventSpin.OnServerEvent:Connect(function(player)

	ProductManager.ProductPurchaseRequested(player, 3537167068)
end)


ReplicatedStorage.RemoteEvents.DeveloperProducts.Request5EventSpin.OnServerEvent:Connect(function(player)

	ProductManager.ProductPurchaseRequested(player, 3537217703)
end)
--------------------------------------------------------------------------------------------------------------


return ProductManager
