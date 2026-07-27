--!strict
--@title: PriceConfig
--[[@description:
	Every purchasable's price in one place -- Volts and Robux -- across karts, paints, kart model
	skins, abilities and ability skins. The per-domain configs (KartShopConfig, AbilityShopConfig,
	KartSkinConfig, AbilitySkinConfig, AbilityStandConfig) take their numbers from here rather than
	carrying their own, so a price is edited once and the garage, the shelf and the server's buy
	validator cannot end up disagreeing about what something costs.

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
	Karts = {
		Kart1 = 250,
		Kart2 = 400,
		Kart3 = 900,
		Kart4 = 1600,
		Kart6 = 4000,
		Kart7 = 6500,
	} :: { [string]: number },

	-- CAREFUL: an ability's price also decides its RARITY. AbilityShopConfig.RarityBands maps price
	-- ranges onto tiers, so repricing one re-colours its card, moves it in the roster order and
	-- changes its stock band on the shelf. Use RarityOverrides there if a price and a tier must
	-- deliberately disagree.
	Abilities = {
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
	} :: { [string]: number },

	-- Chassis colour skins, offered on every kart.
	Paints = {
		Crimson = 300,
		Ocean = 300,
		Slime = 500,
		Bubblegum = 800,
		Midnight = 1200,
		Gold = 2500,
	} :: { [string]: number },

	-- Whole-model kart swaps. 0 (or absent) = not sold for Volts; these come out of crates.
	ModelSkins = {
		Kart1_HoverKart = 0,
		Kart2_Voltquad = 0,
		Kart3_Ambulance = 0,
		Kart4_ApexGT = 0,
		Kart5_HotShot = 0,
		Kart6_Hypercar = 0,
		Kart7_RoadHog = 0,
	} :: { [string]: number },

	-- Alternate ability VFX. 0 = not sold (Shield_Crimson is admin-only and granted, never bought).
	AbilitySkins = {
		NitroBoost_Blue = 1000,
		Magnetizer_Voidpull = 1000,
		TNTDrop_TimeBomb = 1000,
		BEWARE_Industrial = 1000,
		BalloonBoost_Paraglider = 1500,
		SlimeThrow_Tomato = 1500,
		Shield_Aegis = 1500,
		BlackHole_Tornado = 1500,
		Jump_Chopper = 1800,
		Rocket_Wingman = 2500,
		DiscoFever_Sun = 3000,
		BlackHole_Singularity = 3000,
		UFO_Mothership = 5000,
		Shield_Crimson = 0,
	} :: { [string]: number },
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
	Karts = {} :: { [string]: number },
	Abilities = {
		TNTDrop = 99,
		Magnetizer = 149,
		BlackHole = 299,
	} :: { [string]: number },
	Paints = {} :: { [string]: number },
	ModelSkins = {} :: { [string]: number },
	AbilitySkins = {} :: { [string]: number },
}

-- Volts -> Robux for anything unauthored. The result is rounded to a "…9" so a converted price reads
-- like a priced one (99, 149) instead of a suspiciously round 100 / 150.
PriceConfig.Conversion = {
	VoltsPerRobux = 5,
	Minimum = 5,
}

-- Developer-product NAME per purchasable, for the Robux buy path. MonetizationService maps products
-- by name at startup (Products.Init) and ProcessReceipt routes on that name, so these must match the
-- dashboard EXACTLY. nil = no product exists yet, and a Robux price with no product here is display
-- only -- there is nothing to prompt.
PriceConfig.Products = {
	Karts = {} :: { [string]: string },
	Abilities = {} :: { [string]: string },
	Paints = {} :: { [string]: string },
	ModelSkins = {} :: { [string]: string },
	AbilitySkins = {} :: { [string]: string },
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

function PriceConfig.productName(kind: Kind, id: string): string?
	local table_ = (PriceConfig.Products :: any)[kind]
	return if table_ then table_[id] else nil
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
