--@title: AbilitySkinConfig
--[[@description:
	Per-ability cosmetic SKINS for the garage. A skin swaps the ability's DISPLAYED VFX for an
	alternate look (assets at RS.Shared.Assets.AbilityAssets.<AbilityId>.Skins.<skinId>) while
	keeping the ability's gameplay identical — purely cosmetic. "Default" (no equipped skin) = the
	ability's own VFX. Skins are owned GLOBALLY and equipped per ability. Mirrors KartSkinConfig.
	Used by AbilityLoadoutPanel (preview + UI), AbilitySkinService (validation), and KartService
	spawn (stamps Skin_<abilityId> so ability VFX pick the equipped variant).
]]

local AbilitySkinConfig = {}

export type AbilitySkin = {
	Id: string,
	Name: string,
	Rarity: string, -- RarityConfig tier (drives the badge colour)
	Price: number, -- Volts; 0 = free. Owned via grant (crate/premium), not a coin buy.
}

-- [abilityId] = skins offered on that ability. Ids must be globally unique (ownership is global).
-- Placeholder catalogue: the Skins asset folders (RS.Shared.Assets.AbilityAssets.<id>.Skins.<skinId>)
-- ship in the place file and are still sparse — art lands later; these entries wire the economy/UI now.
local SKINS: { [string]: { AbilitySkin } } = {
	NitroBoost = {
		{ Id = "NitroBoost_Plasma", Name = "Plasma", Rarity = "Epic", Price = 1500 },
		{ Id = "NitroBoost_Aurora", Name = "Aurora", Rarity = "Legendary", Price = 3000 },
	},
	Magnetizer = {
		{ Id = "Magnetizer_Voidpull", Name = "Voidpull", Rarity = "Rare", Price = 1000 },
	},
}

AbilitySkinConfig.Skins = SKINS

function AbilitySkinConfig.skinsFor(abilityId: string): { AbilitySkin }
	return SKINS[abilityId] or {}
end

function AbilitySkinConfig.skinById(abilityId: string, skinId: string): AbilitySkin?
	for _, s in AbilitySkinConfig.skinsFor(abilityId) do
		if s.Id == skinId then
			return s
		end
	end
	return nil
end

-- Find a skin by its (globally unique) id across every ability. Returns the skin + its ability id.
function AbilitySkinConfig.findSkin(skinId: string): (AbilitySkin?, string?)
	for abilityId, list in SKINS do
		for _, s in list do
			if s.Id == skinId then
				return s, abilityId
			end
		end
	end
	return nil, nil
end

return AbilitySkinConfig
