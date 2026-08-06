--!strict
--@title: AbilityIcon
--[[@description:
	Resolves the icon, NAME, and rarity tier a player actually sees for an ability. An equipped ability
	skin's Icon is the art they play with, so it wins over the base ability's Image (AbilitySkinConfig:
	a nil Icon means "inherit the parent ability's"); its Name and rarity likewise outrank the ability's.
	Single source of truth for the loadout picker, garage codex, and the in-race HUD so a skinned
	ability (e.g. SlimeThrow's Tomato) reads the same everywhere.
	Plain helper (no Init/Start).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage:WaitForChild("Config")
local AbilitySkinConfig = require(Config:WaitForChild("AbilitySkinConfig"))
local RarityConfig = require(Config:WaitForChild("RarityConfig"))
local AbilityConfigs = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Abilities"))

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)

local AbilityIcon = {}

local function equippedSkinId(abilityId: string): string?
	local equipped: any = DataController:Get("EquippedAbilitySkins")
	local skinId = if type(equipped) == "table" then equipped[abilityId] else nil
	return if type(skinId) == "string" and skinId ~= "" then skinId else nil
end

-- The image asset for `abilityId` given the player's equipped skin; nil for emoji-only abilities.
function AbilityIcon.image(abilityId: string?): string?
	if type(abilityId) ~= "string" or abilityId == "" then
		return nil
	end
	local skinId = equippedSkinId(abilityId)
	if skinId then
		local skin = AbilitySkinConfig.skinById(abilityId, skinId)
		if skin and type(skin.Icon) == "string" and skin.Icon ~= "" then
			return skin.Icon
		end
	end
	local cfg = AbilityConfigs.get(abilityId)
	return cfg and cfg.Image
end

-- The label for `abilityId`: an equipped skin renames the ability it's worn on ("Tomato Throw", not
-- "Slime Throw"), so the card the player reads matches the art on it. Falls back to the ability's Name.
function AbilityIcon.name(abilityId: string?): string?
	if type(abilityId) ~= "string" or abilityId == "" then
		return nil
	end
	local skinId = equippedSkinId(abilityId)
	if skinId then
		local skin = AbilitySkinConfig.skinById(abilityId, skinId)
		if skin and skin.Name ~= "" then
			return skin.Name
		end
	end
	local cfg = AbilityConfigs.get(abilityId)
	return cfg and cfg.Name
end

-- The tier `abilityId` presents as with the player's equipped skin on it — same rule as the art, so the
-- HUD card and the garage rail can't disagree about a skinned ability's colour.
function AbilityIcon.rarity(abilityId: string?): string?
	if type(abilityId) ~= "string" or abilityId == "" then
		return nil
	end
	return AbilitySkinConfig.rarityOf(abilityId, equippedSkinId(abilityId))
end

-- The character a slot draws when there's no image, and what colour to draw it. An ADMIN ability is
-- deliberately anonymous: a green "?" rather than its own emoji, so a gifted ability reads as one of
-- the dev-only set at a glance instead of as a normal ability nobody else happens to have. There is no
-- uploaded question-mark asset — this is a glyph, drawn in the Admin tier's green.
-- Everything else keeps its emoji, uncoloured (the caller's own text colour stands).
function AbilityIcon.glyph(abilityId: string?): (string, Color3?)
	local cfg = if type(abilityId) == "string" then AbilityConfigs.get(abilityId) else nil
	if cfg and cfg.AdminOnly then
		return "?", RarityConfig.color("Admin")
	end
	return (cfg and cfg.Icon) or "❓", nil
end

return AbilityIcon
