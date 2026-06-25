--@title: KartShopService
--[[@description:
	Server side of the Kart showcase. Buy a locked kart (deduct Coins → grant kart), buy a
	cosmetic skin for an owned kart (deduct → grant → auto-equip), and equip an owned skin (or
	"Default" to restore the original look). Mirrors ShopService's buy pattern; prices come from
	KartShopConfig. Kart equip itself stays on the existing KartEquipRequest (KartService).

	Remotes:
		KartBuyRequest       (C->S) kartId
		KartSkinBuyRequest   (C->S) kartId, skinId
		KartSkinEquipRequest (C->S) kartId, skinId        ("Default" = original look)
		KartShopResult       (S->C) action, ok, id, reason
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)
local KartShopConfig = require(Config.KartShopConfig)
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

local function ownsSkin(player: Player, kartId: string, skinId: string): boolean
	local key = kartId .. ":" .. skinId
	local owned = DataService:Get(player, "OwnedKartSkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == key then
				return true
			end
		end
	end
	return false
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

local function buySkin(player: Player, kartId: string, skinId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "buySkin", false, skinId, "no-profile")
	end
	if not ownsKart(player, kartId) then
		return reply(player, "buySkin", false, skinId, "need-kart")
	end
	local skin = KartShopConfig.skinById(skinId)
	if not skin then
		return reply(player, "buySkin", false, skinId, "unknown")
	end
	if ownsSkin(player, kartId, skinId) then
		return reply(player, "buySkin", false, skinId, "owned")
	end
	local coins = tonumber(DataService:Get(player, "Coins")) or 0
	if coins < skin.Price then
		return reply(player, "buySkin", false, skinId, "not-enough")
	end
	DataService:Increment(player, "Coins", -skin.Price)
	DataService:Update(player, "OwnedKartSkins", function(list)
		list = if type(list) == "table" then table.clone(list) else {}
		table.insert(list, kartId .. ":" .. skinId)
		return list
	end)
	DataService:Update(player, "EquippedKartSkins", function(map)
		map = if type(map) == "table" then table.clone(map) else {}
		map[kartId] = skinId
		return map
	end)
	reply(player, "buySkin", true, skinId)
end

local function equipSkin(player: Player, kartId: string, skinId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "equipSkin", false, skinId, "no-profile")
	end
	if not ownsKart(player, kartId) then
		return reply(player, "equipSkin", false, skinId, "need-kart")
	end
	local restore = skinId == "Default" or skinId == ""
	if not restore and not ownsSkin(player, kartId, skinId) then
		return reply(player, "equipSkin", false, skinId, "not-owned")
	end
	DataService:Update(player, "EquippedKartSkins", function(map)
		map = if type(map) == "table" then table.clone(map) else {}
		map[kartId] = if restore then nil else skinId
		return map
	end)
	reply(player, "equipSkin", true, if restore then "Default" else skinId)
end

function KartShopService:Init()
	Network.getRemoteEvent("KartBuyRequest")
	Network.getRemoteEvent("KartSkinBuyRequest")
	Network.getRemoteEvent("KartSkinEquipRequest")
	Network.getRemoteEvent("KartShopResult")
end

function KartShopService:Start()
	Network.OnServerEvent("KartBuyRequest"):Connect(function(player, kartId)
		if type(kartId) == "string" then
			buyKart(player, kartId)
		end
	end)
	Network.OnServerEvent("KartSkinBuyRequest"):Connect(function(player, kartId, skinId)
		if type(kartId) == "string" and type(skinId) == "string" then
			buySkin(player, kartId, skinId)
		end
	end)
	Network.OnServerEvent("KartSkinEquipRequest"):Connect(function(player, kartId, skinId)
		if type(kartId) == "string" and type(skinId) == "string" then
			equipSkin(player, kartId, skinId)
		end
	end)
end

return KartShopService
