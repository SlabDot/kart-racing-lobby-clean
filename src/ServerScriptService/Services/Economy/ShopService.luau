--@title: ShopService
--[[@description:
	Lobby item shop. Buy listed items for Volts (deduct Coins -> grant item) and sell owned
	items back for floor(ItemConfig value * SellRate). Mirrors the ability-shop pattern in
	AbilityService. Grants/removes items through InventoryService.

	Remotes:
		ShopBuyRequest  (C->S) itemId
		ShopSellRequest (C->S) itemId
		ShopResult      (S->C) action, ok, itemId, reason
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local ItemConfig = require(Config.ItemConfig)
local ItemShopConfig = require(Config.ItemShopConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Analytics = Import("Analytics")
local InventoryService = require(script.Parent.InventoryService)

local ShopService = {}

local function reply(player: Player, action: string, ok: boolean, itemId: string, reason: string?)
	Network:FireClient("ShopResult", player, action, ok, itemId, reason or "")
end

local function buy(player: Player, itemId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "buy", false, itemId, "no-profile")
	end
	local cost = ItemShopConfig.costOf(itemId)
	if not cost then
		return reply(player, "buy", false, itemId, "not-sold")
	end
	local volts = tonumber(DataService:Get(player, "Coins")) or 0
	if volts < cost then
		return reply(player, "buy", false, itemId, "not-enough-volts")
	end
	Analytics.funnel(player, "Purchase", "PromptShown", {
		currency = AnalyticsConfig.CURRENCY_SOFT,
		itemKind = "item",
		itemId = itemId,
	})
	DataService:Increment(player, "Coins", -cost)
	Analytics.spentVolts(player, cost, AnalyticsConfig.Transaction.ShopPurchase, itemId)
	InventoryService:AddItem(player, itemId, 1)
	Analytics.funnel(player, "Purchase", "PaymentFinished")
	Analytics.funnel(player, "Purchase", "ItemGranted")
	reply(player, "buy", true, itemId)
end

local function sell(player: Player, itemId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "sell", false, itemId, "no-profile")
	end
	local item = ItemConfig.get(itemId)
	if not item or item.value <= 0 then
		return reply(player, "sell", false, itemId, "cant-sell")
	end
	if not InventoryService:RemoveItem(player, itemId, 1) then
		return reply(player, "sell", false, itemId, "none-owned")
	end
	local payout = math.floor(item.value * ItemShopConfig.SellRate)
	DataService:Increment(player, "Coins", payout)
	Analytics.earnedVolts(player, payout, AnalyticsConfig.Transaction.ItemSold, itemId)
	reply(player, "sell", true, itemId)
end

function ShopService:Init()
	Network.getRemoteEvent("ShopBuyRequest")
	Network.getRemoteEvent("ShopSellRequest")
	Network.getRemoteEvent("ShopResult")
end

function ShopService:Start()
	Network.OnServerEvent("ShopBuyRequest"):Connect(function(player, itemId)
		if type(itemId) == "string" then
			buy(player, itemId)
		end
	end)
	Network.OnServerEvent("ShopSellRequest"):Connect(function(player, itemId)
		if type(itemId) == "string" then
			sell(player, itemId)
		end
	end)
end

return ShopService
