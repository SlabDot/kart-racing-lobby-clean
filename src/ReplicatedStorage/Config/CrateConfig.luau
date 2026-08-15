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
local ItemShopConfig = require(script.Parent.ItemShopConfig)
local PriceConfig = require(script.Parent.PriceConfig)

export type Drop = ShopConfig.Grant & { weight: number }

local CrateConfig = {}

-- Half the WHEEL, paid back when a roll can't be granted -- a spray already owned, an item at its
-- stack cap. Without it the roll is simply lost: the crate is consumed, the grant no-ops, and the
-- reveal still plays.
--
-- The wheel, never the DROP. What was spent is the only honest measure of what a lost roll cost you:
-- the drop's own price says a duplicate Legendary spray is worth more than the 49-Volt wheel that
-- rolled it, and both skin economies are Robux-or-crate (PriceConfig.Volts.AbilitySkins is
-- deliberately empty) so half their price is half of nothing. Under 1 so a wheel full of things you
-- already own can never pay for the next wheel.
CrateConfig.DuplicateRefund = 0.5

-- One wheel's worth in Volts. A wheel with a shelf price is worth it directly; a Robux-only one is
-- converted at the same rate the rest of the economy uses (PriceConfig.Conversion).
function CrateConfig.wheelWorth(crateId: string): number
	local volts = ItemShopConfig.costOf(crateId)
	if volts then
		return volts
	end
	local robux = ItemShopConfig.robuxCostOf(crateId)
	return if robux then robux * PriceConfig.Conversion.VoltsPerRobux else 0
end

-- What one ungrantable drop pays back: half the wheel, whatever the drop was. Every pull costs the
-- same, so every wasted pull is worth the same -- and a rarer duplicate paying more would make owning
-- the good half of the pool the profitable state.
function CrateConfig.refundFor(crateId: string): number
	return math.floor(CrateConfig.wheelWorth(crateId) * CrateConfig.DuplicateRefund)
end

-- The two crates hold the SAME ability skins, and are not in competition for it. What separates them
-- is ODDS, by two orders of magnitude: the Exclusive Wheel rolls a Rare skin 17 pulls in 20 and a
-- Mythic one in 100, where the Basic Wheel's whole skin tail is under half a percent. Paying Robux
-- buys the rate, not the catalogue -- which is a cleaner line than a split pool, because it can't be
-- undone by adding a skin to the wrong table.
--
-- Kart model skins are the Basic Wheel's alone, and it is the ONLY door onto most of them: a
-- Source == "Crate" skin in KartSkinConfig has no price and no shelf, so one that no crate rolls is
-- unobtainable rather than rare. Two stay out and always will -- a "Gamepass" skin would undercut a
-- pass, and an `Owners` skin is personal, won off its owner in a 1v1 and never dropped.
--
-- HoverKart is in the table but pays nothing back: it is a leaderboard reward with no price at all,
-- so a duplicate refunds the wheel-share floor like any unpriced drop.
--
-- NOTHING A BUNDLE SELLS. The Slime and VIP bundles are priced on the exact cosmetics they hand over,
-- so a crate that can roll one of them is a cheaper door onto a Robux purchase -- and the player who
-- rolls it after buying the bundle gets a duplicate refund for a thing they paid real money for. The
-- rule is enforced below rather than left to whoever edits these tables next.
--
-- NO VOLTS EITHER. A wheel is bought to get a cosmetic; a currency drop is the pull that reads as
-- nothing happening, and in the paid crate it was 10% of the table doing it.
CrateConfig.Crates = {
	-- SPRAYS (96%), banded by the tiers in KartShopConfig.Rarities, over a thin tail holding EVERY skin
	-- in the game bar the ones that are somebody's property. Weights are out of 968000: Common 13.4% x5,
	-- Rare spray 5.2% x4, Epic spray 2.1% x3, Legendary spray 0.6% x3 and Rainbow at 0.2% (Legendary is
	-- the paint ceiling, so Rainbow is simply the rarest of them); then the 13 ability skins from 0.41%
	-- (Rare) to 0.021% (Mythic) and the 8 kart skins from 0.29% to 0.041%.
	--
	-- THE SKIN TAIL SITS DELIBERATELY ABOVE ITS EXPECTED VALUE. A Rare ability skin is 299 R$ -- 1495
	-- Volts against a 49-Volt wheel -- so at these weights the table averages ~147 Volts a pull, three
	-- times what the wheel charges, and about 1 pull in 25 is a skin. Chosen, not drifted: divide every
	-- skin row by 10 and the average lands back on 49, the wheel's own price. Whichever way it moves,
	-- the Chances panel follows (CrateConfig.oddsFor reads this table), so what the player is shown is
	-- always what the server rolls.
	crate_basic = {
		{ weight = 130000, paints = { "Crimson" } },
		{ weight = 130000, paints = { "Citrus" } },
		{ weight = 130000, paints = { "Emerald" } },
		{ weight = 130000, paints = { "Cobalt" } },
		{ weight = 130000, paints = { "Amethyst" } },

		{ weight = 50000, paints = { "Studs" } },
		{ weight = 50000, paints = { "Fabricator" } },
		{ weight = 50000, paints = { "Timber" } },
		{ weight = 50000, paints = { "Hazard" } },

		{ weight = 20000, paints = { "Error404" } },
		{ weight = 20000, paints = { "Malachite" } },
		{ weight = 20000, paints = { "Glacier" } },

		{ weight = 6000, paints = { "SugarRush" } },
		{ weight = 6000, paints = { "Nether" } },
		{ weight = 6000, paints = { "Diamond" } },

		{ weight = 2000, paints = { "Rainbow" } },

		{ weight = 4000, abilitySkins = { "NitroBoost_Blue" } },
		{ weight = 4000, abilitySkins = { "Magnetizer_Voidpull" } },
		{ weight = 4000, abilitySkins = { "TNTDrop_TimeBomb" } },
		{ weight = 4000, abilitySkins = { "BEWARE_Industrial" } },

		{ weight = 1900, abilitySkins = { "SlimeThrow_Tomato" } },
		{ weight = 1900, abilitySkins = { "Jump_Chopper" } },
		{ weight = 1900, abilitySkins = { "Shield_Aegis" } },
		{ weight = 1900, abilitySkins = { "BalloonBoost_Paraglider" } },

		{ weight = 600, abilitySkins = { "Rocket_Wingman" } },
		{ weight = 600, abilitySkins = { "DiscoFever_Sun" } },
		{ weight = 600, abilitySkins = { "BlackHole_Tornado" } },

		{ weight = 200, abilitySkins = { "UFO_Mothership" } },
		{ weight = 200, abilitySkins = { "BlackHole_Singularity" } },

		{ weight = 2800, modelSkins = { "Kart7_RoadHog" } },

		{ weight = 2000, modelSkins = { "Kart2_Voltquad" } },
		{ weight = 2000, modelSkins = { "Kart3_Ambulance" } },
		{ weight = 2000, modelSkins = { "Kart4_ApexGT" } },

		{ weight = 1000, modelSkins = { "Kart5_HotShot" } },
		{ weight = 1000, modelSkins = { "Kart6_Hypercar" } },
		{ weight = 1000, modelSkins = { "Kart4_BananaDenis" } },

		{ weight = 400, modelSkins = { "Kart1_HoverKart" } },
	},
	-- ABILITY SKINS, and nothing else -- every pull is a skin. Weights are out of 10000, so each row IS
	-- its percentage over 100: Rare 17% x4, Epic 6% x4, Legendary 2% x3, Mythic 1% x2. Shield_Crimson is
	-- deliberately absent: it is AdminOnly.
	crate_gold = {
		{ weight = 1700, abilitySkins = { "Magnetizer_Voidpull" } },
		{ weight = 1700, abilitySkins = { "NitroBoost_Blue" } },
		{ weight = 1700, abilitySkins = { "TNTDrop_TimeBomb" } },
		{ weight = 1700, abilitySkins = { "BEWARE_Industrial" } },

		{ weight = 600, abilitySkins = { "SlimeThrow_Tomato" } },
		{ weight = 600, abilitySkins = { "Jump_Chopper" } },
		{ weight = 600, abilitySkins = { "Shield_Aegis" } },
		{ weight = 600, abilitySkins = { "BalloonBoost_Paraglider" } },

		{ weight = 200, abilitySkins = { "Rocket_Wingman" } },
		{ weight = 200, abilitySkins = { "DiscoFever_Sun" } },
		{ weight = 200, abilitySkins = { "BlackHole_Tornado" } },

		{ weight = 100, abilitySkins = { "UFO_Mothership" } },
		{ weight = 100, abilitySkins = { "BlackHole_Singularity" } },
	},
} :: { [string]: { Drop } }

local COSMETIC_FIELDS = { "karts", "abilities", "paints", "modelSkins", "abilitySkins" }

-- The two rules above, enforced at load rather than left to review. Both are quiet failures otherwise:
-- a bundle cosmetic that slips into a crate looks like a generous drop table until someone notices the
-- Robux bundle has a 250-Volt back door, and a Volts row looks like a drop until you pull it.
do
	local sold: { [string]: string } = {}
	for _, pass in ShopConfig.Gamepasses do
		for _, field in COSMETIC_FIELDS do
			for _, id in ((pass.grant :: any) or {})[field] or {} do
				sold[`{field}:{id}`] = pass.name
			end
		end
	end
	for crateId, drops in CrateConfig.Crates do
		for i = #drops, 1, -1 do
			local drop = drops[i] :: any
			local cosmetics = 0
			for _, field in COSMETIC_FIELDS do
				local list = drop[field]
				if list then
					local keep = {}
					for _, id in list do
						local bundle = sold[`{field}:{id}`]
						if bundle then
							warn(`[CrateConfig] {crateId} rolls {id}, which the {bundle} bundle sells; dropped`)
						else
							table.insert(keep, id)
						end
					end
					drop[field] = if #keep > 0 then keep else nil
					cosmetics += #keep
				end
			end
			if drop.volts then
				warn(`[CrateConfig] {crateId} has a Volts drop; wheels roll cosmetics only`)
				drop.volts = nil
			end
			if cosmetics == 0 and not (drop.items or drop.fn) then
				table.remove(drops, i)
			end
		end
	end
end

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

-- Roll among the drops `keep` accepts, nil if it accepts none. Used to redirect a pull onto something the
-- player can wear (a kart skin onto a kart they own), never to decide whether the pull happens.
function CrateConfig.rollWhere(drops: { Drop }, keep: (Drop) -> boolean, rng: Random?): Drop?
	local subset = {}
	for _, drop in drops do
		if drop.weight > 0 and keep(drop) then
			table.insert(subset, drop)
		end
	end
	return CrateConfig.roll(subset, rng)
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
