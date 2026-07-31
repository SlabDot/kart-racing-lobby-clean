--!strict
--@title: AbilityStandConfig
--[[@description:
	Everything the lobby ability stand shows, and when. This is the file to edit -- the knobs are all
	at the top, the maths that uses them is at the bottom and shouldn't need touching.

	Read by Services/World/AbilityShopDisplay (server, picks the offers) and
	Controllers/Lobby/World/AbilityShopDisplay (client, paints them).
]]

local AbilityShopConfig = require(script.Parent.AbilityShopConfig)
local PriceConfig = require(script.Parent.PriceConfig)

local AbilityStandConfig = {}

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. TIMING
-- ─────────────────────────────────────────────────────────────────────────────

AbilityStandConfig.Timing = {
	-- How long ONE ability stays on the stand. The panels are staggered, so with 3 panels a new
	-- offer appears every SecondsPerOffer / 3 (480 -> something new every 2m40s, each offer up for 8m).
	SecondsPerOffer = 480,
}

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. WHAT CAN APPEAR
-- ─────────────────────────────────────────────────────────────────────────────

AbilityStandConfig.Pool = {
	-- Tick a tier off and it never reaches the stand. Rarity is derived from the ability's Volts
	-- price (AbilityShopConfig.rarityOf), so this filters by price band without a second ladder.
	Rarities = {
		Common = true,
		Rare = true,
		Epic = true,
		Legendary = true,
		Mythic = true,
	} :: { [string]: boolean },

	-- Never advertise these, whatever their rarity (ability ids).
	Exclude = {} :: { [string]: boolean },

	-- Set to a list of ids to pin the stand to exactly those, in that order, ignoring the filters
	-- above. Handy for an event weekend. nil = use the whole roster.
	Only = nil :: { string }?,
}

-- How OFTEN a tier turns up. Relative weights, not percentages: Common at 20 against Mythic at 1
-- means a Common is twenty times likelier to take a slot. Rarity comes from the ability's Volts
-- price (AbilityShopConfig.rarityOf), so pricing an ability also decides how scarce it looks here.
AbilityStandConfig.Weights = {
	Common = 20,
	Rare = 15,
	Epic = 8,
	Legendary = 3,
	Mythic = 1,
} :: { [string]: number }

-- Per-ability weight, when one item shouldn't follow its tier (a headline ability you want seen, or
-- one you want kept rare). Overrides the tier weight above.
AbilityStandConfig.WeightOverrides = {} :: { [string]: number }

-- ─────────────────────────────────────────────────────────────────────────────
-- 2b. STOCK
-- ─────────────────────────────────────────────────────────────────────────────

-- Off, to match the kart + ability shelves: scarcity across this game is the CLOCK, and an "8 LEFT"
-- line here would be the only surface still promising a count nothing enforces.
AbilityStandConfig.Stock = {
	Enabled = false,

	-- How many of an offer exist while it is up, rolled per tier. Rarer = scarcer.
	-- Every server rolls the same numbers from the same clock, so no networking is involved.
	ByRarity = {
		Common = { 15, 30 },
		Rare = { 10, 20 },
		Epic = { 6, 14 },
		Legendary = { 3, 8 },
		Mythic = { 1, 3 },
	} :: { [string]: { number } },

	Fallback = { 5, 15 },
}

-- ─────────────────────────────────────────────────────────────────────────────
-- 2c. THE PODIUM (panels carrying a Top = 1/2/3 attribute)
-- ─────────────────────────────────────────────────────────────────────────────

-- The featured abilities, best first. A panel with Top = 1 shows the first entry, Top = 2 the
-- second, and so on -- so reordering this list reorders the stand. These do NOT rotate; they are the
-- hand-picked headliners. The rotating offers are the panels WITHOUT a Top attribute.
AbilityStandConfig.Podium = {
	"BlackHole",
	"Rocket",
	"UFO",
} :: { string }

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. PRICES (what the panel advertises, in Robux)
-- ─────────────────────────────────────────────────────────────────────────────

-- The numbers live in PriceConfig, shared with every other purchasable; these are the same tables so
-- the shelf and the garage quote one price. The stand only takes a press once a developer product
-- for the ability exists (CatalogKinds.productName); until then the price is display-only.
AbilityStandConfig.Price = {
	Robux = PriceConfig.Robux.Abilities,
	VoltsPerRobux = PriceConfig.Conversion.VoltsPerRobux,
	Minimum = PriceConfig.Conversion.Minimum,
}

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. WHAT THE PANEL DRAWS
-- ─────────────────────────────────────────────────────────────────────────────

AbilityStandConfig.Show = {
	Stock = false, -- "14 LEFT" (needs a "Stock" TextLabel in the gui)
	Countdown = false, -- "NEW IN 2:31" (needs a "Countdown" TextLabel in the gui)
}

-- ═════════════════════════════════════════════════════════════════════════════
-- Logic below. Editing above is enough for everyday changes.
-- ═════════════════════════════════════════════════════════════════════════════

function AbilityStandConfig.rarityOf(abilityId: string): string
	return AbilityShopConfig.rarityOf(abilityId)
end

-- The Volts price is passed explicitly: priceOf applies the ability DefaultPrice to an unpriced id,
-- and the Robux price has to convert from what is actually charged rather than from a missing row.
function AbilityStandConfig.robuxOf(abilityId: string): number
	return PriceConfig.robux("Abilities", abilityId, AbilityShopConfig.priceOf(abilityId))
end

-- The abilities eligible today, in catalog order. `allIds` is passed in (rather than required here)
-- so this config never has to know about the ability catalog module.
function AbilityStandConfig.poolFrom(allIds: { string }): { string }
	local only = AbilityStandConfig.Pool.Only
	if only then
		return table.clone(only)
	end
	local out: { string } = {}
	for _, id in allIds do
		local sellable = AbilityShopConfig.priceOf(id) > 0 -- starters are already owned by everyone
		local allowed = AbilityStandConfig.Pool.Rarities[AbilityStandConfig.rarityOf(id)] == true
		if sellable and allowed and not AbilityStandConfig.Pool.Exclude[id] then
			table.insert(out, id)
		end
	end
	return out
end

function AbilityStandConfig.weightOf(abilityId: string): number
	local override = AbilityStandConfig.WeightOverrides[abilityId]
	if override then
		return math.max(0, override)
	end
	return math.max(0, AbilityStandConfig.Weights[AbilityStandConfig.rarityOf(abilityId)] or 1)
end

-- One weighted draw for a given (slot, attempt). Walks the pool ARRAY, never a dictionary: dictionary
-- order is not guaranteed in Luau, and the whole design rests on every server drawing identically
-- from the same seed. (That is the bug in most copies of this pattern.)
local function draw(slot: number, attempt: number, pool: { string }): string
	local total = 0
	for _, id in pool do
		total += AbilityStandConfig.weightOf(id)
	end
	if total <= 0 then
		return pool[(slot % #pool) + 1]
	end
	local rng = Random.new(slot * 1000 + attempt)
	local roll = rng:NextNumber() * total
	local cumulative = 0
	for _, id in pool do
		cumulative += AbilityStandConfig.weightOf(id)
		if roll <= cumulative then
			return id
		end
	end
	return pool[#pool]
end

-- Slots are resolved with a fixed run-up so the answer never depends on when you ask. Each slot
-- re-draws while it would duplicate one of the previous (panelCount - 1) slots -- exactly the ones
-- still on the stand beside it -- so no two panels can ever show the same ability.
local WARMUP = 8

local function picksThrough(newest: number, panelCount: number, pool: { string }): { [number]: string }
	local picks: { [number]: string } = {}
	local first = newest - (WARMUP + panelCount)
	for slot = first, newest do
		local chosen: string? = nil
		for attempt = 0, 12 do
			local candidate = draw(slot, attempt, pool)
			local clash = false
			for back = 1, panelCount - 1 do
				if picks[slot - back] == candidate then
					clash = true
					break
				end
			end
			if not clash then
				chosen = candidate
				break
			end
		end
		-- Pool too small or too lopsided to avoid a clash: take the draw anyway rather than stall.
		picks[slot] = chosen or draw(slot, 0, pool)
	end
	return picks
end

-- How many exist while an offer is up. Same clock, same seed, so every server shows the same number
-- without a single network call.
function AbilityStandConfig.stockAt(slot: number, abilityId: string): number
	local range = AbilityStandConfig.Stock.ByRarity[AbilityStandConfig.rarityOf(abilityId)]
		or AbilityStandConfig.Stock.Fallback
	local rng = Random.new(slot * 7919 + 13)
	return rng:NextInteger(range[1], range[2])
end

export type Offer = {
	abilityId: string,
	robux: number,
	rarity: string,
	stock: number,
	slot: number, -- the rotation slot this offer occupies; also the key for stock bookkeeping
}

-- The rotation is a pure function of the clock: no stored cursor, no per-server timer. Every server
-- computes the same offers for the same instant, a restart resumes mid-rotation instead of starting
-- over, and a purchase can be re-checked server-side with the same call.
-- Returns one offer per panel, plus the seconds until the next panel flips.
function AbilityStandConfig.rotationAt(now: number, panelCount: number, pool: { string }): ({ Offer }, number)
	local period = AbilityStandConfig.Timing.SecondsPerOffer
	if #pool == 0 or panelCount <= 0 then
		return {}, period
	end
	-- One panel changes every step, so each ability is up for the full period.
	local step = period / panelCount
	local newest = math.floor(now / step)
	local picks = picksThrough(newest, panelCount, pool)

	local offers: { Offer } = {}
	for panel = 1, panelCount do
		-- The most recent slot in this panel's lane (lanes are the residues mod panelCount), which is
		-- what keeps one panel steady while its neighbour changes.
		local slot = newest - ((newest - (panel - 1)) % panelCount)
		local abilityId = picks[slot]
		offers[panel] = {
			abilityId = abilityId,
			robux = AbilityStandConfig.robuxOf(abilityId),
			rarity = AbilityStandConfig.rarityOf(abilityId),
			stock = if AbilityStandConfig.Stock.Enabled then AbilityStandConfig.stockAt(slot, abilityId) else 0,
			slot = slot,
		}
	end
	return offers, step - (now % step)
end

return AbilityStandConfig
