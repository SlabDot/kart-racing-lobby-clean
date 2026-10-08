--!nonstrict
--@title: GarageAbilitySkins
--[[@description:
	ABILITY SKINS sub-mode of the garage rail: builds the cosmetic-skin tiles for the focused ability
	and equips the picked one. Owned globally, equipped per ability; "Default" clears back to the
	ability's own VFX. Split out to keep KartShowcaseController off Luau's 200-local cap.
]]

local Controllers = script:FindFirstAncestor("Controllers")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local AbilitySkinConfig = require(ReplicatedStorage.Config.AbilitySkinConfig)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local RarityConfig = require(ReplicatedStorage.Config.RarityConfig)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local Data = require(Controllers.Lobby.Garage.GarageData)
local Stock = require(Controllers.Lobby.Garage.GarageStock)

local GarageAbilitySkins = {}

-- The tile the picker is parked on. Unlike paint/model skins there is nothing to re-pose on the
-- podium, so this is only the selection highlight; seeing the look is an explicit PREVIEW press.
GarageAbilitySkins.selected = "Default"

function GarageAbilitySkins.syncTo(abilityId: string?)
	GarageAbilitySkins.selected = if abilityId then Data.equippedAbilitySkinOf(abilityId) else "Default"
end

-- The skin the browser is SHOWING for an ability: the rail's selection while the skins sub-mode is
-- open (so the panel tracks what you are about to equip), the equipped one everywhere else. nil = the
-- ability's own default look.
function GarageAbilitySkins.shownSkinOf(abilityId: string?, useSelection: boolean?): string?
	if not abilityId then
		return nil
	end
	local id = if useSelection then GarageAbilitySkins.selected else Data.equippedAbilitySkinOf(abilityId)
	if id == nil or id == "" or id == "Default" then
		return nil
	end
	return id
end

-- Whether the gear the podium is about to WEAR is unowned — the ability itself, or the skin shown on
-- it. Matches what a locked kart does: the showpiece renders as a flat silhouette so the shape reads
-- but the detail stays behind the purchase. `shownSkinOf` returns nil for "Default", the ability's own
-- look, which is owned by anyone who owns the ability. Same exception the podium kart makes: on a
-- shelf right now means shown, not teased.
function GarageAbilitySkins.lockedLookFor(abilityId: string?, useSelection: boolean?): boolean
	if not abilityId then
		return false
	end
	local skinId = GarageAbilitySkins.shownSkinOf(abilityId, useSelection)
	-- ON THE HOURLY SHELF WINS, the same way it does for a kart skin (GarageShowroom.lockedFor): a skin
	-- replaces the look entirely, so not owning the ability under it decides nothing about what is on
	-- screen -- and the shop card that deep-linked here was a picture of the skin, not of a shadow.
	if Stock.skinOnShelf("AbilitySkins", skinId) then
		return false
	end
	if Data.ownedAbilitySet()[abilityId] ~= true and not Stock.offered("Abilities", abilityId) then
		return true
	end
	return skinId ~= nil and not Data.ownsAbilitySkin(skinId) and not Stock.offered("AbilitySkins", skinId)
end

-- Name + art for the ABILITIES browser (info panel and tiles): an equipped skin renames and re-arts
-- the ability, so the roster shows what you actually race with rather than the stock look.
function GarageAbilitySkins.displayFor(abilityId: string, useSelection: boolean?): { name: string, image: string?, emoji: string, description: string }
	local ability = AbilityConfigs.get(abilityId)
	local look = {
		name = if ability then ability.Name else abilityId,
		image = ability and ability.Image,
		emoji = (ability and ability.Icon) or "❓",
		description = (ability and ability.Description) or "",
	}
	local skinId = GarageAbilitySkins.shownSkinOf(abilityId, useSelection)
	local skin = if skinId then AbilitySkinConfig.skinById(abilityId, skinId) else nil
	if skin then
		look.name = skin.Name
		look.image = skin.Icon or look.image
		look.description = skin.Description or look.description
	end
	return look
end

-- Tier for the ABILITIES browser, following the same shown-skin rule as displayFor: the look you race
-- with sets the colour, so an ability and its equipped skin can't disagree between the two rails.
function GarageAbilitySkins.rarityFor(abilityId: string, useSelection: boolean?): string
	return AbilitySkinConfig.rarityOf(abilityId, GarageAbilitySkins.shownSkinOf(abilityId, useSelection))
end

type Tile = {
	id: string,
	name: string,
	rarity: string,
	owned: boolean,
	equipped: boolean,
	icon: string?,
	emoji: string?,
}

-- The "None" tile is the ability's OWN look, so it is owned exactly when the ability is. Treating it
-- as owned unconditionally let a locked ability's default tile read (and price) as unlocked.
local function ownsBase(abilityId: string?): boolean
	return abilityId ~= nil and Data.ownedAbilitySet()[abilityId] == true
end

local function tilesFor(abilityId: string): { Tile }
	local equipped = Data.equippedAbilitySkinOf(abilityId)
	local ability = AbilityConfigs.get(abilityId)
	local baseImage = ability and ability.Image
	local baseEmoji = ability and ability.Icon
	local tiles: { Tile } = {
		-- No skin = the ability's own look, so the tile wears the ability's own tier rather than a
		-- flat Common that made a Rare UFO's default read below its skins.
		{ id = "Default", name = if ability then ability.Name else "Default",
		  rarity = AbilitySkinConfig.rarityOf(abilityId), owned = ownsBase(abilityId),
		  equipped = equipped == "Default", icon = baseImage, emoji = baseEmoji },
	}
	local isAdmin = game:GetService("Players").LocalPlayer:GetAttribute("IsAdmin") == true
	for _, s in AbilitySkinConfig.skinsFor(abilityId) do
		if s.AdminOnly and not isAdmin then
			continue -- admin-exclusive skins never show on a normal player's rail
		end
		table.insert(tiles, {
			id = s.Id,
			name = s.Name,
			rarity = s.Rarity,
			owned = Data.ownsAbilitySkin(s.Id),
			equipped = equipped == s.Id,
			icon = s.Icon or baseImage,
			emoji = baseEmoji,
		})
	end
	return tiles
end

-- Tapping a tile only ever SELECTS — equipping and previewing are the two explicit buttons, so you
-- can line a skin up and look at it before committing.
function GarageAbilitySkins.stateFor(abilityId: string?): { owned: boolean, equipped: boolean, isNone: boolean, name: string, rarity: string }
	local skinId = GarageAbilitySkins.selected
	local isNone = skinId == "Default"
	if not abilityId then
		return { owned = true, equipped = true, isNone = true, name = "None", rarity = "Common" }
	end
	local skin = if isNone then nil else AbilitySkinConfig.skinById(abilityId, skinId)
	return {
		owned = if isNone then ownsBase(abilityId) else Data.ownsAbilitySkin(skinId),
		equipped = Data.equippedAbilitySkinOf(abilityId) == skinId,
		isNone = isNone,
		name = if skin then skin.Name else "None",
		rarity = if skin then skin.Rarity else AbilitySkinConfig.rarityOf(abilityId),
	}
end

-- No-op when the skin isn't owned or is already on — the button is styled to match, this is the guard.
function GarageAbilitySkins.equip(abilityId: string?): boolean
	if not abilityId then
		return false
	end
	local state = GarageAbilitySkins.stateFor(abilityId)
	if not state.owned or state.equipped then
		return false
	end
	Network:FireServer("AbilitySkinEquipRequest", abilityId, GarageAbilitySkins.selected)
	return true
end

-- `makeTile` is the controller's shared chooser-tile builder (same strip as karts/paint/skins).
function GarageAbilitySkins.build(
	abilityId: string?,
	makeTile: (number, string, string, { [string]: any }) -> (),
	onSelect: () -> ()
)
	if not abilityId then
		return
	end
	for i, t in tilesFor(abilityId) do
		local isNone = t.id == "Default"
		-- The TIER, owned or not: the padlock badge is what says locked (same rule as the kart rails and
		-- the info panel's rarity line).
		local sub
		if isNone then
			sub = if t.equipped and t.owned then "✓ Default" else "Default"
		elseif t.equipped then
			sub = "✓ " .. t.rarity
		else
			sub = t.rarity
		end
		local tile = t
		makeTile(i, t.name, sub, {
			image = t.icon or (if isNone then nil else IconConfig.STAR),
			emoji = t.emoji or (if isNone then "⊘" else "✨"),
			accent = RarityConfig.color(t.rarity),
			rarity = t.rarity,
			cardAngle = true, -- the tier plate the in-race ability card wears, at its angle
			locked = false, -- selectable: an unowned skin still has to be reachable to buy it
			-- Re-read live, like the kart/paint/model rails: without this the tile ships the
			-- template's default (no padlock, full-brightness art) and an unbought skin reads as owned.
			showLock = function()
				return not (if isNone then ownsBase(abilityId) else Data.ownsAbilitySkin(tile.id))
			end,
			-- On a shelf today = the padlock without the greying. "Default" is the ABILITY, so it asks
			-- about the ability's own shelf rather than the skin one.
			offered = function()
				return if isNone
					then Stock.offered("Abilities", abilityId)
					else Stock.offered("AbilitySkins", tile.id)
			end,
			-- "Default" is the ability's own look, not a grant, so there is nothing to be new about.
			newEntry = if isNone then nil else { key = "OwnedAbilitySkins", id = tile.id },
			selected = function()
				return tile.id == GarageAbilitySkins.selected
			end,
			activate = function()
				GarageAbilitySkins.selected = tile.id
				onSelect()
			end,
		})
	end
end

return GarageAbilitySkins
