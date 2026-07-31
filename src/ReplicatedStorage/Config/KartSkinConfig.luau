--@title: KartSkinConfig
--[[@description:
	Per-kart model-swap SKINS for the garage. A skin swaps the kart's DISPLAYED model for a different
	KartTemplates model while keeping the kart's own stats/gameplay — purely cosmetic. Distinct from
	KartShopConfig "paint" (a colour recolour that stacks on top). "Default" (no equipped skin) = the
	kart's own template. Skins are owned globally and equipped per kart. Used by KartShowcaseController
	(preview + UI), KartShopService (validation), and KartService spawn (shows the skin model while racing).

	Adding a skin: author the model, name it exactly `<kartId>_<SkinId suffix>`, drop it in KartTemplates
	alongside the base karts, and add one row here. Nothing else is keyed off the model.
]]

local PriceConfig = require(script.Parent.PriceConfig)

local KartSkinConfig = {}

-- Where a skin comes from. Drives the "Obtained from" line in the garage/crate UI.
-- Garage = buyable for Price; Crate = drop-only (Price is ignored, never listed for sale).
export type Source = "Garage" | "Crate"

export type KartSkin = {
	Id: string,
	Name: string,
	Description: string?, -- flavour line for the garage card; falls back to the base kart's
	Icon: string?, -- "rbxassetid://..." for the garage tile; nil = the tile template's own art
	Rarity: string, -- RarityConfig tier (drives the badge colour)
	Price: number, -- Volts; 0 = not purchasable (Crate skins)
	Model: string, -- KartTemplates child to display instead of the kart's own model
	Source: Source,
	-- Engine voice for this skin, overriding the base kart's while it's equipped. Keys are
	-- KartConfigs.Sounds roles (EngineIdle / EngineDrive / EngineReverse / BoostPop / AmbientLoop);
	-- values are SoundLibrary names, by convention "<SkinId> <Role>". Anything omitted falls through
	-- to the kart's own sound, and a skin with no Sounds at all just sounds like its kart.
	-- Swapped in by KartConfigs.resolveForModel — see SoundManifest's PER-SKIN section.
	Sounds: { [string]: string }?,
	-- PERSONAL skin. The UserIds that START with it, and the only players it can be WON from:
	-- the sole way anyone else gets one is to beat an owner in a 1v1 while they are driving it
	-- (KartWager, settled from Match's payout). Winning does not take it off the owner, and a
	-- winner is not themselves a target -- every copy in circulation traces back to beating a
	-- listed owner in person, so the kart can't spread on its own.
	-- Never sold, never dropped, never handed out by a dev top-up.
	-- Deliberately NOT AdminAuth: that returns true for everyone in Studio, and these are personal.
	Owners: { number }?,
}

-- [kartId] = skins offered on that kart. Ids must be globally unique (ownership is global).
-- Convention: Id == Model == "<kartId>_<Name with no spaces>". Keeping the three equal means a skin
-- is one row here plus one correctly-named model — no cross-referencing table to keep in sync.
local SKINS: { [string]: { KartSkin } } = {
	Kart1 = {
		{
			Id = "Kart1_HoverKart",
			Name = "HoverKart",
			Description = "Flies instead of using traditional wheels.",
			Icon = "rbxassetid://138498861700121",
			Rarity = "Mythic",
			Price = 0,
			Model = "Kart1_HoverKart",
			Source = "Crate",
			-- Electric hover voice + a levitation hum the base ATV has no equivalent for.
			Sounds = {
				EngineIdle = "Kart1_HoverKart EngineIdle",
				EngineDrive = "Kart1_HoverKart EngineDrive",
				EngineReverse = "Kart1_HoverKart EngineReverse",
				AmbientLoop = "Kart1_HoverKart AmbientLoop",
			},
		},
	},
	Kart2 = {
		{
			Id = "Kart2_Voltquad",
			Name = "Voltquad",
			Description = "A storm charged quad. Blue arcs off every wheel.",
			Icon = "rbxassetid://108263167417149",
			Rarity = "Epic",
			Price = 0,
			Model = "Kart2_Voltquad",
			Source = "Crate",
		},
	},
	Kart3 = {
		{ Id = "Kart3_Ambulance", Name = "Ambulance", Rarity = "Epic", Price = 0, Icon = "rbxassetid://105240385939093", Model = "Kart3_Ambulance", Source = "Crate",
			Description = "Emergency livery. Nobody is being rescued." },
	},
	Kart4 = {
		{ Id = "Kart4_ApexGT", Name = "Apex GT", Icon = "rbxassetid://131776729759161", Rarity = "Epic", Price = 0, Model = "Kart4_ApexGT", Source = "Crate",
			Description = "Low, wide and built for the apex it's named after." },
		-- Id/Model keep the BananaDenis spelling; the displayed Name is deliberately just "denis".
		{ Id = "Kart4_BananaDenis", Name = "denis", Icon = "rbxassetid://114109973887695", Rarity = "Legendary", Price = 0, Model = "Kart4_BananaDenis", Source = "Garage",
			Description = "A banana on four wheels. Ripens at speed, bruises on contact.",
			Sounds = {
				EngineIdle = "Kart4_BananaDenis EngineIdle",
				EngineDrive = "Kart4_BananaDenis EngineDrive",
				EngineReverse = "Kart4_BananaDenis EngineReverse",
				BoostPop = "Kart4_BananaDenis BoostPop",
			} },
	},
	Kart5 = {
		{
			Id = "Kart5_HotShot",
			Name = "Hotshot",
			Description = "Wrapped in flames and loud about it. Sounds meaner than the stock Octane.",
			Icon = "rbxassetid://108330694027097",
			Rarity = "Legendary",
			Price = 0,
			Model = "Kart5_HotShot",
			Source = "Crate",
			Sounds = {
				EngineIdle = "Kart5_HotShot EngineIdle",
				EngineDrive = "Kart5_HotShot EngineDrive",
				EngineReverse = "Kart5_HotShot EngineReverse",
				BoostPop = "Kart5_HotShot BoostPop",
			},
		},
	},
	Kart6 = {
		{ Id = "Kart6_Hypercar", Name = "Hypercar", Icon = "rbxassetid://78176430613994", Rarity = "Legendary", Price = 0, Model = "Kart6_Hypercar", Source = "Crate",
			Description = "Supercar bodywork on a kart chassis. Absurd, and worth it." },
		{ Id = "Kart6_ArminSupercar", Name = "Armin's Supercar", Icon = "rbxassetid://131177199405283", Rarity = "Admin", Price = 0, Model = "Kart6_ArminSupercar", Source = "Crate",
			Description = "Don't hit Armin's kart... it has a temper. Only obtainable by defeating Armin in a race.",
			Owners = { 4859807019 }, -- Armin
			Sounds = {
				EngineIdle = "Kart6_ArminSupercar EngineIdle",
				EngineDrive = "Kart6_ArminSupercar EngineDrive",
				EngineReverse = "Kart6_ArminSupercar EngineReverse",
				BoostPop = "Kart6_ArminSupercar BoostPop",
			} },
		{ Id = "Kart6_ShadowDrifter", Name = "Shadow Drifter", Icon = "rbxassetid://117083349697370", Rarity = "Admin", Price = 0, Model = "Kart6_ShadowDrifter", Source = "Crate",
			Description = "Sunder's Drifter. Only obtainable by beating Sunder in a race.",
			Owners = { 5662903226 } }, -- sunder
	},
	Kart7 = {
		{
			Id = "Kart7_RoadHog",
			Name = "Road Hog",
			Description = "All bonnet and bad manners. Takes up more lane than it should.",
			Icon = "rbxassetid://83114000488906",
			Rarity = "Rare",
			Price = 0,
			Model = "Kart7_RoadHog",
			Source = "Crate",
			Sounds = {
				EngineIdle = "Kart7_RoadHog EngineIdle",
				EngineDrive = "Kart7_RoadHog EngineDrive",
				EngineReverse = "Kart7_RoadHog EngineReverse",
				BoostPop = "Kart7_RoadHog BoostPop",
			},
		},
	},
}

-- Prices live in PriceConfig (one file for every purchasable) and are stamped on here, so the Price
-- written in each entry above is a placeholder the stamp overwrites.
for _, list in SKINS do
	PriceConfig.stampPrices("ModelSkins", list)
end

KartSkinConfig.Skins = SKINS

function KartSkinConfig.skinsFor(kartId: string): { KartSkin }
	return SKINS[kartId] or {}
end

function KartSkinConfig.skinById(kartId: string, skinId: string): KartSkin?
	for _, s in KartSkinConfig.skinsFor(kartId) do
		if s.Id == skinId then
			return s
		end
	end
	return nil
end

-- True if `modelName` is a kart used as a skin's swap model, so it must NOT show up as its own kart
-- in the showcase — it's cosmetic-only, reachable only via the skin.
function KartSkinConfig.isSkinModel(modelName: string): boolean
	for _, list in SKINS do
		for _, s in list do
			if s.Model == modelName then
				return true
			end
		end
	end
	return false
end

-- Find a skin by its (globally unique) id across every kart. Returns the skin + the kart it belongs to.
function KartSkinConfig.findSkin(skinId: string): (KartSkin?, string?)
	for kartId, list in SKINS do
		for _, s in list do
			if s.Id == skinId then
				return s, kartId
			end
		end
	end
	return nil, nil
end

function KartSkinConfig.isPersonal(skin: KartSkin): boolean
	return skin.Owners ~= nil
end

-- True for a skin this player is BORN with — no Owners list (public), or their id on it. This is the
-- predicate for "may be granted freely": the starter grant, the KartDevMode top-up and /unlock all
-- read it, so none of them can hand a dev's kart to anyone else. It is NOT "may equip" — a duel
-- winner is false here and still owns the skin. Ownership lives in the profile; ask
-- KartShopService.ownsModelSkin.
function KartSkinConfig.isInnate(skin: KartSkin, userId: number): boolean
	if not skin.Owners then
		return true
	end
	return table.find(skin.Owners, userId) ~= nil
end

function KartSkinConfig.isInnateId(skinId: string, userId: number): boolean
	local skin = KartSkinConfig.findSkin(skinId)
	return skin == nil or KartSkinConfig.isInnate(skin, userId)
end

-- The personal skins `userId` starts with, granted on every profile load so a dev keeps their own
-- kart across a wipe.
function KartSkinConfig.innateSkinIds(userId: number): { string }
	local ids: { string } = {}
	for _, list in SKINS do
		for _, s in list do
			if s.Owners and table.find(s.Owners, userId) then
				table.insert(ids, s.Id)
			end
		end
	end
	return ids
end

-- Only Garage skins are purchasable; a Crate skin's Price is not a valid buy price.
function KartSkinConfig.isPurchasable(skin: KartSkin): boolean
	return skin.Source == "Garage" and skin.Price > 0
end

-- Resolve a template model by name inside KartTemplates. Accepts either a flat folder or one level
-- of grouping subfolders (Base/ + Skins/), so the roster can be organised without touching callers.
-- Only one level deep — a template nested any further won't be found.
function KartSkinConfig.findTemplate(folder: Instance?, modelName: string): Model?
	if not folder then
		return nil
	end
	local direct = folder:FindFirstChild(modelName)
	if direct and direct:IsA("Model") then
		return direct
	end
	for _, sub in folder:GetChildren() do
		if sub:IsA("Folder") then
			local hit = sub:FindFirstChild(modelName)
			if hit and hit:IsA("Model") then
				return hit
			end
		end
	end
	return nil
end

-- The KartTemplates model name to DISPLAY for (kartId, skinId). Default / unknown → the kart itself.
function KartSkinConfig.modelFor(kartId: string, skinId: string?): string
	if skinId and skinId ~= "" and skinId ~= "Default" then
		local s = KartSkinConfig.skinById(kartId, skinId)
		if s then
			return s.Model
		end
	end
	return kartId
end

return KartSkinConfig
