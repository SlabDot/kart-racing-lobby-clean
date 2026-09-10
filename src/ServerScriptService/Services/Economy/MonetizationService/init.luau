--@title: MonetizationService
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Server-side monetization: gamepass + developer-product purchases, gifting,
	session gift history, and regional-pricing arbitrage protection (sender price
	level must be >= recipient's). Rate limited per player.

	What is for sale is DATA: ShopConfig holds the Volts packs and the gamepasses (one row each,
	presentation and award together), and Catalog lists every priced kart / ability / skin
	automatically. Storefront tells the client which of those have a live product; Grants hands one
	over. Nothing needs a handler written by hand -- see docs/monetization.md.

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
local Notify = require(script.Notify)
local Storefront = require(script.Storefront)
local Signal = require(Shared.Signal)
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local PolicyConfig = require(ReplicatedStorage.Config.PolicyConfig)
local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)

local PURCHASE_RATE = 2
local GIFT_RATE = 1

local MonetizationService = {}
MonetizationService.OnGamepassPurchased = Signal.New()
MonetizationService.OnProductPurchased = Signal.New()

local DataService: any = nil
local Analytics: any = nil

function MonetizationService:Init()
	DataService = Import("DataService")
	Analytics = Import("Analytics")

	Gamepasses.Init(DataService, require(script.GamepassList), require(script.GamepassAwards))
	-- The VIP chat tag is a ROLE read live off pass ownership, so it has to be re-asked the moment
	-- ownership moves rather than at the next join. Wired from this side because Gamepasses is handed
	-- its dependencies and has no importer of its own.
	Gamepasses.OwnershipChanged = function(player)
		Import("RoleService").refreshFor(player)
	end
	Products.Init(DataService, require(script.ProductHandlers))
	Gifts.Init(DataService, Gamepasses, Products)
	Storefront.Init(Products, Gamepasses)
	Products.SetGiftHook(function(receipt)
		return Gifts.ProcessGiftReceipt(receipt)
	end)

	for _, name in {
		"RequestGamepass", "RequestProduct", "GiftGamepass", "GiftProduct", "GiftCatalog",
		"ShopPaymentFinished", "ProductPurchaseStatus", "PolicyRefused",
		"GiftSent", "GiftFailed", "GiftReceived", "GiftValidationFailed",
		Notify.REMOTE,
	} do
		Network.getRemoteEvent(name)
	end
end

function MonetizationService:Start()
	Storefront.Start(Analytics)

	local requestGamepassLimit = RateLimit.New(PURCHASE_RATE)
	local requestProductLimit = RateLimit.New(PURCHASE_RATE)
	local giftGamepassLimit = RateLimit.New(GIFT_RATE)
	local giftProductLimit = RateLimit.New(GIFT_RATE)
	local giftCatalogLimit = RateLimit.New(GIFT_RATE)

	Network.OnServerEvent("RequestGamepass"):Connect(function(player, gamepassName)
		if not requestGamepassLimit:CheckRate(player) then return end
		if type(gamepassName) ~= "string" then return end
		-- The same bar the products path applies below, for the same reason: a pass that hands over a
		-- WHEEL is a paid random item however it is sold. No pass grants one today, which is exactly why
		-- this belongs here now -- the day one does, the gate is already shut rather than being one more
		-- thing somebody has to remember.
		if PolicyConfig.isRandomGamepass(gamepassName) and PolicyConfig.restricted(player) then
			Network:FireClient("ShopPaymentFinished", player, false)
			Network:FireClient("PolicyRefused", player, gamepassName)
			return
		end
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
		-- The prompt itself is the offer, so a paid random item is refused BEFORE Roblox is asked to
		-- draw one. Not funnelled as a shown prompt either: nothing was shown.
		if PolicyConfig.isRandomProduct(productName) and PolicyConfig.restricted(player) then
			Network:FireClient("ShopPaymentFinished", player, false)
			Network:FireClient("PolicyRefused", player, productName)
			return
		end
		Network:FireClient("ProductPurchaseStatus", player, "Begin")
		Analytics.funnel(player, "Purchase", "PromptShown", {
			currency = AnalyticsConfig.CURRENCY_HARD,
			itemKind = "product",
			itemId = productName,
		})
		local pinned = ShopConfig.productId(productName)
		-- Statement, not an if-EXPRESSION: that yields one value, so `reason` was always nil and a failed
		-- prompt warned literally "nil".
		local ok, reason
		if pinned then
			ok, reason = Products.PromptById(player, pinned)
		else
			ok, reason = Products.Prompt(player, productName)
		end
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
			-- A receipt carries a product NAME, never a (kind, id), so this line says what it knows and
			-- stays in this server.
			Import("ChatAnnounce").giftedNamed(record.GifterName, recipient, record.ItemName)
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

	-- What the person you are about to gift already owns, so their shelf can leave those cards out.
	-- Answers for players in THIS server only, one kind at a time, ids only.
	local ownedLimit = RateLimit.New(GIFT_RATE)
	Network.getRemoteFunction("GiftTargetOwned").OnServerInvoke = function(asker, recipientUserId, kind)
		if not ownedLimit:CheckRate(asker) then return {} end
		if type(recipientUserId) ~= "number" then return {} end
		local recipient = Players:GetPlayerByUserId(recipientUserId)
		if not recipient or recipient == asker then return {} end
		return Gifts.OwnedIdsFor(recipient, if type(kind) == "string" then kind else "Abilities")
	end

	-- Gifting a catalogue item: same (kind, id) the ordinary buy takes, so there is no second product
	-- to keep in step on the dashboard. Gifts.GiftCatalog resolves the product and owns every refusal.
	Network.OnServerEvent("GiftCatalog"):Connect(function(gifter, recipientUserId, kind, id)
		if not giftCatalogLimit:CheckRate(gifter) then return end
		if type(recipientUserId) ~= "number" or type(kind) ~= "string" or type(id) ~= "string" then return end
		local recipient = Players:GetPlayerByUserId(recipientUserId)
		if not recipient then return end
		Gifts.GiftCatalog(gifter, recipient, kind, id)
	end)

	MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, passId, wasPurchased)
		-- Before the gift branch: on a gift the purchaser still spent the Robux, and the sink
		-- belongs to whoever paid, not whoever got the pass.
		-- Spawned: a cold price lookup is a web call, and nothing about the purchase flow below
		-- should wait on telemetry.
		if wasPurchased then
			task.spawn(function()
				local price = Gamepasses.GetPriceById(passId)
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
		-- Gifts bought while they were away. Spawned: both halves yield on DataStore + profile saves,
		-- and nothing about joining should wait on them.
		task.spawn(Gifts.DeliverPending, player)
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

-- For a product a SERVICE prompts rather than a shop card (the streak buy-back): the id is already
-- known, so there is no name to resolve. False when the dashboard never returned it.
function MonetizationService:PromptProductId(player: Player, productId: number): boolean
	local ok, reason = Products.PromptById(player, productId)
	if not ok then
		warn(`[MonetizationService] {reason}`)
	end
	return ok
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
