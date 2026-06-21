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
local ItemConfig = require(Config.ItemConfig)
local CrateConfig = require(Config.CrateConfig)

local ServerScriptService = game:GetService("ServerScriptService")
local DataService = require(ServerScriptService.Services.DataService)

local InventoryService = {}

local function reply(player: Player, action: string, ok: boolean, reason: string?, extra: any?)
	Network:FireClient("InventoryResult", player, action, ok, reason or "", extra)
end

function InventoryService:GetCount(player: Player, itemId: string): number
	local inv = DataService:Get(player, "Inventory")
	return if type(inv) == "table" then tonumber(inv[itemId]) or 0 else 0
end

function InventoryService:AddItem(player: Player, itemId: string, qty: number?)
	local item = ItemConfig.get(itemId)
	if not item then
		return
	end
	local n = math.floor(qty or 1)
	if n <= 0 then
		return
	end
	DataService:Update(player, "Inventory", function(inv)
		local copy = table.clone(inv or {})
		copy[itemId] = math.min(item.maxStack, (copy[itemId] or 0) + n)
		return copy
	end)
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
	end
	return true
end

-- Consume one crate, roll a single weighted drop, grant it. Returns (ok, reason, wonItemId, qty).
function InventoryService:OpenCrate(player: Player, crateId: string): (boolean, string?, string?, number?)
	local drops = CrateConfig.dropsFor(crateId)
	if not drops or #drops == 0 then
		return false, "not-a-crate"
	end
	if not self:RemoveItem(player, crateId, 1) then
		return false, "none-owned"
	end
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
	local qty = math.random(chosen.min or 1, chosen.max or 1)
	self:AddItem(player, chosen.itemId, qty)
	return true, nil, chosen.itemId, qty
end

function InventoryService:Init()
	Network.getRemoteEvent("CrateOpenRequest")
	Network.getRemoteEvent("ItemUseRequest")
	Network.getRemoteEvent("InventoryResult")
end

function InventoryService:Start()
	Network.OnServerEvent("CrateOpenRequest"):Connect(function(player, crateId)
		if type(crateId) ~= "string" then
			return
		end
		local ok, reasonOrNil, wonItem, qty = self:OpenCrate(player, crateId)
		if ok then
			reply(player, "open", true, nil, { itemId = wonItem, qty = qty })
		else
			reply(player, "open", false, reasonOrNil)
		end
	end)

	Network.OnServerEvent("ItemUseRequest"):Connect(function(player, itemId)
		if type(itemId) ~= "string" then
			return
		end
		reply(player, "use", self:UseItem(player, itemId), nil, { itemId = itemId })
	end)
end

return InventoryService
