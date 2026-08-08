--!strict
--@title: PriceConfig
--[[@description:
	Every purchasable's price in one place -- Volts and Robux -- across karts, paints, kart model
	skins, abilities and ability skins. The per-domain configs (KartShopConfig, AbilityShopConfig,
	KartSkinConfig, AbilitySkinConfig, AbilityStandConfig) take their numbers from here rather than
	carrying their own, so a price is edited once and the garage, the shelf and the server's buy
	validator cannot end up disagreeing about what something costs.

	Numbers only. What a kind IS -- its product name, its owned-items field, what ids exist -- lives in
	CatalogKinds, which is downstream of this file.

	To change a price, change a number below -- nothing else.
]]

local PriceConfig = {}

export type Kind = "Karts" | "Paints" | "Abilities" | "ModelSkins" | "AbilitySkins"

-- VOLTS ───────────────────────────────────────────────────────────────────────

PriceConfig.Volts = {
	-- A kart NOT listed here is free and owned from the first join: absence is the signal
	-- (KartShopConfig.isFreeKart reads it), so never add a 0 row to make one free.
	-- Kart5 "Octane" is deliberately absent -- it is the starter. There is no Kart8 kart; that model
	-- is Kart5's Legendary "Hypekat" skin.
	-- The ladder is by NAME, not by id -- the ids are not in price order (Kart7 is the Truck, the second
	-- cheapest, and Kart2 is the ATV). Names are the ones in CatalogKinds.
	Karts = {
		Kart1 = 200, -- Toy Car
		Kart7 = 400, -- Truck
		Kart3 = 700, -- Golf Kart
		Kart2 = 1000, -- ATV
		Kart4 = 1500, -- Formula Car
		Kart6 = 2000, -- Super Car
	} :: { [string]: number },

	-- CAREFUL: an ability's price also decides its RARITY. AbilityShopConfig.RarityBands maps price
	-- ranges onto tiers, so repricing one re-colours its card, moves it in the roster order and
	-- changes its stock band on the shelf. Use RarityOverrides there if a price and a tier must
	-- deliberately disagree.
	Abilities = {
		-- Starters (owned from the first join). Keep in step with AbilityService's
		-- STARTER_ABILITIES: 0 is also what puts them in the Common band, i.e. the grey card.
		Jump = 0,
		NitroBoost = 0,
		Shield = 0,

		-- Roster. AbilityShopConfig.RarityBands were rescaled with this ladder -- change one and check
		-- the other, or the card colours stop matching the progression.
		MiniMode = 50,
		Magnetizer = 75,
		SlimeThrow = 125,
		TNTDrop = 150,
		BEWARE = 200,
		DiscoFever = 250, -- "Dance Party"
		GiantMode = 300,
		BalloonBoost = 400,
		Invisibility = 500,
		Rocket = 750, -- "Rocket Launcher"
		UFO = 1000,
		BlackHole = 1500,

		-- Not in the priced roster: kept at their old numbers so they stay buyable and tiered, but they
		-- sit off the ladder above. Price them properly or retire them.
		DiveStomp = 450,
		CloneCar = 550,
	} :: { [string]: number },

	-- Chassis colour skins, offered on every kart.
	-- Two tiers. The plain colours are cheap everyday paint; the textured ones cost more because a
	-- finish reads as rarer than a hue -- and the gem/metal ones sit at the top of that.
	Paints = {
		Crimson = 300,
		Citrus = 400,
		Emerald = 500,
		Cobalt = 600,
		Amethyst = 800,

		Studs = 600,
		Fabricator = 700,
		Timber = 800,
		Hazard = 900,
		Error404 = 1000,
		Slime = 1200,
		Malachite = 1400,
		Glacier = 1500,
		SugarRush = 1600,
		Nether = 2200,
		Diamond = 2600,
		Rainbow = 3000,
		VIP = 4000,
	} :: { [string]: number },

	-- SKINS ARE NOT SOLD FOR VOLTS. Both skin economies are Robux-or-crate: you either pay real money
	-- (see PriceConfig.Robux) or you pull one out of a crate. An empty table means every skin id falls
	-- to DefaultVolts.ModelSkins / .AbilitySkins = 0, and both buy handlers (KartShopService.buySkin /
	-- buyModelSkin, AbilitySkinService) reject `price <= 0` with "not-for-sale" -- so a 0 here really is
	-- unsellable rather than free, which is NOT true of every kind in this file (see DefaultVolts).
	-- Re-adding a row here is all it takes to put one back on the Volts shelf.
	ModelSkins = {} :: { [string]: number },
	AbilitySkins = {} :: { [string]: number },
}

-- What an id with no row above is worth. Abilities are the exception: the roster is priced by band,
-- so an unpriced one is assumed to be mid-tier rather than free.
--
-- WARNING: 0 does NOT mean "not for sale" to the server. KartShopService's buy handlers gate on
-- `coins < price` and nothing else, so a 0 is a free claim for anyone who fires the remote -- which
-- is why the crate-only skins below are worth 0 and still obtainable without a crate. Leaving an id
-- out of a table above gives it the same 0. Until those handlers gate on Source (or on a price > 0),
-- treat every 0 here as "anyone can take this", not as "nobody can buy this".
PriceConfig.DefaultVolts = {
	Karts = 0,
	Abilities = 500,
	Paints = 0,
	ModelSkins = 0,
	AbilitySkins = 0,
} :: { [string]: number }

-- ROBUX ───────────────────────────────────────────────────────────────────────

-- Authored Robux prices. Anything absent is CONVERTED from its Volts price (see below), so every
-- purchasable already has a Robux price -- add a row here only to override one.
PriceConfig.Robux = {
	Karts = {
		Kart1 = 249, -- Toy Car
		Kart7 = 499, -- Truck
		Kart3 = 799, -- Golf Kart
		Kart2 = 1249, -- ATV
		Kart4 = 1999, -- Formula Car
		Kart6 = 2499, -- Super Car
	} :: { [string]: number },
	Abilities = {
		MiniMode = 49,
		Magnetizer = 74,
		SlimeThrow = 124,
		TNTDrop = 169,
		BEWARE = 229,
		DiscoFever = 279, -- "Dance Party"
		GiantMode = 349,
		BalloonBoost = 499,
		Invisibility = 649,
		Rocket = 999, -- "Rocket Launcher"
		UFO = 1499,
		BlackHole = 2499,
	} :: { [string]: number },
	Paints = {} :: { [string]: number },

	-- The ONLY way to buy a skin. Priced by rarity: Rare 399 / Epic 799 / Legendary 1399, and Mythic is
	-- not sold at all -- the Hover Kart is a leaderboard reward, so it has no row and converts from a 0
	-- Volts price to nothing sellable. Admin skins are display-only rows elsewhere and stay unpriced.
	ModelSkins = {
		Kart7_RoadHog = 399, -- Rare
		Kart2_Voltquad = 799, -- Epic
		Kart3_Ambulance = 799, -- Epic
		Kart4_ApexGT = 799, -- Epic
		Kart5_HotShot = 1399, -- Legendary
		Kart6_Hypercar = 1399, -- Legendary
		Kart4_BananaDenis = 1399, -- Legendary
	} :: { [string]: number },

	-- Same ladder one tier down, because these drop far more often: Rare 299 / Epic 499 / Legendary 799
	-- / Mythic 1199. Shield_Crimson is admin-granted and deliberately has no row.
	AbilitySkins = {
		Magnetizer_Voidpull = 299, -- Rare
		NitroBoost_Blue = 299, -- Rare (Blue Flame)
		TNTDrop_TimeBomb = 299, -- Rare
		BEWARE_Industrial = 299, -- Rare
		SlimeThrow_Tomato = 499, -- Epic (Tomato Throw)
		Jump_Chopper = 499, -- Epic
		Shield_Aegis = 499, -- Epic (Guardian)
		BalloonBoost_Paraglider = 499, -- Epic
		BlackHole_Tornado = 499, -- Epic
		Rocket_Wingman = 799, -- Legendary
		DiscoFever_Sun = 799, -- Legendary (The Sun)
		BlackHole_Singularity = 799, -- Legendary
		UFO_Mothership = 1199, -- Mythic
	} :: { [string]: number },
}

-- Volts -> Robux for anything unauthored. The result is rounded to a "…9" so a converted price reads
-- like a priced one (99, 149) instead of a suspiciously round 100 / 150.
PriceConfig.Conversion = {
	VoltsPerRobux = 5,
	Minimum = 5,
}

-- LOOKUPS ─────────────────────────────────────────────────────────────────────

-- nil when the kind has no row for `id`, so a caller that treats "unpriced" as its own case (an
-- unlisted kart is FREE, not worth 0) can still tell the difference. Use voltsOr for the rest.
function PriceConfig.volts(kind: Kind, id: string): number?
	local table_ = (PriceConfig.Volts :: any)[kind]
	return if table_ then table_[id] else nil
end

function PriceConfig.voltsOr(kind: Kind, id: string): number
	local price = PriceConfig.volts(kind, id)
	if price then
		return price
	end
	return (PriceConfig.DefaultVolts :: any)[kind] or 0
end

-- `volts` overrides what the conversion works from, for a kind whose own default differs from the
-- table (abilities charge DefaultVolts for an unpriced id, and the Robux price has to follow that
-- rather than converting from a zero that was never the real price).
function PriceConfig.robux(kind: Kind, id: string, volts: number?): number
	local authored = (PriceConfig.Robux :: any)[kind]
	authored = if authored then authored[id] else nil
	if authored then
		return authored
	end
	local base = volts or PriceConfig.voltsOr(kind, id)
	local converted = base / PriceConfig.Conversion.VoltsPerRobux
	return math.max(PriceConfig.Conversion.Minimum, math.floor(converted / 5 + 0.5) * 5 - 1)
end

-- Stamp `Price` onto authored catalogue entries ({ Id = …, Price = … } rows in the skin configs) so
-- every existing `entry.Price` reader -- the garage tiles, the crate refund, the server's buy
-- validator -- keeps working while the numbers themselves live here.
function PriceConfig.stampPrices(kind: Kind, entries: { any })
	for _, entry in entries do
		if type(entry) == "table" and type(entry.Id) == "string" then
			entry.Price = PriceConfig.voltsOr(kind, entry.Id)
		end
	end
end

return PriceConfig
