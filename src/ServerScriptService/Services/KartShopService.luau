--@title: KartShopService
--[[@description:
	Server side of the Kart showcase. Buy a locked kart (deduct Coins → grant kart) and equip an
	owned skin (or "Default" to restore the original look). Skins are NOT bought — they drop from
	crates (InventoryService calls GrantSkin) and are owned GLOBALLY (one unlock → usable on any
	kart). Kart equip itself stays on the existing KartEquipRequest (KartService).

	Remotes:
		KartBuyRequest            (C->S) kartId
		KartSkinEquipRequest      (C->S) kartId, skinId   (paint recolour; "Default" = original)
		KartModelSkinEquipRequest (C->S) kartId, skinId   (model swap; "Default" = the kart's own model)
		KartShopResult            (S->C) action, ok, id, reason
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)
local KartShopConfig = require(Config.KartShopConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local DataService = require(ServerScriptService.Services.DataService)

local KartShopService = {}

local function reply(player: Player, action: string, ok: boolean, id: string, reason: string?)
	Network:FireClient("KartShopResult", player, action, ok, id, reason or "")
end

local function ownsKart(player: Player, kartId: string): boolean
	local owned = DataService:Get(player, "OwnedKarts")
	if type(owned) == "table" then
		for _, id in owned do
			if id == kartId then
				return true
			end
		end
	end
	return false
end

-- Skins are owned GLOBALLY now (drop from crates). A legacy "kartId:skinId" entry still counts.
function KartShopService.ownsSkin(player: Player, skinId: string): boolean
	local owned = DataService:Get(player, "OwnedKartSkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == skinId or (type(k) == "string" and k:match(":" .. skinId .. "$")) then
				return true
			end
		end
	end
	return false
end

-- Grant a skin into the global OwnedKartSkins set. Called by InventoryService on a crate drop.
-- Returns true if it was newly granted.
function KartShopService.GrantSkin(player: Player, skinId: string): boolean
	if not KartShopConfig.skinById(skinId) then
		return false
	end
	if KartShopService.ownsSkin(player, skinId) then
		return false
	end
	DataService:Update(player, "OwnedKartSkins", function(list)
		list = if type(list) == "table" then table.clone(list) else {}
		table.insert(list, skinId)
		return list
	end)
	return true
end

local function buyKart(player: Player, kartId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "buyKart", false, kartId, "no-profile")
	end
	if not KartConfigs.exists(kartId) then
		return reply(player, "buyKart", false, kartId, "unknown")
	end
	if ownsKart(player, kartId) then
		return reply(player, "buyKart", false, kartId, "owned")
	end
	local price = KartShopConfig.priceOf(kartId)
	if not price then
		return reply(player, "buyKart", false, kartId, "not-for-sale")
	end
	local coins = tonumber(DataService:Get(player, "Coins")) or 0
	if coins < price then
		return reply(player, "buyKart", false, kartId, "not-enough")
	end
	DataService:Increment(player, "Coins", -price)
	DataService:Update(player, "OwnedKarts", function(list)
		list = if type(list) == "table" then table.clone(list) else {}
		table.insert(list, kartId)
		return list
	end)
	reply(player, "buyKart", true, kartId)
end

local function equipSkin(player: Player, kartId: string, skinId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "equipSkin", false, skinId, "no-profile")
	end
	if not ownsKart(player, kartId) then
		return reply(player, "equipSkin", false, skinId, "need-kart")
	end
	local restore = skinId == "Default" or skinId == ""
	if not restore and not KartShopService.ownsSkin(player, skinId) then
		return reply(player, "equipSkin", false, skinId, "not-owned")
	end
	DataService:Update(player, "EquippedKartSkins", function(map)
		map = if type(map) == "table" then table.clone(map) else {}
		map[kartId] = if restore then nil else skinId
		return map
	end)
	reply(player, "equipSkin", true, if restore then "Default" else skinId)
end

-- MODEL skins (full model swap) — mirror the paint flow: owned globally, equipped per kart.
function KartShopService.ownsModelSkin(player: Player, skinId: string): boolean
	local owned = DataService:Get(player, "OwnedKartModelSkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == skinId then
				return true
			end
		end
	end
	return false
end

-- Grant a model skin into the global set. For crate drops / premium unlocks. True if newly granted.
function KartShopService.GrantModelSkin(player: Player, skinId: string): boolean
	if not KartSkinConfig.findSkin(skinId) then
		return false
	end
	if KartShopService.ownsModelSkin(player, skinId) then
		return false
	end
	DataService:Update(player, "OwnedKartModelSkins", function(list)
		list = if type(list) == "table" then table.clone(list) else {}
		table.insert(list, skinId)
		return list
	end)
	return true
end

local function equipModelSkin(player: Player, kartId: string, skinId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "equipModelSkin", false, skinId, "no-profile")
	end
	if not ownsKart(player, kartId) then
		return reply(player, "equipModelSkin", false, skinId, "need-kart")
	end
	local restore = skinId == "Default" or skinId == ""
	-- The skin must exist AND belong to this kart (its id is offered under kartId in the config).
	if not restore and not KartSkinConfig.skinById(kartId, skinId) then
		return reply(player, "equipModelSkin", false, skinId, "unknown")
	end
	if not restore and not KartShopService.ownsModelSkin(player, skinId) then
		return reply(player, "equipModelSkin", false, skinId, "not-owned")
	end
	DataService:Update(player, "EquippedKartModelSkins", function(map)
		map = if type(map) == "table" then table.clone(map) else {}
		map[kartId] = if restore then nil else skinId
		return map
	end)
	reply(player, "equipModelSkin", true, if restore then "Default" else skinId)
end

function KartShopService:Init()
	Network.getRemoteEvent("KartBuyRequest")
	Network.getRemoteEvent("KartSkinEquipRequest")
	Network.getRemoteEvent("KartModelSkinEquipRequest")
	Network.getRemoteEvent("KartShopResult")
end

function KartShopService:Start()
	Network.OnServerEvent("KartBuyRequest"):Connect(function(player, kartId)
		if type(kartId) == "string" then
			buyKart(player, kartId)
		end
	end)
	Network.OnServerEvent("KartSkinEquipRequest"):Connect(function(player, kartId, skinId)
		if type(kartId) == "string" and type(skinId) == "string" then
			equipSkin(player, kartId, skinId)
		end
	end)
	Network.OnServerEvent("KartModelSkinEquipRequest"):Connect(function(player, kartId, skinId)
		if type(kartId) == "string" and type(skinId) == "string" then
			equipModelSkin(player, kartId, skinId)
		end
	end)
end

return KartShopService
