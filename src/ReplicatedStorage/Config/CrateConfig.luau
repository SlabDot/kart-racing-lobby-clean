--!strict
--@title: CrateConfig
--[[@description:
	Drop tables for crate items (keyed by the crate's itemId in ItemConfig). Opening a
	crate (InventoryService.openCrate) consumes one and rolls one drop by `weight`
	(relative, need not sum to 100). `min`/`max` (default 1) give the granted quantity.
	Shared server/client so the shop/crate UI can preview the odds.
]]

-- A drop grants either an inventory item (itemId) OR a kart skin (skin = KartShopConfig skin id,
-- owned globally). Exactly one of itemId/skin is set.
export type Drop = { itemId: string?, skin: string?, weight: number, min: number?, max: number? }

local CrateConfig = {}

-- Fraction of a skin's shop price paid back when a crate rolls a skin the player already owns.
-- Without it the roll is simply lost: the crate is consumed, the grant no-ops, and the reveal still
-- plays. Deliberately well under 1 so a duplicate stays a disappointment, not a farm.
CrateConfig.DuplicateRefund = 0.25

CrateConfig.Crates = {
	crate_basic = {
		{ itemId = "volt_cache", weight = 50, min = 1, max = 2 },
		{ itemId = "scrap", weight = 30, min = 1, max = 3 },
		{ itemId = "sticker_flame", weight = 12 },
		{ itemId = "sticker_bolt", weight = 7 },
		{ skin = "Crimson", weight = 8 },
		{ skin = "Ocean", weight = 8 },
		{ skin = "Slime", weight = 5 },
		{ itemId = "crate_gold", weight = 1 },
	},
	crate_gold = {
		{ itemId = "volt_cache", weight = 30, min = 2, max = 4 },
		{ itemId = "sticker_flame", weight = 16 },
		{ itemId = "sticker_bolt", weight = 16 },
		{ itemId = "trail_rainbow", weight = 14 },
		{ skin = "Bubblegum", weight = 12 },
		{ skin = "Midnight", weight = 9 },
		{ skin = "Gold", weight = 5 },
		{ itemId = "crown", weight = 6 },
	},
} :: { [string]: { Drop } }

function CrateConfig.dropsFor(crateId: string): { Drop }?
	return CrateConfig.Crates[crateId]
end

return CrateConfig
