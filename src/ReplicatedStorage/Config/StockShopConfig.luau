--!strict
--@title: StockShopConfig
--[[@description:
	The rotating ability shelf behind the StockShop panel: what is on it, how many of each exist, and
	when the whole shelf resets. Knobs at the top, the clock maths at the bottom.

	Read by Services/Economy/StockShopService (server, owns what is LEFT) and
	Controllers/Lobby/Panels/StockShopController (client, paints it).

	The shelf itself is a pure function of the clock, so no cursor is stored anywhere and every server
	shows the same shelf at the same instant. Unlike the lobby stand (AbilityStandConfig), which flips
	one panel at a time, this one resets as a WHOLE -- that is what the authored "Resets in 2h" header
	states, and staggering it would make that line a lie.
]]

local AbilityShopConfig = require(script.Parent.AbilityShopConfig)
local PriceConfig = require(script.Parent.PriceConfig)

local StockShopConfig = {}

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. TIMING + SIZE
-- ─────────────────────────────────────────────────────────────────────────────

-- How long one shelf lasts. The header counts down to the next boundary, so this is the number the
-- player reads ("Resets in 2h").
StockShopConfig.ResetSeconds = 2 * 60 * 60

-- How many units the shelf carries. Capped by the pool -- no ability appears twice on one shelf.
StockShopConfig.Slots = 5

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
}

-- Relative weights, not percentages: Rare at 15 against Mythic at 1 means a Rare is fifteen times
-- likelier to take a slot.
StockShopConfig.Weights = {
	Common = 20,
	Rare = 15,
	Epic = 8,
	Legendary = 3,
	Mythic = 1,
} :: { [string]: number }

StockShopConfig.WeightOverrides = {} :: { [string]: number }

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. STOCK
-- ─────────────────────────────────────────────────────────────────────────────

StockShopConfig.Stock = {
	-- How many of a unit exist for the cycle, rolled per tier. Rarer = scarcer.
	ByRarity = {
		Common = { 12, 25 },
		Rare = { 8, 16 },
		Epic = { 5, 10 },
		Legendary = { 2, 6 },
		Mythic = { 1, 3 },
	} :: { [string]: { number } },

	Fallback = { 5, 12 },
}

-- The badge over each unit: counts ("7 LEFT") or the plain "IN STOCK!" the art shipped with.
StockShopConfig.ShowCounts = false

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

-- How many of `abilityId` exist for this cycle. Same clock, same seed, so every server rolls the same
-- number without a single network call; what has been SPENT is the service's business.
function StockShopConfig.stockAt(cycle: number, slot: number, abilityId: string): number
	local range = StockShopConfig.Stock.ByRarity[StockShopConfig.rarityOf(abilityId)]
		or StockShopConfig.Stock.Fallback
	return Random.new(cycle * 7919 + slot * 31):NextInteger(range[1], range[2])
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
	stock: number, -- rolled for the cycle; the remaining count is the service's
}

function StockShopConfig.shelfAt(cycle: number, pool: { string }): { Offer }
	local offers: { Offer } = {}
	local taken: { [string]: boolean } = {}
	for slot = 1, math.min(StockShopConfig.Slots, #pool) do
		local chosen: string? = nil
		for attempt = 0, 12 do
			local candidate = draw(cycle * 1013 + slot * 17 + attempt, pool)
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
		offers[slot] = {
			slot = slot,
			abilityId = abilityId,
			volts = StockShopConfig.voltsOf(abilityId),
			robux = StockShopConfig.robuxOf(abilityId),
			rarity = StockShopConfig.rarityOf(abilityId),
			stock = StockShopConfig.stockAt(cycle, slot, abilityId),
		}
	end
	return offers
end

return StockShopConfig
