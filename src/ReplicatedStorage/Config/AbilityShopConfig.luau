--!strict
--@title: AbilityShopConfig
--[[@description:
	Volts price per ability id, shared by AbilityService (buy validation) and
	AbilityShopController (price tags). Starters are listed at 0; an ability missing from
	this table sells at DefaultPrice. Disabled abilities are unbuyable (server checks the
	catalog flag, not price).

	Also the source of an ability's RARITY tier, which the garage colours its cards by. Admin-only
	abilities short-circuit to the Admin tier — they have no price to derive one from.
	Abilities carry no Rarity field of their own the way karts do, so rather than add a second
	hand-maintained ladder that can drift out of step with the economy, the tier is DERIVED from
	price: an expensive ability reads as a rare one, and pricing a new ability tiers it for free.
	Use RarityOverrides for anything whose tier shouldn't follow its price.
]]

local PriceConfig = require(script.Parent.PriceConfig)

local AbilityShopConfig = {}

-- The numbers live in PriceConfig (one file for every purchasable's price); these are the same
-- tables, not copies, so nothing here can drift from what the server charges.
AbilityShopConfig.DefaultPrice = PriceConfig.DefaultVolts.Abilities
AbilityShopConfig.Prices = PriceConfig.Volts.Abilities

-- Inclusive upper bounds, ascending. Tier names must exist in RarityConfig.Tiers.
-- Rescaled with the 50..2500 Volts ladder in PriceConfig. On the OLD bands (450/600/800) that ladder
-- put nine of the twelve abilities in Rare and read as one grey wall of cards -- these are cut so the
-- roster lands 4 Rare / 3 Epic / 3 Legendary / 2 Mythic. Reprice an ability and check this table.
--
-- The top of the ladder was raised on 2026-08-14 (Rocket 750 -> 1100, UFO 1000 -> 1600, BlackHole
-- 1500 -> 2500) and the Epic/Legendary ceilings moved WITH it, so every ability kept the tier it had.
-- The entry tiers were deliberately not repriced: a band edge only has to move when the prices
-- straddling it do.
AbilityShopConfig.RarityBands = {
	{ maxPrice = 0, rarity = "Common" }, -- starters: everyone owns them, so they read as the base tier
	{ maxPrice = 150, rarity = "Rare" }, -- MiniMode, Magnetizer, SlimeThrow, CloneCar
	{ maxPrice = 350, rarity = "Epic" }, -- Jump, BEWARE, DiscoFever, GiantMode
	{ maxPrice = 1200, rarity = "Legendary" }, -- BalloonBoost, Invisibility, OilSpill, Rocket, DiveStomp
	{ maxPrice = math.huge, rarity = "Mythic" }, -- UFO (pinned Legendary below), BlackHole
}

-- id -> tier, for an ability whose tier shouldn't follow its price. Every entry here is a place the
-- card colour and the price tag deliberately disagree, so add them consciously.
-- NOTE: an ability with no Prices entry falls to DefaultPrice and therefore lands in that band -- if a
-- lot of the roster is unpriced they will all share one colour. Price them, or override them here.
-- These pin the roster to the authored tier ladder; only the three starters read Common (grey).
AbilityShopConfig.RarityOverrides = {
	Magnetizer = "Rare",
	CloneCar = "Rare",
	SlimeThrow = "Rare", -- unpriced, so the band would read Epic
	BEWARE = "Epic",
	UFO = "Legendary", -- unpriced, so the band would read Epic
} :: { [string]: string }

function AbilityShopConfig.priceOf(id: string): number
	return AbilityShopConfig.Prices[id] or AbilityShopConfig.DefaultPrice
end

-- Ability pickers sort by tier and then alphabetically, which is only a tiebreak — it put the three
-- starters, all Common, in the order Nitro / Bomb Throw / Shield. They are taught and read Nitro-first
-- (TutorialConfig teaches that order: go fast, then get over something, then survive something), so
-- pin them. An id listed here sorts ahead of every unlisted one, in this order.
AbilityShopConfig.PinnedOrder = { "NitroBoost", "TNTDrop", "Shield" }

local pinRanks: { [string]: number } = {}
for i, id in AbilityShopConfig.PinnedOrder do
	pinRanks[id] = i
end

function AbilityShopConfig.pinRank(id: string): number?
	return pinRanks[id]
end

-- Lazy, and the only require in this file that isn't a config: the ability CATALOGUE pulls in every
-- ability module, and most callers here only want a price. Load-order matters too — this config is
-- required from Config/, which resolves before Scripts/.
local function isAdminAbility(id: string): boolean
	local ok, AbilityConfigs = pcall(function()
		return require(game:GetService("ReplicatedStorage").Scripts.Abilities)
	end)
	return ok and (AbilityConfigs :: any).isAdminOnly(id)
end

function AbilityShopConfig.rarityOf(id: string): string
	local override = AbilityShopConfig.RarityOverrides[id]
	if override then
		return override
	end
	-- Admin abilities are unpriced, so the band below would tier them off DefaultPrice and paint them
	-- like any bought ability. They aren't bought at all — they arrive by gift — so they wear the tier
	-- that means exactly that. Checked after the overrides so a specific id can still be pinned.
	if isAdminAbility(id) then
		return "Admin"
	end
	local price = AbilityShopConfig.priceOf(id)
	for _, band in AbilityShopConfig.RarityBands do
		if price <= band.maxPrice then
			return band.rarity
		end
	end
	return "Common"
end

return AbilityShopConfig
