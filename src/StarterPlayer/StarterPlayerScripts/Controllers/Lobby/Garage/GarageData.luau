--!nonstrict
--@title: GarageData
--[[@description:
	Pure read helpers over the player's saved data for the kart garage (KartShowcaseController):
	currency, kart/ability/skin ownership, equipped skins, and per-kart progression. Split out to
	keep the controller under Luau's 200-local-per-function cap.
]]

local CatalogKinds = require(game:GetService("ReplicatedStorage").Config.CatalogKinds)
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

-- Mirrors KartShopService.ownsSkin, and has to keep mirroring it: a bare id is a global unlock (bought
-- or dropped from a crate), "<kartId>:<skinId>" is that kart alone (what a quest ladder pays out).
-- Omit `kartId` for "owned outright", pass one for "wearable on this kart" — the garage always means
-- the second, since it is only ever looking at one kart.
function GarageData.ownsSkin(skinId: string, kartId: string?): boolean
	local owned = DataController:Get("OwnedKartSkins")
	if type(owned) ~= "table" then
		return false
	end
	local scoped = if kartId then `{kartId}:{skinId}` else nil
	for _, k in owned do
		if k == skinId or (scoped and k == scoped) then
			return true
		end
	end
	return false
end

-- An equipped id you no longer OWN is not worn. Ownership can be revoked under a live session (/lock,
-- an admin grant taken back, a migration), and the equip row outlives it — which left the garage
-- shadowing a kart over a skin the player could not see, buy back, or take off, while the panel talked
-- about the kart as if nothing were wrong. Answering "Default" makes every reader agree: the showroom,
-- the CTA, the strips and the preview resync all ask through here.
function GarageData.equippedSkinOf(kartId: string): string
	local map = DataController:Get("EquippedKartSkins")
	local id = if type(map) == "table" and type(map[kartId]) == "string" then map[kartId] else "Default"
	if id ~= "Default" and not GarageData.ownsSkin(id, kartId) then
		return "Default"
	end
	return id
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
	local id = if type(map) == "table" and type(map[abilityId]) == "string" then map[abilityId] else "Default"
	if id ~= "Default" and not GarageData.ownsAbilitySkin(id) then
		return "Default" -- see equippedSkinOf: an unowned equip row is not worn
	end
	return id
end

-- MODEL skins (full model swap) — owned globally, equipped per kart.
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
	local id = if type(map) == "table" and type(map[kartId]) == "string" then map[kartId] else "Default"
	if id ~= "Default" and not GarageData.ownsModelSkin(id) then
		return "Default" -- see equippedSkinOf: an unowned equip row is not worn
	end
	return id
end

-- Is the focused skin the one actually ON the player right now? An equip row for a kart they aren't
-- riding is saved, not worn -- reading the row alone offered Unequip for a skin sitting on Kart7 while
-- they drove Kart5, so reaching it meant taking it off and putting it straight back on. Equipping a
-- skin is what moves them onto its kart (KartShopService.equipKart), and this is the test that says so.
function GarageData.skinIsWorn(kartId: string, equippedSkinId: string, selectedSkinId: string): boolean
	return equippedSkinId == selectedSkinId and GarageData.equippedKart() == kartId
end

-- Ownership by CatalogKinds kind, for callers holding a (kind, id) pair rather than a known one --
-- the shop's Robux tabs, the lobby ability stand. The field to read and whether legacy
-- "<owner>:<id>" entries count both come from the kind's row, so this can't drift from the helpers
-- above or from the server. Unknown kind = false, never a guess.
function GarageData.owns(kind: string, id: string): boolean
	local spec = CatalogKinds.Kinds[kind]
	if not spec then
		return false
	end
	return CatalogKinds.listHas(DataController:Get(spec.ownedField), kind, id)
end

-- Held on ADMIN LOAN: in the owned list without having been bought (a Disco Party grant, a forced
-- pick), and handed back when the event ends. The spawn lifecycle and the loadout invariant refuse
-- anything not owned, which is why a loan is written as ownership at all.
local function onLoan(kind: string, id: string): boolean
	local spec = CatalogKinds.Kinds[kind]
	if not spec then
		return false
	end
	local book = DataController:Get("AdminLoans")
	local shelf = if type(book) == "table" then book[spec.ownedField] else nil
	return type(shelf) == "table" and shelf[id] ~= nil
end

-- What a BUY surface has to ask instead of owns(). The Disco Party pins its ability to the shelf for
-- the people who do not own it; reading the event's own loan as ownership greys that card out for
-- everyone and the shelf sells nobody anything for the whole event.
function GarageData.ownsOutright(kind: string, id: string): boolean
	return GarageData.owns(kind, id) and not onLoan(kind, id)
end

-- The karts a per-kart unlock may land on. Mirrors KartShopService.ownedDrivableKarts, and has to
-- keep mirroring it: OwnedKarts also carries the stat preset and the admin shells, which are not
-- karts a spray can be won for.
local function drivableKarts(): { string }
	local owned = GarageData.ownedKartSet()
	local out: { string } = {}
	for _, kartId in CatalogKinds.Kinds.Karts.ids() do
		if owned[kartId] then
			table.insert(out, kartId)
		end
	end
	return out
end

-- Karts you own that do not wear this spray yet (KartShopService.spraySpots).
function GarageData.spraySpots(skinId: string): { string }
	local out: { string } = {}
	for _, kartId in drivableKarts() do
		if not GarageData.ownsSkin(skinId, kartId) then
			table.insert(out, kartId)
		end
	end
	return out
end

-- Is a SPARE of this thing dead -- nothing left for USE to do with it, so the card offers Sell? The
-- same question the server asks before it mints one (Grants.bornDead) and before it redeems one
-- (InventoryService:RedeemToken), and it has to keep giving the same answer or the card offers a sell
-- the server refuses. Paints are the exception ownership alone gets wrong: a spray unlocks per KART.
function GarageData.spareIsDead(kind: string, id: string): boolean
	if kind == "Paints" then
		return #drivableKarts() > 0 and #GarageData.spraySpots(id) == 0
	end
	return GarageData.ownsOutright(kind, id)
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
