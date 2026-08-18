--!nonstrict
--@title: GarageNewMap
--[[@description:
	HOW MANY unread cosmetics sit behind each garage surface, so every step on the way to one can wear a
	count rather than only the tile at the bottom of the trail. GarageNew answers "is this one item
	unread"; this answers "how much is unread BEHIND this tab / kart / button".

	Each count mirrors the strip it stands for (GarageTiles / GarageAbilitySkins build the same lists),
	so a badge can never point at a tile that isn't there. Pure helper, no Init/Start.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local AbilitySkinConfig = require(Config.AbilitySkinConfig)
local KartShopConfig = require(Config.KartShopConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local Data = require(script.Parent:WaitForChild("GarageData"))
local GarageNew = require(script.Parent:WaitForChild("GarageNew"))

local GarageNewMap = {}

local function one(key: string, id: string?): number
	return if GarageNew.isNew(key, id) then 1 else 0
end

-- Every kart's strip lists the same cans, but OWNERSHIP is per kart, so this has to be asked per kart:
-- a paint bought on Kart3 is unread on Kart3 alone. A paint owned outright is unread on all of them,
-- which is why kartsTab unions the entries instead of summing the counts.
local function addPaints(kartId: string?, out: { [string]: boolean })
	for _, skin in KartShopConfig.Skins do
		local entry = GarageNew.entryFor("OwnedKartSkins", skin.Id, kartId)
		if entry then
			out[entry] = true
		end
	end
end

local function size(set: { [string]: boolean }): number
	local n = 0
	for _ in set do
		n += 1
	end
	return n
end

function GarageNewMap.sprays(kartId: string?): number
	local out = {}
	addPaints(kartId, out)
	return size(out)
end

-- Only the skins the strip would actually list: a personal skin you have no claim on is invisible
-- there (GarageTiles.buildSkinTiles), so it must not count against its kart either.
function GarageNewMap.kartSkins(kartId: string?): number
	if not kartId then
		return 0
	end
	local userId = Players.LocalPlayer.UserId
	local n = 0
	for _, s in KartSkinConfig.skinsFor(kartId) do
		if KartSkinConfig.isInnate(s, userId) or Data.ownsModelSkin(s.Id) then
			n += one("OwnedKartModelSkins", s.Id)
		end
	end
	return n
end

function GarageNewMap.abilitySkins(abilityId: string?): number
	if not abilityId then
		return 0
	end
	local isAdmin = Players.LocalPlayer:GetAttribute("IsAdmin") == true
	local n = 0
	for _, s in AbilitySkinConfig.skinsFor(abilityId) do
		if not (s.AdminOnly and not isAdmin) then
			n += one("OwnedAbilitySkins", s.Id)
		end
	end
	return n
end

-- What one kart OWNS: itself and the skins only it can wear. The sum a total is built from, so nothing
-- shared can live in here or it would be added once per kart.
local function kartOwn(kartId: string): number
	return one("OwnedKarts", kartId) + GarageNewMap.kartSkins(kartId)
end

-- A TILE's count is everything new BEHIND it, not just the item itself — the kart is the door to its
-- own skins AND to the paints it can wear, and a new one the player never opens the kart to see would
-- otherwise be counted nowhere above the strip it is buried in.
function GarageNewMap.kart(kartId: string?): number
	if not kartId then
		return 0
	end
	return kartOwn(kartId) + GarageNewMap.sprays(kartId)
end

function GarageNewMap.ability(abilityId: string?): number
	if not abilityId then
		return 0
	end
	return one("OwnedAbilities", abilityId) + GarageNewMap.abilitySkins(abilityId)
end

-- The rosters are passed in rather than read off GarageState: this stays a pure helper that the state
-- module could itself depend on, and the caller already holds them.
-- kartOwn, NOT kart: paints are unioned across the roster so one owned outright — unread on every kart
-- — is still a single unread can in the tab's total.
function GarageNewMap.kartsTab(roster: { any }): number
	local paints = {}
	local n = 0
	for _, desc in roster do
		n += kartOwn(desc.Id)
		addPaints(desc.Id, paints)
	end
	return n + size(paints)
end

function GarageNewMap.abilitiesTab(roster: { string }): number
	local n = 0
	for _, id in roster do
		n += GarageNewMap.ability(id)
	end
	return n
end

return GarageNewMap
