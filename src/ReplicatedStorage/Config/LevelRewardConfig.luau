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

-- A TEMPORARY unlock: an ability of `rarity`, rolled per player and taken back after `minutes`. Not a
-- grant field, because a grant is forever -- this rides AdminLoan (LevelRewardService), the same
-- ledger the admin toys use, so a server dying mid-loan hands it back on the next profile load.
export type Loan = { rarity: string, minutes: number }

export type Row = {
	grant: ShopConfig.Grant?,
	loan: Loan?,
	-- A prize that is a DIFFERENT thing per player: the CatalogKinds kinds it may be drawn from, in
	-- preference order of nothing -- one is picked at random from those with anything left to give. The
	-- draw is the server's (LevelRewardService), because only it can see what this player already owns.
	roll: { string }?,
	-- Only for a row the grant vocabulary can't describe (the loan); everything else names itself off
	-- ItemConfig, so a renamed wheel is renamed here too.
	label: string?,
	image: string?,
}

-- The spray level 4 hands over. A concrete id rather than a roll: this slot is ADVERTISED a level
-- ahead on the win screen, and a promise the player can see has to be the thing they get.
LevelRewardConfig.StarterSpray = "Hazard"

-- EVERY LEVEL PAYS. The named ones below are the milestones; every level between them is filled by
-- the band table under it -- an even level hands over a Basic Wheel, an odd one hands over Volts. A
-- gap that pays nothing is a level-up the win screen has to apologise for.
LevelRewardConfig.MaxLevel = 100

LevelRewardConfig.Rewards = {
	[2] = { grant = { items = { crate_basic = 1 } } },
	[3] = { grant = { volts = 50 } },
	[4] = { grant = { items = { crate_basic = 1 }, paints = { LevelRewardConfig.StarterSpray } } },
	[5] = { grant = { volts = 250 } },
	[10] = { grant = { items = { crate_basic = 3 } } },
	[15] = { loan = { rarity = "Legendary", minutes = 5 }, label = "Legendary Ability (5 min)",
		image = IconConfig.ABILITY },
	[25] = { grant = { items = { crate_basic = 5 } } },
	-- THE EXCLUSIVE WHEEL IS THE RARE ONE and the ladder is the only place that gives it away, so these
	-- four rows are the whole supply: SEVEN wheels across 100 levels. It rolls ability skins that
	-- otherwise cost Robux -- handing out ten in one row makes the shelf it came from worthless.
	[30] = { grant = { items = { crate_gold = 1 } } },
	[40] = { grant = { items = { crate_gold = 1 }, volts = 350 } },
	[50] = { grant = { items = { crate_gold = 2 } } },
	[75] = { grant = { items = { crate_gold = 3 } } },
	-- The top of the ladder is a SKIN, not wheels that roll for one. Five Exclusive Wheels could still
	-- hand a player nothing but duplicates; reaching 100 has to be the one prize that cannot miss.
	[100] = { roll = { "ModelSkins", "AbilitySkins" }, grant = { volts = 1000 },
		label = "Random Skin", image = IconConfig.KART },
} :: { [number]: Row }

-- What an unnamed level pays, by band, so level 60 is not paid like level 6. First row whose `upTo`
-- the level is at or under wins.
LevelRewardConfig.Gap = {
	{ upTo = 20, wheels = 1, volts = 50 },
	{ upTo = 50, wheels = 1, volts = 100 },
	{ upTo = 75, wheels = 2, volts = 175 },
	{ upTo = math.huge, wheels = 2, volts = 250 },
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
	if row.loan then
		table.insert(out, {
			image = row.image or "",
			amount = 1,
			label = row.label or `{row.loan.rarity} Ability`,
			rarity = row.loan.rarity,
		})
	end
	local grant = row.grant
	if not grant then
		return out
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
