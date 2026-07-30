--!strict
--@title: AbilityShopConfig
--[[@description:
	Volts price per ability id, shared by AbilityService (buy validation) and
	AbilityShopController (price tags). Starters are listed at 0; an ability missing from
	this table sells at DefaultPrice. Disabled abilities are unbuyable (server checks the
	catalog flag, not price).

	Also the source of an ability's RARITY tier, which the garage colours its cards by.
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
AbilityShopConfig.RarityBands = {
	{ maxPrice = 0, rarity = "Common" }, -- starters: everyone owns them, so they read as the base tier
	{ maxPrice = 450, rarity = "Rare" },
	{ maxPrice = 600, rarity = "Epic" },
	{ maxPrice = 800, rarity = "Legendary" },
	{ maxPrice = math.huge, rarity = "Mythic" },
}

-- id -> tier, for an ability whose tier shouldn't follow its price. Every entry here is a place the
-- card colour and the price tag deliberately disagree, so add them consciously.
-- NOTE: an ability with no Prices entry falls to DefaultPrice and therefore lands in that band -- if a
-- lot of the roster is unpriced they will all share one colour. Price them, or override them here.
-- These pin the roster to the authored tier ladder; only the three starters read Common (grey).
AbilityShopConfig.RarityOverrides = {
	Magnetizer = "Rare",
	TNTDrop = "Rare",
	CloneCar = "Rare",
	SlimeThrow = "Rare", -- unpriced, so the band would read Epic
	BEWARE = "Epic",
	UFO = "Legendary", -- unpriced, so the band would read Epic
} :: { [string]: string }

function AbilityShopConfig.priceOf(id: string): number
	return AbilityShopConfig.Prices[id] or AbilityShopConfig.DefaultPrice
end

function AbilityShopConfig.rarityOf(id: string): string
	local override = AbilityShopConfig.RarityOverrides[id]
	if override then
		return override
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
