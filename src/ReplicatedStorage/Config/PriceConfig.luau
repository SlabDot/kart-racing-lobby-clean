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
		Kart7 = 450, -- Truck
		Kart3 = 900, -- Golf Kart
		Kart2 = 1400, -- ATV
		Kart4 = 2400, -- Formula Car
		Kart6 = 2999, -- Super Car
	} :: { [string]: number },

	-- CAREFUL: an ability's price also decides its RARITY. AbilityShopConfig.RarityBands maps price
	-- ranges onto tiers, so repricing one re-colours its card, moves it in the roster order and
	-- changes its stock band on the shelf. Use RarityOverrides there if a price and a tier must
	-- deliberately disagree.
	Abilities = {
		-- Starters (owned from the first join). Keep in step with AbilityService's
		-- STARTER_ABILITIES: 0 is also what puts them in the Common band, i.e. the grey card.
		TNTDrop = 0, -- "Bomb Throw": took Jump's starter slot, so a first-timer has something to AIM
		NitroBoost = 0,
		Shield = 0,

		-- Roster. AbilityShopConfig.RarityBands were rescaled with this ladder -- change one and check
		-- the other, or the card colours stop matching the progression.
		MiniMode = 50,
		Magnetizer = 75,
		SlimeThrow = 125,
		-- The cheapest Epic, and deliberately: Jump is a dodge with no offence in it, so it sits at the
		-- bottom of the tier it was promoted into rather than beside BEWARE.
		Jump = 175,
		BEWARE = 200,
		DiscoFever = 275, -- "Dance Party"
		GiantMode = 350,
		BalloonBoost = 500,
		Invisibility = 700,
		-- Three seconds of road the whole field has to pick its way through, and the caster
		-- never has to aim it.
		OilSpill = 849,
		Rocket = 1100, -- "Rocket Launcher"
		UFO = 1600,
		BlackHole = 2500,

		-- Not in the priced roster: kept at their old numbers so they stay buyable and tiered, but they
		-- sit off the ladder above. Price them properly or retire them.
		DiveStomp = 600,
		CloneCar = 800,
	} :: { [string]: number },

	-- Chassis colour skins (the garage's "sprays"). Filled by RARITY, not by hand -- see
	-- VoltsByRarity.Paints and stampByRarity. A row written here is an OVERRIDE for one spray and wins
	-- over its tier.
	Paints = {} :: { [string]: number },

	-- SKINS ARE NOT SOLD FOR VOLTS. Both skin economies are Robux-or-crate: you either pay real money
	-- (see PriceConfig.Robux) or you pull one out of a crate. An empty table means every skin id falls
	-- to DefaultVolts.ModelSkins / .AbilitySkins = 0, and both buy handlers (KartShopService.buySkin /
	-- buyModelSkin, AbilitySkinService) reject `price <= 0` with "not-for-sale" -- so a 0 here really is
	-- unsellable rather than free, which is NOT true of every kind in this file (see DefaultVolts).
	-- Re-adding a row here is all it takes to put one back on the Volts shelf.
	ModelSkins = {} :: { [string]: number },
	AbilitySkins = {} :: { [string]: number },
}

-- Kinds priced by TIER rather than per id: every spray of a tier costs the same, so a new one is
-- priced by giving it a rarity and nothing else. The ladder is deliberately cheap next to the karts
-- above -- a spray is the small, repeatable buy a player makes between them.
PriceConfig.VoltsByRarity = {
	Paints = {
		Common = 25,
		Rare = 50,
		Epic = 100,
		Legendary = 250,
		Mythic = 500,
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
		Jump = 199,
		BEWARE = 229,
		DiscoFever = 279, -- "Dance Party"
		GiantMode = 349,
		BalloonBoost = 499,
		Invisibility = 649,
		OilSpill = 849,
		Rocket = 999, -- "Rocket Launcher"
		UFO = 1499,
		BlackHole = 2499,
	} :: { [string]: number },
	Paints = {} :: { [string]: number },

	-- The ONLY way to buy a skin. Priced by rarity: Rare 399 / Epic 799 / Legendary 1399. Mythic is
	-- normally not sold -- the Hover Kart is a leaderboard reward, so it has no row and converts from a
	-- 0 Volts price to nothing sellable. The Limited Truck is the exception and sits above the ladder
	-- rather than on it: 250 copies exist and the price is the whole scarcity story
	-- (KartSkinConfig.Limited). Admin skins are display-only rows elsewhere and stay unpriced.
	ModelSkins = {
		Kart7_RoadHog = 399, -- Rare
		Kart2_Voltquad = 799, -- Epic
		Kart3_Ambulance = 799, -- Epic
		Kart4_ApexGT = 799, -- Epic
		Kart5_HotShot = 1399, -- Legendary
		Kart6_Hypercar = 1399, -- Legendary
		Kart4_BananaDenis = 1399, -- Legendary
		Kart7_AmethystTruck = 1999, -- Mythic, 250 copies
	} :: { [string]: number },

	-- Same ladder one tier down, because these drop far more often: Rare 299 / Epic 499 / Legendary 999
	-- / Mythic 1199. Legendary sits at double Epic rather than 1.6x it -- the Exclusive Wheel rolls one
	-- at 2%, so the buy has to be the expensive way to skip a crate, not the sensible way.
	-- Shield_Crimson is admin-granted and deliberately has no row.
	AbilitySkins = {
		Magnetizer_Voidpull = 299, -- Rare
		NitroBoost_Blue = 299, -- Rare (Blue Flame)
		TNTDrop_TimeBomb = 299, -- Rare
		BEWARE_Industrial = 299, -- Rare
		SlimeThrow_Tomato = 499, -- Epic (Tomato Throw)
		Jump_Chopper = 499, -- Epic
		Shield_Aegis = 499, -- Epic (Guardian)
		BalloonBoost_Paraglider = 499, -- Epic
		Rocket_Wingman = 999, -- Legendary
		DiscoFever_Sun = 999, -- Legendary (The Sun)
		BlackHole_Tornado = 999, -- Legendary
		UFO_Mothership = 1199, -- Mythic
		BlackHole_Singularity = 1199, -- Mythic
	} :: { [string]: number },
}

-- Recovering a lost win streak (StreakRecoverService), in Volts. Rung = every buy-back this account
-- has ever paid for (`StreakRecoverRung`), less one per run of `StreakRecoverRefundEvery` wins earned
-- back since, so a 50 streak can never be rentable for 25 Volts for ever. Past the end the last rung
-- repeats.
PriceConfig.StreakRecover = { 25, 50, 75, 125, 200, 300, 450, 700, 1000 }
PriceConfig.StreakRecoverRefundEvery = 10

function PriceConfig.streakRecoverCost(done: number): number
	local ladder = PriceConfig.StreakRecover
	return ladder[math.clamp(done + 1, 1, #ladder)]
end

-- The Robux half of the same offer: one dashboard product per rung, climbing with it. Shorter than
-- the Volts ladder, so the top product repeats the way the top Volts rung does.
PriceConfig.StreakRecoverProducts = { 3712095009, 3712095037, 3712095050, 3712095282, 3712095301 }

function PriceConfig.streakRecoverProduct(done: number): number
	local ids = PriceConfig.StreakRecoverProducts
	return ids[math.clamp(done + 1, 1, #ids)]
end

-- True on the win that completes a run (Match.payout walks the rung back down by one).
function PriceConfig.streakRefundsRung(streak: number): boolean
	local every = PriceConfig.StreakRecoverRefundEvery
	return every > 0 and streak > 0 and streak % every == 0
end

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

-- Same stamp for a kind priced by tier. `rarityOf` comes from the caller because rarity is the domain
-- config's to decide, not this file's -- KartShopConfig lists a spray's tier by hand rather than
-- banding it off price, so it is the only module that can answer.
--
-- The resolved prices are written back into Volts[kind] so `volts`/`voltsOr`/`robux` agree with the
-- stamped `entry.Price` -- otherwise the Robux conversion would work off DefaultVolts and quote a
-- different number than the Volts shelf charges. That does mean Volts[kind] is empty until the domain
-- config has been required; every reader of a tier-priced kind goes through that config anyway.
function PriceConfig.stampByRarity(kind: Kind, entries: { any }, rarityOf: (string) -> string)
	local ladder = (PriceConfig.VoltsByRarity :: any)[kind]
	local prices = (PriceConfig.Volts :: any)[kind]
	for _, entry in entries do
		if type(entry) == "table" and type(entry.Id) == "string" then
			local override = prices[entry.Id]
			entry.Price = override or ladder[rarityOf(entry.Id)] or (PriceConfig.DefaultVolts :: any)[kind] or 0
			prices[entry.Id] = entry.Price
		end
	end
end

return PriceConfig
