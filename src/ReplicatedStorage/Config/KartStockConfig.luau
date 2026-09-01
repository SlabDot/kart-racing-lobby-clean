--!strict
--@title: KartStockConfig
--[[@description:
	Which karts the garage may SELL this cycle, and when the shelf resets. Knobs at the top, the clock
	maths at the bottom.

	Read by Services/Economy/KartStockService (server, publishes it) and
	Controllers/Lobby/Garage/GarageStock (client, paints the readout + countdown).

	Same clock-derived design as StockShopConfig: the shelf is a pure function of the instant, so no
	cursor is stored and every server offers the same karts at the same time. Scarcity is TIME and
	nothing else -- a shelved kart never runs out, it just leaves at the reset, which is why there is
	no per-server remainder for a server hop to reset. It differs from the ability shelf in what being
	off-shelf MEANS: the garage always shows the whole roster, so an unshelved kart greys its BUY
	rather than disappearing. A free kart is never shelved: absence from PriceConfig.Volts.Karts is
	what makes it a starter, and a starter is always buyable.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local KartShopConfig = require(script.Parent.KartShopConfig)
local PriceConfig = require(script.Parent.PriceConfig)
local StockText = require(script.Parent.StockText)

local KartStockConfig = {}

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. TIMING + SIZE
-- ─────────────────────────────────────────────────────────────────────────────

-- How long one shelf lasts. The garage counts down to the next boundary, so this is the number the
-- player reads.
KartStockConfig.ResetSeconds = 15 * 60

-- How many of the purchasable karts carry stock at once. Below the roster size on purpose -- that
-- gap is the rotation, and it is the reason to come back next hour. Set it at or above the roster
-- and every kart is always buyable (stock still runs down, it just never rotates).
KartStockConfig.Slots = 3

-- How many of those slots must hold a kart the LAST cycle didn't. A shelf is always all-unique
-- within itself; this is what stops two shelves in a row from looking the same. At Slots 3 and
-- MinChanged 2, one kart may carry over and the other two are always new. It is a floor, not a
-- quota -- an all-new shelf satisfies it and happens often.
--
-- Clamped to what the pool can honour: a pool of exactly `Slots` karts has no room to rotate, and
-- the draw relaxes rather than looping forever.
KartStockConfig.MinChanged = 2

-- How often the carry-over slot is given up too, so the whole shelf turns over. Without it the draw
-- spends its one allowance nearly every cycle and "at least 2 change" becomes "exactly 2 change" --
-- a floor the player can read as a pattern. Rolled off the cycle, so every server drops the same ones.
KartStockConfig.FullRefreshChance = 0.35

-- The shelf sequence starts here, and every server walks the same chain forward from it -- which is
-- what lets a rule about the PREVIOUS shelf stay a pure function of the clock with nothing stored.
-- Cost is one cheap draw per elapsed cycle, memoised, on the first shelf a server builds.
-- Moving this re-rolls history: every shelf after it shifts.
KartStockConfig.Epoch = 1782950400 -- 2026-07-01T00:00:00Z

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. WHAT CAN APPEAR
-- ─────────────────────────────────────────────────────────────────────────────

KartStockConfig.Pool = {
	-- Tick a tier off and it never reaches the shelf. Rarity comes from the kart's own descriptor
	-- (KartConfigs), not from its price, so repricing a kart doesn't silently move its tier.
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

-- Relative weights, not percentages: Rare at 15 against Legendary at 3 means a Rare is five times
-- likelier to take a slot.
KartStockConfig.Weights = {
	Common = 20,
	Rare = 15,
	Epic = 8,
	Legendary = 3,
	Mythic = 1,
} :: { [string]: number }

-- Per-kart, winning over its tier's weight. MaxPerRarity lets only one Legendary on the shelf at a
-- time, so this is what decides WHICH of the two it is: the Super Car is the top of the ladder and
-- the dearest thing in the game, so it comes up a third as often as the Formula Car.
KartStockConfig.WeightOverrides = {
	Kart6 = 1, -- Super Car, against Kart4 Formula Car's Legendary 3
} :: { [string]: number }

-- How many slots one tier may fill at once. Two Legendaries standing side by side flattens the top of
-- the ladder: the tier is meant to be the thing worth coming back for, and a pair of them reads as a
-- sale rather than a find. A tier not listed here is uncapped -- three Commons is a quiet hour, which
-- is fine.
--
-- Like MinChanged this is a preference, not a guarantee: a pool that cannot honour it fills the slot
-- anyway, because a shelf with a hole in it is worse.
KartStockConfig.MaxPerRarity = {
	Legendary = 1,
	Mythic = 1,
} :: { [string]: number }

-- Tiers a given SLOT may not hold, by slot number. Slot 2 is the CENTRE pedestal -- the stands run
-- 1/2/3 along the row and the middle one is pushed forward, so it is the one a player walks toward
-- and the one that sets what the whole shelf is worth. A Rare there reads as a quiet hour however
-- good the wings are, so the centre is kept for the tiers that are worth the walk. Rare still shelves
-- freely on 1 and 3, at its usual weight -- this moves it, it does not make it rarer.
--
-- Like MaxPerRarity this is a preference, not a guarantee: it is the LAST rule given up when the pool
-- cannot fill a slot any other way, because an empty pedestal is worse than a Rare in the middle.
-- With the roster as it stands (2 Rare, 3 Epic, 2 Legendary sellable) the centre always has the three
-- Epics to fall back on, even on the cycles the Legendary gate is shut.
KartStockConfig.SlotRarityExclude = {
	[2] = { Rare = true },
} :: { [number]: { [string]: boolean } }

-- How often a tier is ELIGIBLE for the shelf at all, rolled once per cycle off the clock so every
-- server gates the same hours. A tier that loses its roll is dropped from the pool before the draw.
--
-- This is the knob that actually makes the top of the ladder scarce, and `Weights` is not. Six karts
-- are sellable, three pedestals show at once, and MinChanged forces most of them over every cycle --
-- so on a full-refresh the shelf is very nearly the COMPLEMENT of the last one, and a tier holding a
-- third of the roster lands almost every cycle no matter how low its weight is. Weight decides which
-- kart wins a slot it is eligible for; this decides how often it is eligible.
--
-- A tier not listed here is always eligible. Set one to 1 to turn the gate off for it.
KartStockConfig.RarityChance = {
	Legendary = 0.10,
	Mythic = 0.10,
} :: { [string]: number }

-- The pedestals state availability only -- a world sign is read by everyone walking past, so it has
-- no "OWNED" to say. The words themselves come from StockText, so the sign and the garage panel two
-- steps away can never phrase the same state differently. The other half of that look is the authored
-- InStock / OutStock gradient pair, which both surfaces switch between rather than writing a
-- TextColor3 -- a gradient multiplies the text colour, so tinting the label washes the ramp out.
function KartStockConfig.readout(shelved: boolean): string
	return StockText.readout(false, shelved)
end

-- ═════════════════════════════════════════════════════════════════════════════
-- Logic below. Editing above is enough for everyday changes.
-- ═════════════════════════════════════════════════════════════════════════════

function KartStockConfig.rarityOf(kartId: string): string
	local desc = KartConfigs.descriptorOf(kartId)
	return if desc then desc.Rarity else "Common"
end

function KartStockConfig.voltsOf(kartId: string): number
	return KartShopConfig.priceOf(kartId) or 0
end

function KartStockConfig.robuxOf(kartId: string): number
	return PriceConfig.robux("Karts", kartId, KartStockConfig.voltsOf(kartId))
end

function KartStockConfig.slotAllows(slot: number, rarity: string): boolean
	local blocked = KartStockConfig.SlotRarityExclude[slot]
	return not (blocked and blocked[rarity])
end

function KartStockConfig.weightOf(kartId: string): number
	local override = KartStockConfig.WeightOverrides[kartId]
	if override then
		return math.max(0, override)
	end
	return math.max(0, KartStockConfig.Weights[KartStockConfig.rarityOf(kartId)] or 1)
end

-- The karts eligible today, in roster order. `allIds` is passed in so this config never has to know
-- how the caller enumerates the roster.
function KartStockConfig.poolFrom(allIds: { string }): { string }
	local only = KartStockConfig.Pool.Only
	if only then
		return table.clone(only)
	end
	local out: { string } = {}
	for _, id in allIds do
		local sellable = not KartShopConfig.isFreeKart(id) -- starters are already owned by everyone
		local allowed = KartStockConfig.Pool.Rarities[KartStockConfig.rarityOf(id)] == true
		if sellable and allowed and not KartStockConfig.Pool.Exclude[id] then
			table.insert(out, id)
		end
	end
	return out
end

-- The tiers locked out of `cycle`. Rolled in SORTED order from one generator rather than per rarity:
-- dictionary order is not guaranteed in Luau, and two servers walking RarityChance differently would
-- hand the same cycle different gates.
local function blockedTiers(cycle: number): { [string]: boolean }
	local tiers: { string } = {}
	for rarity in KartStockConfig.RarityChance do
		table.insert(tiers, rarity)
	end
	table.sort(tiers)
	local rng = Random.new(cycle * 7919 + 13)
	local blocked: { [string]: boolean } = {}
	for _, rarity in tiers do
		if rng:NextNumber() >= KartStockConfig.RarityChance[rarity] then
			blocked[rarity] = true
		end
	end
	return blocked
end

-- The pool this cycle draws from, minus the tiers that lost their roll. A gate that cannot leave
-- enough karts to fill the pedestals is dropped whole: an empty plinth is worse than a Legendary
-- turning up an hour early.
local function gatedPool(cycle: number, pool: { string }): { string }
	local blocked = blockedTiers(cycle)
	if not next(blocked) then
		return pool
	end
	local out: { string } = {}
	for _, id in pool do
		if not blocked[KartStockConfig.rarityOf(id)] then
			table.insert(out, id)
		end
	end
	return if #out >= math.min(KartStockConfig.Slots, #pool) then out else pool
end

-- Walks the pool ARRAY, never a dictionary: dictionary order is not guaranteed in Luau, and the whole
-- design rests on every server drawing identically from the same seed.
local function draw(seed: number, pool: { string }): string
	local total = 0
	for _, id in pool do
		total += KartStockConfig.weightOf(id)
	end
	if total <= 0 then
		return pool[(seed % #pool) + 1]
	end
	local roll = Random.new(seed):NextNumber() * total
	local cumulative = 0
	for _, id in pool do
		cumulative += KartStockConfig.weightOf(id)
		if roll <= cumulative then
			return id
		end
	end
	return pool[#pool]
end

-- Studio only: an hour-long shelf cannot be watched rotate, so nothing about the rotation is testable
-- without waiting one out. Set workspace.KartStockSeconds to something short (60) and every cycle
-- boundary follows it — the service's sleep, the countdown, and the draw chain all read this.
-- Ignored outside Studio, so a live server can never be talked into a 10-second shelf.
function KartStockConfig.resetSeconds(): number
	if RunService:IsStudio() then
		local override = tonumber(workspace:GetAttribute("KartStockSeconds"))
		if override and override > 0 then
			return override
		end
	end
	return KartStockConfig.ResetSeconds
end

-- The cycle covering `now`, and the unix time it ends.
function KartStockConfig.cycleAt(now: number): (number, number)
	local period = KartStockConfig.resetSeconds()
	local cycle = math.floor(now / period)
	return cycle, (cycle + 1) * period
end

export type Offer = {
	slot: number,
	kartId: string,
	volts: number,
	robux: number,
	rarity: string,
}

-- One cycle's karts. Four rules, hardest first: no kart twice on one shelf, no tier the CENTRE slot
-- refuses (SlotRarityExclude), no tier over its `MaxPerRarity` cap, and at most `Slots - MinChanged`
-- carried over from `previous`. Uniqueness stops the shelf offering the same kart twice, the slot rule
-- keeps the middle pedestal worth walking to, the cap keeps the top of the ladder scarce, and the
-- carry-over budget is what makes the shelf visibly turn over.
--
-- They relax in reverse of that order when the pool is too small to honour them (a three-kart pool
-- cannot rotate two out of three) -- a repeated kart is a smaller lie than two Legendaries, and both
-- beat a slot with nothing in it.
-- RELAX_SLOT is last on purpose: the centre pedestal's tier rule is the one worth holding longest,
-- so it outlives both the carry-over budget and the per-tier cap and is only given up to avoid an
-- empty plinth.
local RELAX_NONE, RELAX_CARRY, RELAX_CAP, RELAX_SLOT = 0, 1, 2, 3

local function drawIds(cycle: number, pool: { string }, previous: { [string]: boolean }): { string }
	local slots = math.min(KartStockConfig.Slots, #pool)
	local budget = math.max(0, slots - math.min(KartStockConfig.MinChanged, math.max(0, #pool - slots)))
	if Random.new(cycle * 104729):NextNumber() < KartStockConfig.FullRefreshChance then
		budget = 0 -- a clean sweep this cycle: nothing from the last shelf may come back
	end
	local ids: { string } = {}
	local taken: { [string]: boolean } = {}
	local perRarity: { [string]: number } = {}
	local carried = 0

	local function accept(id: string, slot: number, relax: number): boolean
		if taken[id] then
			return false
		end
		local repeated = previous[id] == true
		if repeated and carried >= budget and relax < RELAX_CARRY then
			return false
		end
		local rarity = KartStockConfig.rarityOf(id)
		local cap = KartStockConfig.MaxPerRarity[rarity]
		if cap and (perRarity[rarity] or 0) >= cap and relax < RELAX_CAP then
			return false
		end
		if not KartStockConfig.slotAllows(slot, rarity) and relax < RELAX_SLOT then
			return false
		end
		taken[id] = true
		perRarity[rarity] = (perRarity[rarity] or 0) + 1
		if repeated then
			carried += 1
		end
		return true
	end

	for slot = 1, slots do
		local chosen: string? = nil
		for attempt = 0, 24 do
			local candidate = draw(cycle * 2179 + slot * 23 + attempt, pool)
			if accept(candidate, slot, RELAX_NONE) then
				chosen = candidate
				break
			end
		end
		-- The draws kept landing on karts already shelved, over the carry-over budget or over their
		-- tier's cap (a lopsided pool). Walk the pool in order, giving up one rule per pass. The slot
		-- count is clamped to the pool, so the last pass -- which only asks that the kart isn't already
		-- on this shelf -- always finds one.
		for relax = RELAX_NONE, RELAX_SLOT do
			if chosen then
				break
			end
			for _, id in pool do
				if accept(id, slot, relax) then
					chosen = id
					break
				end
			end
		end
		ids[slot] = chosen :: string
	end
	return ids
end

-- The walk that makes "at least MinChanged changed" a clock function: each shelf is drawn against the
-- one before it, all the way back to the Epoch, so every server independently arrives at the same
-- chain. `chainIds` caches where the walk got to, which is why a live server pays one draw an hour
-- rather than replaying history each time.
local chainCycle: number? = nil
local chainIds: { string } = {}
local chainKey = ""

-- Bounds the catch-up walk to ~100ms of draws. Uncapped it grows with the Epoch's age (a year of
-- hourly shelves is ~9k steps) and a Studio KartStockSeconds of 60 would ask for millions.
--
-- The cost of capping: two servers that cold-started in DIFFERENT cycles anchor their window
-- differently and can land on different karts. Stock is per-server anyway, and a live server still
-- chains its own consecutive shelves one step at a time — which is what "at least 2 change" is
-- actually about. Exact agreement everywhere would need the shelf drawn from a per-era permutation
-- instead of a chain; worth doing if the shelf ever has to match across servers.
local MAX_WALK = 1000

local function idsAt(cycle: number, pool: { string }): { string }
	local key = table.concat(pool, ",")
	if key ~= chainKey then -- the pool changed under us; the cached chain describes a different game
		chainKey, chainCycle, chainIds = key, nil, {}
	end
	if chainCycle == cycle then
		return chainIds
	end
	local epochCycle = math.floor(KartStockConfig.Epoch / KartStockConfig.resetSeconds())
	local from, previous = math.max(epochCycle, cycle - MAX_WALK), {} :: { [string]: boolean }
	if chainCycle and chainCycle < cycle then
		from = chainCycle + 1
		for _, id in chainIds do
			previous[id] = true
		end
	end
	-- A clock behind the Epoch (Studio, a skewed host) has no history to walk; draw it standalone.
	from = math.min(from, cycle)
	local ids = {}
	for c = from, cycle do
		ids = drawIds(c, gatedPool(c, pool), previous)
		previous = {}
		for _, id in ids do
			previous[id] = true
		end
	end
	chainCycle, chainIds = cycle, ids
	return ids
end

function KartStockConfig.shelfAt(cycle: number, pool: { string }): { Offer }
	local offers: { Offer } = {}
	for slot, kartId in idsAt(cycle, pool) do
		offers[slot] = {
			slot = slot,
			kartId = kartId,
			volts = KartStockConfig.voltsOf(kartId),
			robux = KartStockConfig.robuxOf(kartId),
			rarity = KartStockConfig.rarityOf(kartId),
		}
	end
	return offers
end

return KartStockConfig
