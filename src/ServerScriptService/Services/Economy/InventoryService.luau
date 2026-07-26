--@title: InventoryService
--[[@description:
	Owns the player Inventory profile field (itemId -> quantity). Provides add/remove/count
	plus crate opening (weighted roll from CrateConfig) and consumable use (a consumable
	grants its ItemConfig `value` in Volts). All writes go through DataService, so the
	client sees inventory changes via its replica (DataController:Get("Inventory")).

	Remotes:
		CrateOpenRequest (C->S) crateId
		ItemUseRequest   (C->S) itemId
		InventoryResult  (S->C) action, ok, reason, extra   -- extra={itemId,qty} on crate open
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local ItemConfig = require(Config.ItemConfig)
local CrateConfig = require(Config.CrateConfig)
local ItemShopConfig = require(Config.ItemShopConfig)
local KartShopConfig = require(Config.KartShopConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)

local ServerScriptService = game:GetService("ServerScriptService")
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local KartShopService = Import("KartShopService")
local Analytics = Import("Analytics")

local InventoryService = {}

-- Per second. Each crate open is a weighted roll plus a profile write, so it is the one remote here
-- worth being strict about; using a consumable is cheaper and players do spam it.
local OPEN_RATE = 2
local USE_RATE = 5

local function reply(player: Player, action: string, ok: boolean, reason: string?, extra: any?)
	Network:FireClient("InventoryResult", player, action, ok, reason or "", extra)
end

-- Volts paid when a roll can't actually be granted (duplicate skin, full stack). Returns what was
-- paid so the reveal can show it.
local function payRefund(player: Player, amount: number, sku: string): number
	if amount <= 0 then
		return 0
	end
	DataService:Increment(player, "Coins", amount)
	Analytics.earnedVolts(player, amount, AnalyticsConfig.Transaction.DuplicateRefund, sku)
	return amount
end

function InventoryService:GetCount(player: Player, itemId: string): number
	local inv = DataService:Get(player, "Inventory")
	return if type(inv) == "table" then tonumber(inv[itemId]) or 0 else 0
end

-- `source` is an AnalyticsConfig.RewardSource: an item arriving is inflow whether it was bought,
-- rolled out of a crate, or handed over by an admin, and the ledger can only separate them if the
-- caller says which.
-- Returns how many were ACTUALLY added, which is less than `qty` at the stack cap and zero for a
-- maxStack-1 cosmetic already owned. Callers that paid for the item have to handle the shortfall --
-- silently clamping is how a crate reward disappears.
function InventoryService:AddItem(player: Player, itemId: string, qty: number?, source: string?): number
	local item = ItemConfig.get(itemId)
	if not item then
		return 0
	end
	local n = math.floor(qty or 1)
	if n <= 0 then
		return 0
	end
	local added = 0
	DataService:Update(player, "Inventory", function(inv)
		local copy = table.clone(inv or {})
		local before = copy[itemId] or 0
		local after = math.min(item.maxStack, before + n)
		added = after - before
		copy[itemId] = after
		return copy
	end)
	if added <= 0 then
		return 0
	end
	Analytics.reward(player, AnalyticsConfig.RewardKind.Item, itemId, source or AnalyticsConfig.RewardSource.Crate)
	if CrateConfig.dropsFor(itemId) then
		Analytics.funnel(player, "Crate", "CrateObtained", { crateId = itemId })
	end
	return added
end

function InventoryService:RemoveItem(player: Player, itemId: string, qty: number?): boolean
	local n = math.floor(qty or 1)
	if n <= 0 or self:GetCount(player, itemId) < n then
		return false
	end
	DataService:Update(player, "Inventory", function(inv)
		local copy = table.clone(inv or {})
		local left = (copy[itemId] or 0) - n
		copy[itemId] = if left > 0 then left else nil
		return copy
	end)
	return true
end

-- Consume one consumable: grant its Volt value. Returns false if not owned / not consumable.
function InventoryService:UseItem(player: Player, itemId: string): boolean
	local item = ItemConfig.get(itemId)
	if not item or item.kind ~= "consumable" then
		return false
	end
	if not self:RemoveItem(player, itemId, 1) then
		return false
	end
	if item.value > 0 then
		DataService:Increment(player, "Coins", item.value)
		Analytics.earnedVolts(player, item.value, AnalyticsConfig.Transaction.ItemUsed, itemId)
	end
	return true
end

-- Consume one crate, roll a single weighted drop, grant it. A drop is either an inventory item
-- (itemId) or a kart skin (skin). Returns (ok, reason, extra) where extra describes the reward
-- for the client reveal: { itemId, qty } or { skin }.
function InventoryService:OpenCrate(player: Player, crateId: string): (boolean, string?, { [string]: any }?)
	local drops = CrateConfig.dropsFor(crateId)
	if not drops or #drops == 0 then
		return false, "not-a-crate"
	end
	if not self:RemoveItem(player, crateId, 1) then
		return false, "none-owned"
	end
	Analytics.funnel(player, "Crate", "OpenPressed", { crateId = crateId })
	local total = 0
	for _, d in drops do
		total += d.weight
	end
	local roll = math.random() * total
	local chosen = drops[#drops]
	for _, d in drops do
		roll -= d.weight
		if roll <= 0 then
			chosen = d
			break
		end
	end
	if chosen.skin then
		local granted = KartShopService.GrantSkin(player, chosen.skin, AnalyticsConfig.RewardSource.Crate)
		Analytics.funnel(player, "Crate", "RewardShown", { crateId = crateId, rarity = "skin" })
		if granted then
			return true, nil, { skin = chosen.skin }
		end
		local skin = KartShopConfig.skinById(chosen.skin)
		local refund = payRefund(player, math.floor((skin and skin.Price or 0) * CrateConfig.DuplicateRefund), chosen.skin)
		return true, nil, { skin = chosen.skin, duplicate = true, refund = refund }
	end
	local qty = math.random(chosen.min or 1, chosen.max or 1)
	local added = self:AddItem(player, chosen.itemId, qty, AnalyticsConfig.RewardSource.Crate)
	Analytics.funnel(player, "Crate", "RewardShown", { crateId = crateId, rarity = chosen.itemId })
	-- At the stack cap the surplus would vanish, so it is paid out at the same rate selling it would
	-- have returned.
	local lost = qty - added
	local refund = 0
	if lost > 0 then
		local item = ItemConfig.get(chosen.itemId)
		refund = payRefund(player, math.floor((item and item.value or 0) * ItemShopConfig.SellRate) * lost, chosen.itemId)
	end
	return true, nil, { itemId = chosen.itemId, qty = added, duplicate = added == 0, refund = refund }
end

function InventoryService:Init()
	Network.getRemoteEvent("CrateOpenRequest")
	Network.getRemoteEvent("ItemUseRequest")
	Network.getRemoteEvent("InventoryResult")
end

function InventoryService:Start()
	local openLimit = RateLimit.New(OPEN_RATE)
	local useLimit = RateLimit.New(USE_RATE)

	Network.OnServerEvent("CrateOpenRequest"):Connect(function(player, crateId)
		if type(crateId) ~= "string" or not openLimit:CheckRate(player) then
			return
		end
		local ok, reasonOrNil, extra = self:OpenCrate(player, crateId)
		if ok then
			reply(player, "open", true, nil, extra)
		else
			reply(player, "open", false, reasonOrNil)
		end
	end)

	Network.OnServerEvent("ItemUseRequest"):Connect(function(player, itemId)
		if type(itemId) ~= "string" or not useLimit:CheckRate(player) then
			return
		end
		reply(player, "use", self:UseItem(player, itemId), nil, { itemId = itemId })
	end)
end

return InventoryService
