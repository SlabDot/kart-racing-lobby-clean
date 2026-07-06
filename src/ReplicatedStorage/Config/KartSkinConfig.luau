--@title: KartSkinConfig
--[[@description:
	Per-kart model-swap SKINS for the garage. A skin swaps the kart's DISPLAYED model for a different
	KartTemplates model (e.g. Kart5's premium skin is the Kart8 model) while keeping the kart's own
	stats/gameplay — purely cosmetic. Distinct from KartShopConfig "paint" (a colour recolour that
	stacks on top). "Default" (no equipped skin) = the kart's own template. Skins are owned globally
	and equipped per kart. Used by KartShowcaseController (preview + UI), KartShopService (validation),
	and KartService spawn (shows the skin model while racing).
]]

local KartSkinConfig = {}

export type KartSkin = {
	Id: string,
	Name: string,
	Rarity: string, -- RarityConfig tier (drives the badge colour)
	Price: number, -- Volts; 0 = free
	Model: string, -- KartTemplates child to display instead of the kart's own model
}

-- [kartId] = skins offered on that kart. Ids must be globally unique (ownership is global).
local SKINS: { [string]: { KartSkin } } = {
	Kart5 = {
		{ Id = "Kart5_Titan", Name = "Titan", Rarity = "Legendary", Price = 5000, Model = "Kart8" },
	},
}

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

-- True if `modelName` is a kart used as a skin's swap model (e.g. Kart8 = Kart5's Titan skin), so it
-- must NOT show up as its own kart in the showcase — it's cosmetic-only, reachable only via the skin.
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
