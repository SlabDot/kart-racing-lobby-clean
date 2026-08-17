--!strict
--@title: CrateConfig
--[[@description:
	What each loot box can roll, keyed by the crate's itemId in ItemConfig. Opening one
	(InventoryService:OpenCrate) consumes it and rolls ONE drop by `weight` -- relative, need not sum
	to anything. The roll itself is LootPlan (Scripts/LootPlan, vendored): a weighted single plan built
	per open, which is also what prints the odds, so the panel and the payout can never disagree.

	A drop is a GRANT: the same table a shop product or gamepass hands over, so a crate can roll
	Volts, items, karts, abilities, paints, kart skins and ability skins with no new plumbing. Add a
	drop by adding a row.

		{ weight = 12, paints = { "Amethyst" } }
		{ weight = 30, volts = 500 }
		{ weight = 8,  items = { volt_cache = 2 } }
		{ weight = 1,  abilitySkins = { "Rocket_Wingman" }, volts = 250 }   -- stacks fine

	Shared, so the crate UI can preview the odds without asking the server.
]]

local LootPlan = require(script.Parent.Parent.Scripts.LootPlan)
local ShopConfig = require(script.Parent.ShopConfig)
local ItemShopConfig = require(script.Parent.ItemShopConfig)
local PriceConfig = require(script.Parent.PriceConfig)

export type Drop = ShopConfig.Grant & { weight: number }

local CrateConfig = {}

-- A tenth of the WHEEL, paid back when a roll can't be granted -- a spray already owned, an item at
-- its stack cap. Without it the roll is simply lost: the crate is consumed, the grant no-ops, and the
-- reveal still plays.
--
-- The wheel, never the DROP. What was spent is the only honest measure of what a lost roll cost you:
-- the drop's own price says a duplicate Legendary spray is worth more than the 49-Volt wheel that
-- rolled it, and both skin economies are Robux-or-crate (PriceConfig.Volts.AbilitySkins is
-- deliberately empty) so half their price is half of nothing. Small on purpose: a duplicate is a
-- consolation, and paying most of the wheel back turns a spin you lost into a spin you nearly won.
CrateConfig.DuplicateRefund = 0.1

-- What a drop is worth on the spin once the player already owns it. Weighted DOWN, never out: a wheel
-- you cannot lose is not a wheel, and the duplicate still pays `DuplicateRefund` when it lands. The
-- odds BETWEEN everything else are untouched, so owning three skins makes the other ten likelier
-- without making any one of them likelier than another.
--
-- THE knob for how much owning things helps. It cannot fix the late game -- own 11 of the 13 ability
-- skins and the two left are the rarest rows in the table, so most pulls are duplicates however this is
-- tuned, which is what the refund is for. What it does fix is the middle: the four Rares are 68% of the
-- gold wheel on their own, and owning them takes that to 17.5% here (34.7% at 0.25, 68% at 1).
CrateConfig.OwnedWeight = 0.1

export type Owned = (Drop) -> boolean

local function weightOf(drop: Drop, owns: Owned?): number
	local weight = math.max(0, drop.weight)
	return if owns and owns(drop) then weight * CrateConfig.OwnedWeight else weight
end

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
	-- SPRAYS (90%), banded by the tiers in KartShopConfig.Rarities, over a tail holding EVERY skin in
	-- the game bar the ones that are somebody's property. Weights are out of 1031200: Common 12.6% x5,
	-- Rare spray 4.8% x4, Epic spray 1.9% x3, Legendary spray 0.58% x3 and Rainbow at 0.19% (Legendary
	-- is the paint ceiling, so Rainbow is simply the rarest of them); then the 13 ability skins from
	-- 1.16% (Rare) to 0.029% (Mythic) and the 8 kart skins from 0.81% to 0.058%.
	--
	-- THE TAIL IS 1 PULL IN 10, raised from 1 in 25 because 96% sprays read as a spray dispenser rather
	-- than a skin wheel. Raised BY TIER, not flat -- Rare x3 down to Mythic x1.5 -- so the wheel hands
	-- out its cheap skins three times as often while a Mythic stays a Mythic. The ladder inside the tail
	-- is what makes the good pull worth waiting for, and a flat multiplier inflates the top of it too.
	--
	-- IT SITS DELIBERATELY ABOVE ITS EXPECTED VALUE. A Rare ability skin is 299 R$ against a 49-Volt
	-- wheel, so the table is worth several times what it charges; that is the draw, and the ceiling on
	-- it is the tier ladder above rather than the tail being thin. Whichever way it moves, the Chances
	-- panel follows (CrateConfig.oddsFor reads this table), so what the player is shown is always what
	-- the server rolls.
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

		{ weight = 12000, abilitySkins = { "NitroBoost_Blue" } },
		{ weight = 12000, abilitySkins = { "Magnetizer_Voidpull" } },
		{ weight = 12000, abilitySkins = { "TNTDrop_TimeBomb" } },
		{ weight = 12000, abilitySkins = { "BEWARE_Industrial" } },

		{ weight = 4750, abilitySkins = { "SlimeThrow_Tomato" } },
		{ weight = 4750, abilitySkins = { "Jump_Chopper" } },
		{ weight = 4750, abilitySkins = { "Shield_Aegis" } },
		{ weight = 4750, abilitySkins = { "BalloonBoost_Paraglider" } },

		{ weight = 1200, abilitySkins = { "Rocket_Wingman" } },
		{ weight = 1200, abilitySkins = { "DiscoFever_Sun" } },
		{ weight = 1200, abilitySkins = { "BlackHole_Tornado" } },

		{ weight = 300, abilitySkins = { "UFO_Mothership" } },
		{ weight = 300, abilitySkins = { "BlackHole_Singularity" } },

		{ weight = 8400, modelSkins = { "Kart7_RoadHog" } },

		{ weight = 5000, modelSkins = { "Kart2_Voltquad" } },
		{ weight = 5000, modelSkins = { "Kart3_Ambulance" } },
		{ weight = 5000, modelSkins = { "Kart4_ApexGT" } },

		{ weight = 2000, modelSkins = { "Kart5_HotShot" } },
		{ weight = 2000, modelSkins = { "Kart6_Hypercar" } },
		{ weight = 2000, modelSkins = { "Kart4_BananaDenis" } },

		{ weight = 600, modelSkins = { "Kart1_HoverKart" } },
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

-- One LootPlan over `drops`, keyed by INDEX rather than by what the row hands over: two rows can drop
-- the same thing (the wheels share their ability skins) and a plan keys by name, so nothing else in a
-- row is unique enough. A zero-weight row is left out rather than added at 0 -- it can never be rolled
-- either way, and out of the plan it cannot be handed back by a rounding edge.
--
-- Built per call because the weights are per PLAYER: `owns` costs a drop you already have most of its
-- pull, so there is no plan that survives to the next opener. ~40 rows and one sort per open.
local function planFor(drops: { Drop }, owns: Owned?, seed: number?)
	local plan = LootPlan.newSingle(seed)
	local rows = 0
	for index, drop in drops do
		local weight = weightOf(drop, owns)
		if weight > 0 then
			plan:AddLoot(tostring(index), weight)
			rows += 1
		end
	end
	return plan, rows
end

-- Roll one drop. `rng` is passed in so the server can use its own source and a preview can replay a
-- seed; nil takes the global one. `owns` answers "does this player already have this drop", which
-- costs it `OwnedWeight` of its pull -- omit it for the table's own printed odds.
-- `luck` is LootPlan's best-of-N: a roll at N is distributed as the rarest of N rolls at 1. Nothing
-- passes it yet, and nothing should until there is a thing in the game that GRANTS luck.
function CrateConfig.roll(drops: { Drop }, rng: Random?, owns: Owned?, luck: number?): Drop?
	-- A plan owns its own Random, so an injected source is spent on the SEED rather than the roll.
	-- Same guarantee either way: the caller's stream decides the outcome, and a replayed seed replays
	-- the pull.
	local plan, rows = planFor(drops, owns, if rng then rng:NextInteger(1, 2 ^ 31 - 1) else nil)
	if rows == 0 then
		return nil
	end
	return drops[tonumber(plan:GetRandomLoot(luck)) :: number]
end

-- Roll among the drops `keep` accepts, nil if it accepts none. Used to redirect a pull onto something the
-- player can wear (a kart skin onto a kart they own), never to decide whether the pull happens.
function CrateConfig.rollWhere(drops: { Drop }, keep: (Drop) -> boolean, rng: Random?, owns: Owned?): Drop?
	local subset = {}
	for _, drop in drops do
		if drop.weight > 0 and keep(drop) then
			table.insert(subset, drop)
		end
	end
	return CrateConfig.roll(subset, rng, owns)
end

-- Odds as percentages, for the "what's inside" preview. Same order as the drop list. With no `owns` these
-- are the table's own odds, which is what a preview shows: what the wheel holds, before anything the
-- player happens to have already.
-- Off the SAME plan the pull is rolled from, so what the panel prints cannot drift from what the
-- server hands out: at luck 1 a row's chance is its share of the weight, and under luck it is the
-- best-of-N figure rather than a percentage the preview worked out on its own.
function CrateConfig.oddsFor(crateId: string, owns: Owned?, luck: number?): { number }
	local drops = CrateConfig.Crates[crateId]
	if not drops then
		return {}
	end
	local plan, rows = planFor(drops, owns)
	local out = {}
	for index, drop in drops do
		out[index] = if rows > 0 and weightOf(drop, owns) > 0 then plan:GetLootChance(tostring(index), luck) else 0
	end
	return out
end

return CrateConfig
