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

-- NO KART SKINS in either crate. A kart model skin is sold or earned, never rolled.
--
-- The two crates split the cosmetic pool rather than sharing it: the Basic Wheel is the spray shelf,
-- the Exclusive Wheel is the ability-skin shelf. That is what makes the second price point mean
-- something -- the same table behind both would leave the dearer crate selling nothing new.
CrateConfig.Crates = {
	-- SPRAYS ONLY, banded by the tiers in KartShopConfig.Rarities. Weights total 100, so each one IS
	-- its percentage: Common 60 (12x5), Rare 24 (6x4), Epic 12 (3x4), Legendary 3 (1x3), Mythic 1.
	-- VIP is the one spray left out -- the gamepass grants it, and a crate must not undercut a pass.
	crate_basic = {
		{ weight = 12, paints = { "Crimson" } },
		{ weight = 12, paints = { "Citrus" } },
		{ weight = 12, paints = { "Emerald" } },
		{ weight = 12, paints = { "Cobalt" } },
		{ weight = 12, paints = { "Amethyst" } },

		{ weight = 6, paints = { "Studs" } },
		{ weight = 6, paints = { "Fabricator" } },
		{ weight = 6, paints = { "Timber" } },
		{ weight = 6, paints = { "Hazard" } },

		{ weight = 3, paints = { "Error404" } },
		{ weight = 3, paints = { "Slime" } },
		{ weight = 3, paints = { "Malachite" } },
		{ weight = 3, paints = { "Glacier" } },

		{ weight = 1, paints = { "SugarRush" } },
		{ weight = 1, paints = { "Nether" } },
		{ weight = 1, paints = { "Diamond" } },

		{ weight = 1, paints = { "Rainbow" } },
	},
	-- ABILITY SKINS. Weights are out of 1500 so the authored bands land exactly: Rare 60% (225x4),
	-- Epic 24% (72x5), Legendary 5% (25x3), Mythic 1% (15), and 10% (150) rolls Volts instead so the
	-- four printed percentages stay literally true rather than being normalised up to fill the gap.
	-- Shield_Crimson is deliberately absent: it is AdminOnly.
	crate_gold = {
		{ weight = 225, abilitySkins = { "Magnetizer_Voidpull" } },
		{ weight = 225, abilitySkins = { "NitroBoost_Blue" } },
		{ weight = 225, abilitySkins = { "TNTDrop_TimeBomb" } },
		{ weight = 225, abilitySkins = { "BEWARE_Industrial" } },

		{ weight = 72, abilitySkins = { "SlimeThrow_Tomato" } },
		{ weight = 72, abilitySkins = { "Jump_Chopper" } },
		{ weight = 72, abilitySkins = { "Shield_Aegis" } },
		{ weight = 72, abilitySkins = { "BalloonBoost_Paraglider" } },
		{ weight = 72, abilitySkins = { "BlackHole_Tornado" } },

		{ weight = 25, abilitySkins = { "Rocket_Wingman" } },
		{ weight = 25, abilitySkins = { "DiscoFever_Sun" } },
		{ weight = 25, abilitySkins = { "BlackHole_Singularity" } },

		{ weight = 15, abilitySkins = { "UFO_Mothership" } },

		{ weight = 150, volts = 250 },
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
