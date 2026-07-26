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

local AbilityShopConfig = {}

AbilityShopConfig.DefaultPrice = 500

AbilityShopConfig.Prices = {
	-- Starters (owned from the first join).
	Jump = 0,
	BalloonBoost = 0,
	GiantMode = 0,

	-- Roster.
	NitroBoost = 400,
	MiniMode = 400,
	DiveStomp = 450,
	Magnetizer = 500,
	Shield = 500,
	TNTDrop = 500,
	CloneCar = 550,
	Invisibility = 600,
	BEWARE = 700,
	Rocket = 800,
	BlackHole = 900,
} :: { [string]: number }

-- Inclusive upper bounds, ascending. Tier names must exist in RarityConfig.Tiers.
AbilityShopConfig.RarityBands = {
	{ maxPrice = 0, rarity = "Common" }, -- starters: everyone owns them, so they read as the base tier
	{ maxPrice = 450, rarity = "Rare" },
	{ maxPrice = 600, rarity = "Epic" },
	{ maxPrice = 800, rarity = "Legendary" },
	{ maxPrice = math.huge, rarity = "Mythic" },
}

-- id -> tier, for an ability whose tier shouldn't follow its price. Empty by default: every entry here
-- is a place the card colour and the price tag deliberately disagree, so add them consciously.
-- NOTE: an ability with no Prices entry falls to DefaultPrice and therefore lands in that band -- if a
-- lot of the roster is unpriced they will all share one colour. Price them, or override them here.
AbilityShopConfig.RarityOverrides = {} :: { [string]: string }

-- The lobby AbilityShop stands (Workspace.Lobby.AbilityShop): what the panels cycle through and how
-- often. The server owns the rotation and writes the choice onto each panel as an attribute, so every
-- client shows the same ability at the same time and a purchase can be checked against it.
AbilityShopConfig.Display = table.freeze({
	RotateSeconds = 20,
	-- Robux is what the panels advertise, but no dev products exist for abilities yet, so a price is
	-- either authored here or converted from the Volts price. Replace with real product prices before
	-- these can actually be sold.
	RobuxPrices = table.freeze({
		TNTDrop = 99,
		Magnetizer = 149,
		BlackHole = 299,
	}) :: { [string]: number },
	VoltsPerRobux = 5,
})

function AbilityShopConfig.priceOf(id: string): number
	return AbilityShopConfig.Prices[id] or AbilityShopConfig.DefaultPrice
end

-- Advertised Robux price: the authored figure, else the Volts price converted and rounded to a
-- price-tag-looking number.
function AbilityShopConfig.robuxOf(id: string): number
	local authored = AbilityShopConfig.Display.RobuxPrices[id]
	if authored then
		return authored
	end
	local converted = AbilityShopConfig.priceOf(id) / AbilityShopConfig.Display.VoltsPerRobux
	return math.max(5, math.floor(converted / 5 + 0.5) * 5 - 1)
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
