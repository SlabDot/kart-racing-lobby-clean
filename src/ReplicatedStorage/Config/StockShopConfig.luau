--!strict
--@title: StockShopConfig
--[[@description:
	The rotating ability shelf behind the StockShop panel: what is on it and when the whole shelf
	resets. Knobs at the top, the clock maths at the bottom.

	Scarcity is TIME, not units: an ability on the shelf can be bought as often as players like for
	as long as the cycle lasts, and the pressure is that it leaves at the reset. Nothing counts down.

	Read by Services/Economy/StockShopService (server, publishes it) and
	Controllers/Lobby/Panels/StockShopController (client, paints it).

	The shelf itself is a pure function of the clock, so no cursor is stored anywhere and every server
	shows the same shelf at the same instant. Unlike the lobby stand (AbilityStandConfig), which flips
	one panel at a time, this one resets as a WHOLE -- that is what the authored "Resets in" header
	states, and staggering it would make that line a lie.
]]

local AbilityShopConfig = require(script.Parent.AbilityShopConfig)
local PriceConfig = require(script.Parent.PriceConfig)
local RankConfig = require(script.Parent.RankConfig)

local StockShopConfig = {}

-- WHERE A LOAN IS GOOD. The shelf lends what it carries (StockShopService.isLoaned), but only for
-- CASUAL racing and TRAINING -- never ranked, never the tutorial.
--
-- Ranked is a ladder, and a ladder run on a rented ability is measuring the shop rather than the
-- player; the trophies would be paid out for something that expires in ten minutes. The tutorial runs
-- on a fixed three (TutorialConfig.AllowedAbilities), so a loan there is an offer the first race
-- cannot take anyway.
--
-- `isRankedMode`, NOT `isRanked`: the latter answers no while the ranked feature is dark, which would
-- quietly let loans into ranked modes the moment they were switched on.
function StockShopConfig.lendsIn(modeId: string?, inTutorial: boolean?): boolean
	if inTutorial == true then
		return false
	end
	return not RankConfig.isRankedMode(modeId)
end

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. TIMING + SIZE
-- ─────────────────────────────────────────────────────────────────────────────

-- How long one shelf lasts. The header counts down to the next boundary, so this is the number the
-- player reads ("Resets in 9m").
StockShopConfig.ResetSeconds = 10 * 60

-- How many units the shelf carries. Capped by the pool -- no ability appears twice on one shelf.
StockShopConfig.Slots = 5

-- The dashboard product that buys an instant restock: a fresh shelf for that player alone, until the
-- cycle turns over and puts everyone back on the clock's. No price is written on our side -- the
-- button prompts and Roblox's own dialog is where the cost is read (docs/monetization.md).
StockShopConfig.RestockProduct = "Ability Restock"

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. WHAT CAN APPEAR
-- ─────────────────────────────────────────────────────────────────────────────

StockShopConfig.Pool = {
	-- Tick a tier off and it never reaches the shelf. Rarity is derived from the Volts price
	-- (AbilityShopConfig.rarityOf), so this filters by price band without a second ladder.
	Rarities = {
		Common = true,
		Rare = true,
		Epic = true,
		Legendary = true,
		Mythic = true,
	} :: { [string]: boolean },

	Exclude = {} :: { [string]: boolean },

	-- A list of ids pins the shelf to exactly those, in that order, ignoring the filters above.
	Only = nil :: { string }?,

	-- Ids that take the front slots of EVERY shelf; the remaining slots are rolled as usual. The
	-- tutorial sends a new player to buy MiniMode, so it can never be a cycle away; Magnetizer is
	-- held the same way rather than weighted, because "often" still leaves cycles without it.
	Pinned = { "MiniMode", "Magnetizer" } :: { string },
}

-- Relative weights, not percentages: Rare at 15 against Mythic at 0.5 means a Rare is thirty times
-- likelier to take a slot.
StockShopConfig.Weights = {
	Common = 20,
	Rare = 15,
	Epic = 4,
	Legendary = 1.5,
	Mythic = 0.5,
} :: { [string]: number }

-- Per id, replacing its tier weight. SlimeThrow is deliberately far above its own tier; the three
-- top-end casts sit below theirs, so the shelf's ceiling stays a rare sight.
StockShopConfig.WeightOverrides = {
	SlimeThrow = 45,
	Rocket = 0.6,
	UFO = 0.5,
	BlackHole = 0.25,
} :: { [string]: number }

-- ═════════════════════════════════════════════════════════════════════════════
-- Logic below. Editing above is enough for everyday changes.
-- ═════════════════════════════════════════════════════════════════════════════

function StockShopConfig.rarityOf(abilityId: string): string
	return AbilityShopConfig.rarityOf(abilityId)
end

function StockShopConfig.voltsOf(abilityId: string): number
	return AbilityShopConfig.priceOf(abilityId)
end

-- Passed the Volts price explicitly: an unpriced ability sells at the ability DefaultPrice, and the
-- Robux conversion has to follow what is actually charged rather than a missing row.
function StockShopConfig.robuxOf(abilityId: string): number
	return PriceConfig.robux("Abilities", abilityId, StockShopConfig.voltsOf(abilityId))
end

function StockShopConfig.weightOf(abilityId: string): number
	local override = StockShopConfig.WeightOverrides[abilityId]
	if override then
		return math.max(0, override)
	end
	return math.max(0, StockShopConfig.Weights[StockShopConfig.rarityOf(abilityId)] or 1)
end

-- The abilities eligible today, in catalog order. `allIds` is passed in so this config never has to
-- know about the ability catalog module.
function StockShopConfig.poolFrom(allIds: { string }): { string }
	local only = StockShopConfig.Pool.Only
	if only then
		return table.clone(only)
	end
	local out: { string } = {}
	for _, id in allIds do
		local sellable = StockShopConfig.voltsOf(id) > 0 -- starters are already owned by everyone
		local allowed = StockShopConfig.Pool.Rarities[StockShopConfig.rarityOf(id)] == true
		if sellable and allowed and not StockShopConfig.Pool.Exclude[id] then
			table.insert(out, id)
		end
	end
	return out
end

-- Walks the pool ARRAY, never a dictionary: dictionary order is not guaranteed in Luau, and the whole
-- design rests on every server drawing identically from the same seed.
local function draw(seed: number, pool: { string }): string
	local total = 0
	for _, id in pool do
		total += StockShopConfig.weightOf(id)
	end
	if total <= 0 then
		return pool[(seed % #pool) + 1]
	end
	local roll = Random.new(seed):NextNumber() * total
	local cumulative = 0
	for _, id in pool do
		cumulative += StockShopConfig.weightOf(id)
		if roll <= cumulative then
			return id
		end
	end
	return pool[#pool]
end

-- The cycle covering `now`, and the unix time it ends.
function StockShopConfig.cycleAt(now: number): (number, number)
	local cycle = math.floor(now / StockShopConfig.ResetSeconds)
	return cycle, (cycle + 1) * StockShopConfig.ResetSeconds
end

export type Offer = {
	slot: number,
	abilityId: string,
	volts: number,
	robux: number,
	rarity: string,
}

-- `salt` is a paid restock: 0 is the shelf the clock implies (what every server draws), anything else
-- a private roll that player bought. It only reaches the seed, so a restocked shelf is drawn by exactly
-- the same weights as a free one.
function StockShopConfig.shelfAt(cycle: number, pool: { string }, salt: number?): { Offer }
	local roll = salt or 0
	local offers: { Offer } = {}
	local taken: { [string]: boolean } = {}

	local shelved: { string } = {}
	-- Pinned ids hold the front slots of the CLOCK's shelf only. They are there so the tutorial's target
	-- is never a cycle away, which is answered the moment the base shelf carries them -- and a player who
	-- has just paid for a restock would otherwise be sold a slot they already knew was coming.
	for _, id in (if roll == 0 then StockShopConfig.Pool.Pinned else {}) do
		if not taken[id] then
			taken[id] = true
			table.insert(shelved, id)
		end
	end

	local free = 0
	for _, id in pool do
		if not taken[id] then
			free += 1
		end
	end

	for slot = #shelved + 1, math.min(StockShopConfig.Slots, #shelved + free) do
		local chosen: string? = nil
		for attempt = 0, 12 do
			local candidate = draw(cycle * 1013 + roll * 7919 + slot * 17 + attempt, pool)
			if not taken[candidate] then
				chosen = candidate
				break
			end
		end
		if not chosen then
			-- The draws kept landing on units already shelved (a lopsided pool). Take the first free id
			-- rather than leaving a hole: the slot count is already clamped to the pool, so one exists.
			for _, id in pool do
				if not taken[id] then
					chosen = id
					break
				end
			end
		end
		local abilityId = chosen :: string
		taken[abilityId] = true
		table.insert(shelved, abilityId)
	end

	for slot, abilityId in shelved do
		offers[slot] = {
			slot = slot,
			abilityId = abilityId,
			volts = StockShopConfig.voltsOf(abilityId),
			robux = StockShopConfig.robuxOf(abilityId),
			rarity = StockShopConfig.rarityOf(abilityId),
		}
	end
	return offers
end

return StockShopConfig
