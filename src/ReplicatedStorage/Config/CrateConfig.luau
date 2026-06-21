--!strict
--@title: CrateConfig
--[[@description:
	Drop tables for crate items (keyed by the crate's itemId in ItemConfig). Opening a
	crate (InventoryService.openCrate) consumes one and rolls one drop by `weight`
	(relative, need not sum to 100). `min`/`max` (default 1) give the granted quantity.
	Shared server/client so the shop/crate UI can preview the odds.
]]

export type Drop = { itemId: string, weight: number, min: number?, max: number? }

local CrateConfig = {}

CrateConfig.Crates = {
	crate_basic = {
		{ itemId = "volt_cache", weight = 50, min = 1, max = 2 },
		{ itemId = "scrap", weight = 30, min = 1, max = 3 },
		{ itemId = "sticker_flame", weight = 12 },
		{ itemId = "sticker_bolt", weight = 7 },
		{ itemId = "crate_gold", weight = 1 },
	},
	crate_gold = {
		{ itemId = "volt_cache", weight = 30, min = 2, max = 4 },
		{ itemId = "sticker_flame", weight = 22 },
		{ itemId = "sticker_bolt", weight = 22 },
		{ itemId = "trail_rainbow", weight = 18 },
		{ itemId = "crown", weight = 8 },
	},
} :: { [string]: { Drop } }

function CrateConfig.dropsFor(crateId: string): { Drop }?
	return CrateConfig.Crates[crateId]
end

return CrateConfig
