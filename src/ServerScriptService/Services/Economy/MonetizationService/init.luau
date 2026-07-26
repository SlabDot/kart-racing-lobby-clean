--@title: MonetizationService
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Server-side monetization: gamepass + developer-product purchases, gifting,
	session gift history, and regional-pricing arbitrage protection (sender price
	level must be >= recipient's). Rate limited per player. Config lives in sibling
	modules GamepassList / GamepassAwards / ProductHandlers.

	API:
		MonetizationService:HasGamepass(player, name): boolean
		MonetizationService:SyncGamepasses(player)
		MonetizationService:GetProductIdByName(name)
		MonetizationService:GetAllProducts()
		MonetizationService:GiftGamepass(gifter, recipient, name)
		MonetizationService:GiftProduct(gifter, recipient, name)
		MonetizationService:GetSessionGiftHistory()
		MonetizationService:GetPlayerGiftHistory(player)

	Signals:
		OnGamepassPurchased(player, name)
		OnProductPurchased(player, name, receiptInfo)
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Import = require(script:FindFirstAncestor("Services").Import)

local Gamepasses = require(script.Gamepasses)
local Products = require(script.Products)
local Gifts = require(script.Gifts)
local Signal = require(Shared.Signal)
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)

local PURCHASE_RATE = 2
local GIFT_RATE = 1

local MonetizationService = {}
MonetizationService.OnGamepassPurchased = Signal.New()
MonetizationService.OnProductPurchased = Signal.New()

-- A gamepass receipt carries no price, so the Robux sink has to be priced from the catalog.
-- Cached per pass id: the price only changes when we change it, and the first purchase of a
-- session should not pay for a web call every time.
local gamepassPrice: { [number]: number } = {}

local function priceOfGamepass(passId: number): number
	local cached = gamepassPrice[passId]
	if cached then
		return cached
	end
	local ok, info = pcall(MarketplaceService.GetProductInfo, MarketplaceService, passId, Enum.InfoType.GamePass)
	local price = if ok and type(info) == "table" then tonumber(info.PriceInRobux) or 0 else 0
	gamepassPrice[passId] = price
	return price
end

local DataService: any = nil
local Analytics: any = nil

function MonetizationService:Init()
	DataService = Import("DataService")
	Analytics = Import("Analytics")

	Gamepasses.Init(DataService, require(script.GamepassList), require(script.GamepassAwards))
	Products.Init(DataService, require(script.ProductHandlers))
	Gifts.Init(DataService, Gamepasses, Products)
	Products.SetGiftHook(function(receipt)
		return Gifts.ProcessGiftReceipt(receipt)
	end)

	for _, name in {
		"RequestGamepass", "RequestProduct", "GiftGamepass", "GiftProduct",
		"ShopPaymentFinished", "ProductPurchaseStatus",
		"GiftSent", "GiftFailed", "GiftReceived", "GiftValidationFailed",
	} do
		Network.getRemoteEvent(name)
	end
end

function MonetizationService:Start()
	local requestGamepassLimit = RateLimit.New(PURCHASE_RATE)
	local requestProductLimit = RateLimit.New(PURCHASE_RATE)
	local giftGamepassLimit = RateLimit.New(GIFT_RATE)
	local giftProductLimit = RateLimit.New(GIFT_RATE)

	Network.OnServerEvent("RequestGamepass"):Connect(function(player, gamepassName)
		if not requestGamepassLimit:CheckRate(player) then return end
		if type(gamepassName) ~= "string" then return end
		Network:FireClient("ProductPurchaseStatus", player, "Begin")
		Analytics.funnel(player, "Purchase", "PromptShown", {
			currency = AnalyticsConfig.CURRENCY_HARD,
			itemKind = "gamepass",
			itemId = gamepassName,
		})
		local ok, reason = Gamepasses.PromptPurchase(player, gamepassName)
		if not ok then
			Network:FireClient("ShopPaymentFinished", player, false)
			warn(`[MonetizationService] {reason}`)
		elseif reason == "already_owned" then
			Network:FireClient("ShopPaymentFinished", player, true)
		end
	end)

	Network.OnServerEvent("RequestProduct"):Connect(function(player, productName)
		if not requestProductLimit:CheckRate(player) then return end
		if type(productName) ~= "string" then return end
		Network:FireClient("ProductPurchaseStatus", player, "Begin")
		Analytics.funnel(player, "Purchase", "PromptShown", {
			currency = AnalyticsConfig.CURRENCY_HARD,
			itemKind = "product",
			itemId = productName,
		})
		local ok, reason = Products.Prompt(player, productName)
		if not ok then
			Network:FireClient("ShopPaymentFinished", player, false)
			warn(`[MonetizationService] {reason}`)
		end
	end)

	Gifts.SetCallbacks({
		OnGiftSent = function(gifter, record)
			Network:FireClient("GiftSent", gifter, {
				RecipientName = record.RecipientName,
				ItemName = record.ItemName,
			})
		end,
		OnGiftFailed = function(gifter, record, reason)
			Network:FireClient("GiftFailed", gifter, {
				RecipientName = record.RecipientName,
				ItemName = record.ItemName,
				Reason = reason,
			})
		end,
		OnGiftReceived = function(recipient, record)
			Network:FireClient("GiftReceived", recipient, {
				GifterName = record.GifterName,
				ItemType = record.ItemType,
				ItemName = record.ItemName,
			})
		end,
		OnValidationFailed = function(gifter, itemName, reason)
			Network:FireClient("GiftValidationFailed", gifter, {
				ItemName = itemName,
				Reason = reason,
			})
		end,
	})

	Network.OnServerEvent("GiftGamepass"):Connect(function(gifter, recipientUserId, gamepassName)
		if not giftGamepassLimit:CheckRate(gifter) then return end
		if type(recipientUserId) ~= "number" or type(gamepassName) ~= "string" then return end
		local recipient = Players:GetPlayerByUserId(recipientUserId)
		if not recipient then return end
		Gifts.GiftGamepass(gifter, recipient, gamepassName)
	end)

	Network.OnServerEvent("GiftProduct"):Connect(function(gifter, recipientUserId, productName)
		if not giftProductLimit:CheckRate(gifter) then return end
		if type(recipientUserId) ~= "number" or type(productName) ~= "string" then return end
		local recipient = Players:GetPlayerByUserId(recipientUserId)
		if not recipient then return end
		Gifts.GiftProduct(gifter, recipient, productName)
	end)

	MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, passId, wasPurchased)
		-- Before the gift branch: on a gift the purchaser still spent the Robux, and the sink
		-- belongs to whoever paid, not whoever got the pass.
		-- Spawned: a cold price lookup is a web call, and nothing about the purchase flow below
		-- should wait on telemetry.
		if wasPurchased then
			task.spawn(function()
				local price = priceOfGamepass(passId)
				DataService:Increment(player, "RobuxSpent", price)
				Analytics.economy(
					player,
					AnalyticsConfig.Flow.Sink,
					AnalyticsConfig.CURRENCY_HARD,
					price,
					0,
					AnalyticsConfig.Transaction.GamepassPurchase,
					Gamepasses.GetNameById(passId) or "Unknown"
				)
			end)
		end

		if Gifts.OnGamepassPurchaseFinished(player, passId, wasPurchased) then
			Network:FireClient("ShopPaymentFinished", player, wasPurchased)
			Network:FireClient("ProductPurchaseStatus", player, if wasPurchased then "Success" else "End")
			return
		end

		local awarded, name = Gamepasses.OnPurchaseFinished(player, passId, wasPurchased)
		Network:FireClient("ShopPaymentFinished", player, wasPurchased)
		Network:FireClient("ProductPurchaseStatus", player, if wasPurchased then "Success" else "End")
		if wasPurchased then
			Analytics.funnel(player, "Purchase", "PaymentFinished")
		end
		if awarded and name then
			Analytics.funnel(player, "Purchase", "ItemGranted")
			MonetizationService.OnGamepassPurchased:Fire(player, name)
		end
	end)

	MarketplaceService.PromptProductPurchaseFinished:Connect(function(userId, productId, isPurchased)
		local player = Players:GetPlayerByUserId(userId)
		if not player then return end
		Gifts.OnProductPurchaseFinished(player, productId, isPurchased)
		if isPurchased then
			Analytics.funnel(player, "Purchase", "PaymentFinished")
		end
		Network:FireClient("ShopPaymentFinished", player, isPurchased)
		Network:FireClient("ProductPurchaseStatus", player, if isPurchased then "Success" else "End")
	end)

	MarketplaceService.ProcessReceipt = function(receiptInfo)
		local decision = Products.ProcessReceipt(receiptInfo)
		if decision == Enum.ProductPurchaseDecision.PurchaseGranted then
			local name = Products.GetNameById(receiptInfo.ProductId)
			if name then
				local player = Players:GetPlayerByUserId(receiptInfo.PlayerId)
				if player then
					Analytics.funnel(player, "Purchase", "ItemGranted")
					DataService:Increment(player, "RobuxSpent", receiptInfo.CurrencySpent or 0)
					Analytics.economy(
						player,
						AnalyticsConfig.Flow.Sink,
						AnalyticsConfig.CURRENCY_HARD,
						receiptInfo.CurrencySpent or 0,
						0,
						AnalyticsConfig.Transaction.ProductPurchase,
						name
					)
					MonetizationService.OnProductPurchased:Fire(player, name, receiptInfo)
				end
			end
		end
		return decision
	end

	DataService.ProfileLoaded:Connect(function(player)
		Gamepasses.SyncAll(player)
	end)
end

function MonetizationService:HasGamepass(player: Player, name: string): boolean
	return Gamepasses.HasGamepass(player, name)
end

function MonetizationService:SyncGamepasses(player: Player)
	Gamepasses.SyncAll(player)
end

function MonetizationService:GetProductIdByName(name: string): number?
	return Products.GetIdByName(name)
end

function MonetizationService:GetAllProducts(): { string }
	return Products.GetAllNames()
end

function MonetizationService:GiftGamepass(gifter: Player, recipient: Player, name: string): number?
	return Gifts.GiftGamepass(gifter, recipient, name)
end

function MonetizationService:GiftProduct(gifter: Player, recipient: Player, name: string): number?
	return Gifts.GiftProduct(gifter, recipient, name)
end

function MonetizationService:GetSessionGiftHistory()
	return Gifts.GetSessionHistory()
end

function MonetizationService:GetPlayerGiftHistory(player: Player)
	return Gifts.GetPlayerHistory(player)
end

return MonetizationService
