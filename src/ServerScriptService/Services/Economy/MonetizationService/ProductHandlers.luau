--!strict

--@title: ProductHandlers
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Per developer-product receipt handlers, keyed by exact product name. Called once
	per successful purchase (deduplicated via profile.Data.PurchaseIdCache). For
	gifts the player argument is the recipient, so awards land on the right player.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

type ReceiptInfo = {
	PurchaseId: number,
	PlayerId: number,
	ProductId: number,
	PlaceIdWherePurchased: number,
	CurrencySpent: number,
	CurrencyType: Enum.CurrencyType,
	ProductPurchaseChannel: Enum.ProductPurchaseChannel,
}

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Analytics = Import("Analytics")
local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)

local function grantCoins(player: Player, amount: number, sku: string)
	DataService:Increment(player, "Coins", amount)
	Analytics.earnedVolts(player, amount, AnalyticsConfig.Transaction.ProductPurchase, sku)
end

local handlers: { [string]: (player: Player, receipt: ReceiptInfo) -> () } = {
	["100 Coins"] = function(player: Player, receipt: ReceiptInfo)
		grantCoins(player, 100, "100 Coins")
	end,

	["Gift: 100 Coins"] = function(player: Player, receipt: ReceiptInfo)
		grantCoins(player, 100, "100 Coins")
	end,
}

-- Volts packs come from the shared ShopConfig so the client shop and the award
-- amounts can never drift. Each pack also registers a "Gift: <name>" handler
-- (the gift flow routes the recipient through here as `player`).
for _, pack in ShopConfig.VoltPacks do
	local amount = pack.amount
	local function award(player: Player, _receipt: ReceiptInfo)
		grantCoins(player, amount, pack.product)
	end
	handlers[pack.product] = award
	handlers["Gift: " .. pack.product] = award
end

return handlers :: { [string]: (player: Player, receipt: ReceiptInfo) -> () }
