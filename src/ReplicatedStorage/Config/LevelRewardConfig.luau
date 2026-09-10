--!strict
--@title: LevelRewardConfig
--[[@description:
	What reaching an account level hands over. One row per rewarded level; the payout is the shared
	grant vocabulary (ShopConfig.Grant), so the ladder needs no payout code of its own -- and the same
	rows draw the win screen's "Next Reward" slot.

	Levels not listed pay nothing: the ladder is milestones, and `nextReward` is what the UI asks so a
	level with no row still points at the one that has.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local ItemConfig = require(ReplicatedStorage.Config.ItemConfig)
local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)

local LevelRewardConfig = {}

export type Row = {
	grant: ShopConfig.Grant?,
	-- A prize that is a DIFFERENT thing per player: the CatalogKinds kinds it may be drawn from, in
	-- preference order of nothing -- one is picked at random from those with anything left to give. The
	-- draw is the server's (LevelRewardService), because only it can see what this player already owns.
	roll: { string }?,
	-- Only for a row the grant vocabulary can't name on its own (a roll, a rental); everything else
	-- names itself off ItemConfig, so a renamed wheel is renamed here too.
	label: string?,
	image: string?,
}

-- The spray level 4 hands over. A concrete id rather than a roll: this slot is ADVERTISED a level
-- ahead on the win screen, and a promise the player can see has to be the thing they get.
LevelRewardConfig.StarterSpray = "Hazard"

-- What the three permanent-ability rows call themselves a level early on the win screen. Named rather
-- than repeated, because the promise has to read identically at 30, 60 and 90.
local ABILITY_ROLL = "An Ability You're Missing"

-- EVERY LEVEL PAYS. The named ones below are the milestones; every level between them is filled by
-- the band table under it -- an even level hands over a Basic Wheel, an odd one hands over Volts. A
-- gap that pays nothing is a level-up the win screen has to apologise for.
--
-- A LEVEL'S VOLTS SIT NEAR A THIRD OF WHAT THE RACES THAT EARNED IT PAID (Rewards.MaxVoltsPerRace x
-- Progression.xpToNext). Retune against that ratio, never on feel: unanchored it reached 3x, which
-- made the ladder rather than the race the game's Volts faucet. Wheels and rentals mint no currency.
--
-- AND NO SINGLE ROW PAYS OVER 400, level 100 excepted at 500. A ratio alone still allowed 1,000 in one
-- popup -- fifty races' worth, against a 200-Volt cheapest kart -- and the number a player READS is the
-- row, not the ladder. A big milestone is made big by the ITEM on it; the Volts beside it are trim.
LevelRewardConfig.MaxLevel = 100

LevelRewardConfig.Rewards = {
	[2] = { grant = { items = { crate_basic = 1 } } },
	[3] = { grant = { volts = 100 } },
	[4] = { grant = { items = { crate_basic = 1 }, paints = { LevelRewardConfig.StarterSpray } } },
	[5] = { grant = { volts = 150 } },

	-- THE RENTAL LADDER. Twelve rows, and the tier climbs with the level: Rare through the first dozen
	-- levels, Epic through the twenties, Legendary through the middle, Mythic at the top. Inside each
	-- tier the CLOCK climbs too (15 -> 30 -> 60), so a row is always a little more than the last one.
	--
	-- They arrive as TOKENS (docs/trading.md): the clock starts when the player spends one, and until
	-- then it can be traded. Which ability each pays is rolled per player from that tier, preferring
	-- one they do not own -- so the same row means something different to everybody, and never means
	-- nothing.
	--
	-- This is the ladder's cheap generosity, and the reason there can be twelve of them: none of it is
	-- permanent. An ability someone got to DRIVE for an hour is an advert the stock shelf could never
	-- buy, and the three permanent rows below are what it advertises.
	[6] = { grant = { rentals = { { rarity = "Rare", minutes = 15 } } } },
	[8] = { grant = { items = { crate_basic = 2 } } },
	[9] = { grant = { rentals = { { rarity = "Rare", minutes = 30 } } } },
	[10] = { grant = { items = { crate_basic = 5 } } },
	[12] = { grant = { volts = 150 } },
	[13] = { grant = { volts = 100, rentals = { { rarity = "Rare", minutes = 60 } } } },
	[15] = { grant = { rentals = { { rarity = "Epic", minutes = 15 } } } },
	[20] = { grant = { items = { crate_basic = 2 }, rentals = { { rarity = "Epic", minutes = 30 } } } },
	[25] = { grant = { items = { crate_basic = 8 } } },
	[27] = { grant = { volts = 125, rentals = { { rarity = "Epic", minutes = 60 } } } },

	-- THREE PERMANENT ABILITIES: 30, 60 and 90. Every other ability the ladder pays expires, which is
	-- what makes those cheap to give; these are unlocks, drawn at pay time from what the player does
	-- NOT own. They escalate on their own without a rarity filter -- by 90 the cheap ones have been
	-- bought, so what is left to draw from is what is left to want. Each sits beside an ordinary grant
	-- so a player who somehow owns the whole roster is still paid (the roll simply finds nothing).
	--
	-- THE EXCLUSIVE WHEEL IS THE RARE ONE and the ladder is the only place that gives it away, so those
	-- five rows are the whole supply: NINE wheels across 100 levels, none of them before 30. It rolls
	-- ability skins that otherwise cost Robux -- handing out ten in one row makes the shelf worthless.
	[30] = { roll = { "Abilities" }, grant = { items = { crate_gold = 1 }, volts = 200 },
		label = ABILITY_ROLL, image = IconConfig.ABILITY },
	[35] = { grant = { rentals = { { rarity = "Legendary", minutes = 15 } } } },
	[40] = { grant = { items = { crate_gold = 1 }, volts = 250 } },
	[45] = { grant = { items = { crate_basic = 5 }, volts = 200,
		rentals = { { rarity = "Legendary", minutes = 30 } } } },
	[50] = { grant = { items = { crate_gold = 2 }, volts = 300 } },
	[55] = { grant = { volts = 200, rentals = { { rarity = "Legendary", minutes = 60 } } } },
	[60] = { roll = { "Abilities" }, grant = { volts = 300 },
		label = ABILITY_ROLL, image = IconConfig.ABILITY },
	-- MYTHIC IS THE TOP TIER and there are only two of them, so the last three rentals are the only
	-- time most players will drive one at all.
	[65] = { grant = { volts = 250, rentals = { { rarity = "Mythic", minutes = 15 } } } },
	[70] = { grant = { volts = 300 } },
	[75] = { grant = { items = { crate_gold = 3 } } },
	[78] = { grant = { items = { crate_basic = 2 }, rentals = { { rarity = "Mythic", minutes = 30 } } } },
	[80] = { grant = { items = { crate_gold = 2 }, volts = 350 } },
	[90] = { roll = { "Abilities" }, grant = { items = { crate_basic = 10 }, volts = 400 },
		label = ABILITY_ROLL, image = IconConfig.ABILITY },
	[95] = { grant = { volts = 250, rentals = { { rarity = "Mythic", minutes = 60 } } } },
	-- The top of the ladder is a SKIN, not wheels that roll for one. Five Exclusive Wheels could still
	-- hand a player nothing but duplicates; reaching 100 has to be the one prize that cannot miss.
	[100] = { roll = { "ModelSkins", "AbilitySkins" }, grant = { volts = 500 },
		label = "Random Skin", image = IconConfig.KART },
} :: { [number]: Row }

-- What an unnamed level pays, by band, so level 60 is not paid like level 6. First row whose `upTo`
-- the level is at or under wins. These bands are most of the ladder's Volts (11,600 of 25,550 before
-- the anchor above was applied), so they move first when the faucet needs closing.
LevelRewardConfig.Gap = {
	{ upTo = 20, wheels = 1, volts = 50 },
	{ upTo = 50, wheels = 2, volts = 75 },
	{ upTo = 75, wheels = 2, volts = 125 },
	{ upTo = math.huge, wheels = 3, volts = 200 },
}

local function gapRow(level: number): Row?
	for _, band in LevelRewardConfig.Gap do
		if level <= band.upTo then
			return if level % 2 == 0
				then { grant = { items = { crate_basic = band.wheels } } }
				else { grant = { volts = band.volts } }
		end
	end
	return nil
end

-- Level 1 is where everyone starts, so it pays nothing; past MaxLevel the ladder is over.
function LevelRewardConfig.rowFor(level: number): Row?
	level = math.floor(level)
	if level < 2 or level > LevelRewardConfig.MaxLevel then
		return nil
	end
	return LevelRewardConfig.Rewards[level] or gapRow(level)
end

-- The next level at or above `level` that pays, or nil past the top. Every level in range pays now, so
-- this is a bounds check -- it stays a function because the UI asks the ladder, not the arithmetic.
function LevelRewardConfig.nextReward(level: number): number?
	local from = math.max(math.floor(level), 2)
	return if from <= LevelRewardConfig.MaxLevel then from else nil
end

-- Every level up to and including `level` that pays. What the server walks when a race crosses more
-- than one level at once -- and what a profile joining an already-populated ladder is baselined with.
function LevelRewardConfig.paidUpTo(level: number): { number }
	local out: { number } = {}
	for at = 2, math.min(math.floor(level), LevelRewardConfig.MaxLevel) do
		table.insert(out, at)
	end
	return out
end

-- `rarity` is what the prize WEARS; `suspense` is how long the reveal makes you wait for it. Normally
-- the same tier, and they come apart on a prize with no colour of its own: the level-100 roll is a
-- different skin every time, so it keeps a neutral look -- but it is the top of the ladder and must
-- not be revealed faster than the Volts sitting next to it.
export type Tile = { image: string, amount: number, label: string, rarity: string?, suspense: string? }

-- A level's reward as the slots a UI draws: one per thing it hands over. Same shape as the ranked
-- ladder's tiles (RankConfig.rewardTiles) and for the same reason -- the screen draws a reward, not a
-- grant table.
function LevelRewardConfig.tilesFor(level: number): { Tile }
	local row = LevelRewardConfig.rowFor(level)
	local out: { Tile } = {}
	if not row then
		return out
	end
	if row.roll then
		-- No rarity: the prize is a different thing every time, so there is no tier for the slot to wear
		-- and it keeps its authored colour. Same rule the ranked ladder's rolled tiers follow.
		table.insert(out, { image = row.image or "", amount = 1, label = row.label or "Random Skin",
			suspense = "Mythic" })
	end
	local grant = row.grant
	if not grant then
		return out
	end
	-- Named from the ROW, not from the token: which ability a rental turns out to be is rolled per
	-- player when it is paid, and this tile is drawn a level ahead of that on the win screen.
	for _, rental in grant.rentals or {} do
		table.insert(out, {
			image = row.image or IconConfig.ABILITY,
			amount = 1,
			label = row.label or `{rental.rarity or "Random"} Ability ({rental.minutes} min)`,
			rarity = rental.rarity,
		})
	end
	for itemId, qty in grant.items or {} do
		local item = ItemConfig.get(itemId)
		table.insert(out, {
			image = (if item then item.image else nil) or "",
			amount = qty,
			label = if item then item.name else itemId,
			rarity = if item then item.rarity else nil,
		})
	end
	if grant.volts and grant.volts > 0 then
		-- Volts wear Legendary for the same reason they do on the ranked ladder: gold IS the currency's
		-- colour, and an untinted slot reads as a hole in the row.
		table.insert(out, { image = IconConfig.VOLTS, amount = grant.volts, label = "Volts", rarity = "Legendary" })
	end
	for _, id in grant.paints or {} do
		-- A spray has no icon of its own; IconConfig.KART is the mark the garage already uses for one.
		table.insert(out, { image = IconConfig.KART, amount = 1, label = id, rarity = "Rare" })
	end
	return out
end

return LevelRewardConfig
