--@title: ShopService
--[[@description:
	Lobby item shop. Buy listed items for Volts (deduct Coins -> grant item) and sell owned
	items back for floor(ItemConfig value * SellRate). Mirrors the ability-shop pattern in
	AbilityService. Grants/removes items through InventoryService.

	Remotes:
		ShopBuyRequest  (C->S) itemId, qty?
		ShopSellRequest (C->S) itemId
		ShopResult      (S->C) action, ok, itemId, reason, qty
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local ItemConfig = require(Config.ItemConfig)
local ItemShopConfig = require(Config.ItemShopConfig)
local TokenConfig = require(Config.TokenConfig)
local PolicyConfig = require(Config.PolicyConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)

local RateLimit = require(Shared.RateLimit)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Analytics = Import("Analytics")
local InventoryService = require(script.Parent.InventoryService)

local ShopService = {}

-- Buys/sells per second. A human taps a tile a couple of times a second; anything past this is a
-- loop, and every one of these writes to the profile.
local BUY_RATE = 3
-- The largest bulk tier the shop offers. Bulk is ONE request, not N: the rate limit above would eat a
-- five-tap loop, and five separate debits are five profile writes for one player decision.
local MAX_QTY = 5

local function reply(player: Player, action: string, ok: boolean, itemId: string, reason: string?, qty: number?)
	Network:FireClient("ShopResult", player, action, ok, itemId, reason or "", qty or 1)
end

local function buy(player: Player, itemId: string, qty: number)
	if not DataService:GetProfile(player) then
		return reply(player, "buy", false, itemId, "no-profile", qty)
	end
	if not ItemShopConfig.costOf(itemId) then
		return reply(player, "buy", false, itemId, "not-sold", qty)
	end
	-- Volts are still a price, so a crate bought with them is still a paid random item. Refused here
	-- and not only in the shop UI: the request is a remote, and the panel that sends it is the one
	-- surface we hide rather than the only way to reach this.
	if PolicyConfig.isRandomItem(itemId) and PolicyConfig.restricted(player) then
		return reply(player, "buy", false, itemId, "policy", qty)
	end
	-- Asked for the WHOLE tier rather than multiplied here: a bulk tier is an authored discount, and
	-- unit-price arithmetic on this side would charge full freight for a button offering three for 139.
	local total = ItemShopConfig.totalCostOf(itemId, qty) or 0
	local volts = tonumber(DataService:Get(player, "Coins")) or 0
	if volts < total then
		return reply(player, "buy", false, itemId, "not-enough-volts", qty)
	end
	Analytics.funnel(player, "Purchase", "PromptShown", {
		currency = AnalyticsConfig.CURRENCY_SOFT,
		itemKind = "item",
		itemId = itemId,
	})
	DataService:Increment(player, "Coins", -total)
	Analytics.spentVolts(player, total, AnalyticsConfig.Transaction.ShopPurchase, itemId)
	InventoryService:AddItem(player, itemId, qty, AnalyticsConfig.RewardSource.Purchase)
	Analytics.funnel(player, "Purchase", "PaymentFinished")
	Analytics.funnel(player, "Purchase", "ItemGranted")
	reply(player, "buy", true, itemId, nil, qty)
end

local function sell(player: Player, itemId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "sell", false, itemId, "no-profile")
	end
	local item = ItemConfig.get(itemId)
	if not item then
		return reply(player, "sell", false, itemId, "cant-sell")
	end
	-- A SPARE sells only once it is DEAD -- USE can no longer do anything with it (Catalog.spareIsDead,
	-- the same test that decides whether one is minted at all). While it can still be redeemed it is a
	-- trade good and nothing else: a sale price on that would print Volts out of a duplicate. Asked here
	-- rather than trusted from the card, because the sell is a remote.
	local token = TokenConfig.parse(itemId)
	local value = if token then TokenConfig.sellValue(itemId) else math.floor(item.value * ItemShopConfig.SellRate)
	if token and not Import("Catalog").spareIsDead(player, token.kind, token.id) then
		return reply(player, "sell", false, itemId, "still-usable")
	end
	if value <= 0 then
		return reply(player, "sell", false, itemId, "cant-sell")
	end
	if not InventoryService:RemoveItem(player, itemId, 1) then
		return reply(player, "sell", false, itemId, "none-owned")
	end
	DataService:Increment(player, "Coins", value)
	Analytics.earnedVolts(player, value, AnalyticsConfig.Transaction.ItemSold, itemId)
	reply(player, "sell", true, itemId)
end

function ShopService:Init()
	Network.getRemoteEvent("ShopBuyRequest")
	Network.getRemoteEvent("ShopSellRequest")
	Network.getRemoteEvent("ShopResult")
end

function ShopService:Start()
	local buyLimit = RateLimit.New(BUY_RATE)
	local sellLimit = RateLimit.New(BUY_RATE)

	Network.OnServerEvent("ShopBuyRequest"):Connect(function(player, itemId, qty)
		if type(itemId) == "string" and buyLimit:CheckRate(player) then
			-- Clamped, not validated-and-rejected: qty is decoration on a request whose real gate is the
			-- Volts check. floor() also closes the fractional-quantity hole (0.5 of a crate at half price).
			local n = math.clamp(math.floor(tonumber(qty) or 1), 1, MAX_QTY)
			buy(player, itemId, n)
		end
	end)
	Network.OnServerEvent("ShopSellRequest"):Connect(function(player, itemId)
		if type(itemId) == "string" and sellLimit:CheckRate(player) then
			sell(player, itemId)
		end
	end)
end

return ShopService
