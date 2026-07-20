--!nonstrict
--@title: GarageData
--[[@description:
	Pure read helpers over the player's saved data for the kart garage (KartShowcaseController):
	currency, kart/ability/skin ownership, equipped skins, and per-kart progression. No UI, no scene
	state — every function takes an explicit id and reads DataController. Split out to keep the
	controller under Luau's 200-local-per-function cap. Required as `Data`, read as Data.foo(...).
]]

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)

local GarageData = {}

function GarageData.coins(): number
	return tonumber(DataController:Get("Coins")) or 0
end

function GarageData.equippedKart(): string?
	local id = DataController:Get("EquippedKart")
	return if type(id) == "string" and #id > 0 then id else nil
end

function GarageData.ownedKartSet(): { [string]: boolean }
	local set = {}
	local owned = DataController:Get("OwnedKarts")
	if type(owned) == "table" then
		for _, id in owned do
			set[id] = true
		end
	end
	return set
end

function GarageData.ownedAbilitySet(): { [string]: boolean }
	local set = {}
	local owned = DataController:Get("OwnedAbilities")
	if type(owned) == "table" then
		for _, id in owned do
			set[id] = true
		end
	end
	return set
end

-- Skins are owned GLOBALLY (they drop from crates, not bought per-kart). A legacy "kartId:skinId"
-- entry still counts as owning that skin.
function GarageData.ownsSkin(skinId: string): boolean
	local owned = DataController:Get("OwnedKartSkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == skinId or (type(k) == "string" and k:match(":" .. skinId .. "$")) then
				return true
			end
		end
	end
	return false
end

function GarageData.equippedSkinOf(kartId: string): string
	local map = DataController:Get("EquippedKartSkins")
	if type(map) == "table" and type(map[kartId]) == "string" then
		return map[kartId]
	end
	return "Default"
end

-- ABILITY skins (cosmetic VFX swap) — owned globally, equipped per ability. Same legacy
-- "<AbilityId>:<SkinId>" tolerance as the kart helpers.
function GarageData.ownsAbilitySkin(skinId: string): boolean
	local owned = DataController:Get("OwnedAbilitySkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == skinId or (type(k) == "string" and k:match(":" .. skinId .. "$")) then
				return true
			end
		end
	end
	return false
end

function GarageData.equippedAbilitySkinOf(abilityId: string): string
	local map = DataController:Get("EquippedAbilitySkins")
	if type(map) == "table" and type(map[abilityId]) == "string" then
		return map[abilityId]
	end
	return "Default"
end

-- MODEL skins (full model swap) — owned globally, equipped per kart. Mirrors the paint helpers above.
function GarageData.ownsModelSkin(skinId: string): boolean
	local owned = DataController:Get("OwnedKartModelSkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == skinId then
				return true
			end
		end
	end
	return false
end

function GarageData.equippedModelSkinOf(kartId: string): string
	local map = DataController:Get("EquippedKartModelSkins")
	if type(map) == "table" and type(map[kartId]) == "string" then
		return map[kartId]
	end
	return "Default"
end

-- Per-kart progression + play data (server-owned maps keyed by kart id; missing = 0/level 1).
function GarageData.mapGet(key: string, kartId: string): number
	local m = DataController:Get(key)
	if type(m) == "table" then
		return tonumber(m[kartId]) or 0
	end
	return 0
end

function GarageData.kartLevelOf(kartId: string): number
	return math.max(1, GarageData.mapGet("KartLevels", kartId))
end

function GarageData.kartXpOf(kartId: string): number
	return GarageData.mapGet("KartXP", kartId)
end

function GarageData.kartPlaysOf(kartId: string): number
	return GarageData.mapGet("KartPlays", kartId)
end

return GarageData
