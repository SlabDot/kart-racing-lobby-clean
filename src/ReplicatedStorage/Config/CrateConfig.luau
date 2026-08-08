--!strict
--@title: CrateConfig
--[[@description:
	What each loot box can roll, keyed by the crate's itemId in ItemConfig. Opening one
	(InventoryService:OpenCrate) consumes it and rolls ONE drop by `weight` -- relative, need not sum
	to anything.

	A drop is a GRANT: the same table a shop product or gamepass hands over, so a crate can roll
	Volts, items, karts, abilities, paints, kart skins and ability skins with no new plumbing. Add a
	drop by adding a row.

		{ weight = 12, paints = { "Amethyst" } }
		{ weight = 30, volts = 500 }
		{ weight = 8,  items = { volt_cache = 2 } }
		{ weight = 1,  abilitySkins = { "Rocket_Wingman" }, volts = 250 }   -- stacks fine

	Shared, so the crate UI can preview the odds without asking the server.
]]

local ShopConfig = require(script.Parent.ShopConfig)

export type Drop = ShopConfig.Grant & { weight: number }

local CrateConfig = {}

-- Fraction of a drop's Volts value paid back when it can't be granted -- a skin already owned, an
-- item at its stack cap. Without it the roll is simply lost: the crate is consumed, the grant
-- no-ops, and the reveal still plays. Deliberately well under 1 so a duplicate stays a
-- disappointment, not a farm.
CrateConfig.DuplicateRefund = 0.25

CrateConfig.Crates = {
	crate_basic = {
		{ weight = 50, items = { volt_cache = 1 } },
		{ weight = 30, items = { scrap = 2 } },
		{ weight = 12, items = { sticker_flame = 1 } },
		{ weight = 7, items = { sticker_bolt = 1 } },
		{ weight = 8, paints = { "Crimson" } },
		{ weight = 8, paints = { "Citrus" } },
		{ weight = 5, paints = { "Emerald" } },
		{ weight = 3, modelSkins = { "Kart1_HoverKart" } },
		{ weight = 1, items = { crate_gold = 1 } },
	},
	crate_gold = {
		{ weight = 30, items = { volt_cache = 3 } },
		{ weight = 16, items = { sticker_flame = 1 } },
		{ weight = 16, items = { sticker_bolt = 1 } },
		{ weight = 14, items = { trail_rainbow = 1 } },
		{ weight = 12, paints = { "Emerald" } },
		{ weight = 9, paints = { "Cobalt" } },
		{ weight = 6, items = { crown = 1 } },
		{ weight = 5, paints = { "Amethyst" } },
		{ weight = 4, modelSkins = { "Kart6_Hypercar" } },
		{ weight = 3, modelSkins = { "Kart4_ApexGT" } },
		{ weight = 3, modelSkins = { "Kart5_Slime" } },
		{ weight = 2, abilitySkins = { "NitroBoost_Blue" } },
		{ weight = 1, abilitySkins = { "Rocket_Wingman" } },
	},
} :: { [string]: { Drop } }

function CrateConfig.dropsFor(crateId: string): { Drop }?
	return CrateConfig.Crates[crateId]
end

function CrateConfig.isCrate(itemId: string): boolean
	return CrateConfig.Crates[itemId] ~= nil
end

-- Roll one drop. `rng` is passed in so the server can use its own source and a preview can replay a
-- seed; nil takes the global one.
function CrateConfig.roll(drops: { Drop }, rng: Random?): Drop?
	local total = 0
	for _, drop in drops do
		total += math.max(0, drop.weight)
	end
	if total <= 0 then
		return nil
	end
	local roll = if rng then rng:NextNumber() * total else math.random() * total
	for _, drop in drops do
		roll -= math.max(0, drop.weight)
		if roll <= 0 then
			return drop
		end
	end
	return drops[#drops]
end

-- Odds as percentages, for the "what's inside" preview. Same order as the drop list.
function CrateConfig.oddsFor(crateId: string): { number }
	local drops = CrateConfig.Crates[crateId]
	if not drops then
		return {}
	end
	local total = 0
	for _, drop in drops do
		total += math.max(0, drop.weight)
	end
	local out = {}
	for index, drop in drops do
		out[index] = if total > 0 then math.max(0, drop.weight) / total * 100 else 0
	end
	return out
end

return CrateConfig
