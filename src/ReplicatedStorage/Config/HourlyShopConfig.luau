--!strict
--@title: HourlyShopConfig
--[[@description:
	The shop's HOURLY shelf: two rows of five, and when they turn over. Knobs at the top, the clock
	maths at the bottom.

	Read by Services/Economy/HourlyShopService (server, publishes it and honours the buys) and
	Controllers/Lobby/Panels/ShopHourly (client, paints the cards + countdown).

	Same clock-derived design as KartStockConfig and StockShopConfig: a shelf is a pure function of
	the cycle, so nothing is stored and every server offers the same thing at the same instant.

	It differs in ONE way, and that difference is the whole feature: a player can pay to skip ahead.
	`RerollCost` Volts buys the NEXT shelf early, for that player only, which makes the draw a
	function of (cycle, reroll count) rather than of the cycle alone. That count is the only thing
	about this shelf that is ever stored, and it is dropped when the cycle rolls over -- so a player
	who pays is running ahead inside the hour, not building a permanent private catalogue.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local AbilityShopConfig = require(script.Parent.AbilityShopConfig)
local AbilitySkinConfig = require(script.Parent.AbilitySkinConfig)
local KartShopConfig = require(script.Parent.KartShopConfig)
local KartSkinConfig = require(script.Parent.KartSkinConfig)
local PriceConfig = require(script.Parent.PriceConfig)
local RarityConfig = require(script.Parent.RarityConfig)

local HourlyShopConfig = {}

export type Offer = { kind: string, id: string, rarity: string, volts: number, robux: number }

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. TIMING + SIZE
-- ─────────────────────────────────────────────────────────────────────────────

HourlyShopConfig.ResetSeconds = 60 * 60

-- Slots per row. Both authored rows carry five cards
-- (LobbyUI.FullscreenShop.Main.Hourly.Main."Kart Ability Skins" / "Kart Sprays"), and a shelf that
-- draws fewer leaves a hole rather than a shorter row.
HourlyShopConfig.Slots = 5

-- What skipping ahead costs, per skip WITHIN THE HOUR. The first is pocket change and the fifth is a
-- real spend: the ladder is what stops a player rolling the shelf twenty times to fish out a Mythic,
-- without making the first look a decision anyone has to think about. Past the end of the ladder the
-- last rung repeats -- the cost stops climbing rather than the button dying, so a player who wants to
-- keep going always can and always pays the top rate.
--
-- The count resets with the cycle, so the ladder starts again at 15 every hour.
HourlyShopConfig.RerollCosts = { 15, 25, 50, 75, 100 }

-- What the NEXT skip costs someone who has already taken `done` of them this cycle.
function HourlyShopConfig.rerollCost(done: number): number
	local ladder = HourlyShopConfig.RerollCosts
	return ladder[math.clamp(done + 1, 1, #ladder)]
end

-- The shelf sequence starts here and every server walks the same chain forward from it. Moving this
-- re-rolls history: every shelf after it shifts.
HourlyShopConfig.Epoch = 1782950400 -- 2026-07-01T00:00:00Z

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. WHAT CAN APPEAR
-- ─────────────────────────────────────────────────────────────────────────────

-- The TOP row is the paid shelf -- kart skins, ability skins and abilities together, competing for
-- the same five slots. Deliberately mixed: three kinds each getting a guaranteed slot would make the
-- row a fixed template, and the point of a rotating shelf is that you don't know what is on it.
HourlyShopConfig.PAID = "Paid"
-- The BOTTOM row is sprays alone. They are the cheap, repeatable buy and would never win a slot
-- against a 799-Robux skin on weight, so they get their own row rather than a share of one.
HourlyShopConfig.SPRAYS = "Sprays"

HourlyShopConfig.Exclude = {
	-- Anything a bundle or a pass hands over. Same rule as the crates: a rotating shelf that sells
	-- bundle content is a cheaper door onto a Robux purchase.
	Kart5_Slime = true,
	Kart5_VIP = true,
	Slime = true,
	VIP = true,
} :: { [string]: boolean }

-- Relative weights, not percentages. A Rare at 15 against a Legendary at 3 is five times likelier to
-- take a slot.
HourlyShopConfig.Weights = {
	Common = 20,
	Rare = 15,
	Epic = 8,
	Legendary = 3,
	Mythic = 1,
} :: { [string]: number }

-- How many slots one tier may fill at once, per row. Two Legendaries side by side flattens the top of
-- the ladder -- the tier is what the row is meant to be worth coming back for, and a pair reads as a
-- sale rather than a find. A preference, not a guarantee: a pool that cannot honour it fills the slot
-- anyway, because a row with a hole in it is worse.
HourlyShopConfig.MaxPerRarity = {
	Legendary = 1,
	Mythic = 1,
} :: { [string]: number }

-- ═════════════════════════════════════════════════════════════════════════════
-- Logic below. Editing above is enough for everyday changes.
-- ═════════════════════════════════════════════════════════════════════════════

local function offer(kind: string, id: string, rarity: string, volts: number): Offer
	return { kind = kind, id = id, rarity = rarity, volts = volts, robux = PriceConfig.robux(kind, id, volts) }
end

-- Built fresh rather than cached: the price tables are stamped at require time by several configs, and
-- a pool captured at load could be built before the last stamp lands.
local function paidPool(): { Offer }
	local out: { Offer } = {}
	for _, list in KartSkinConfig.Skins do
		for _, skin in list do
			-- Priced means sellable, and nothing else does: an unpriced skin is crate-only, admin, a
			-- gamepass reward or somebody's personal kart, and none of those belong on a shelf.
			local robux = PriceConfig.Robux.ModelSkins[skin.Id]
			if robux and not HourlyShopConfig.Exclude[skin.Id] then
				table.insert(out, offer("ModelSkins", skin.Id, skin.Rarity, 0))
			end
		end
	end
	for _, list in AbilitySkinConfig.Skins do
		for _, skin in list do
			local robux = PriceConfig.Robux.AbilitySkins[skin.Id]
			if robux and not skin.AdminOnly and not HourlyShopConfig.Exclude[skin.Id] then
				table.insert(out, offer("AbilitySkins", skin.Id, skin.Rarity, 0))
			end
		end
	end
	-- Walked off the PRICE table, which is the roster of abilities that are for sale at all -- there is
	-- no separate list, and a starter has no row here rather than a row worth zero.
	for id in AbilityShopConfig.Prices do
		local volts = AbilityShopConfig.priceOf(id)
		if volts > 0 and not HourlyShopConfig.Exclude[id] then
			table.insert(out, offer("Abilities", id, AbilityShopConfig.rarityOf(id), volts))
		end
	end
	return out
end

local function sprayPool(): { Offer }
	local out: { Offer } = {}
	for _, skin in KartShopConfig.Skins do
		-- PriceConfig, not KartShopConfig.priceOf -- that one answers for KARTS. A spray's price is
		-- stamped by tier into Volts.Paints, and asking the kart table for it returns nil for every
		-- spray, which reads as "none are for sale" rather than as a wrong lookup.
		local volts = PriceConfig.Volts.Paints[skin.Id] or 0
		if volts > 0 and not HourlyShopConfig.Exclude[skin.Id] then
			table.insert(out, offer("Paints", skin.Id, KartShopConfig.rarityOf(skin.Id), volts))
		end
	end
	return out
end

function HourlyShopConfig.poolFor(row: string): { Offer }
	local pool = if row == HourlyShopConfig.SPRAYS then sprayPool() else paidPool()
	-- Sorted, because both pools are gathered by walking DICTIONARIES and Luau does not promise their
	-- order. Every server has to draw the same shelf from the same seed, and an unsorted pool is the
	-- one way that quietly stops being true.
	table.sort(pool, function(a, b)
		if a.kind ~= b.kind then
			return a.kind < b.kind
		end
		return a.id < b.id
	end)
	return pool
end

function HourlyShopConfig.weightOf(entry: Offer): number
	return math.max(0, HourlyShopConfig.Weights[entry.rarity] or 1)
end

-- One row's worth, drawn without replacement. `rerolls` is how many times this player has paid to skip
-- ahead inside the current cycle, so it walks the same chain the clock would have reached on its own.
function HourlyShopConfig.shelfFor(row: string, cycle: number, rerolls: number?): { Offer }
	local pool = HourlyShopConfig.poolFor(row)
	local slots = math.min(HourlyShopConfig.Slots, #pool)
	if slots <= 0 then
		return {}
	end
	-- The row name is folded into the seed so the two rows never move in lockstep, and the reroll count
	-- steps the chain rather than reshuffling it.
	local rng = Random.new(HourlyShopConfig.Epoch + cycle * 7919 + (rerolls or 0) * 104729 + #row)
	local taken: { [string]: boolean } = {}
	local perRarity: { [string]: number } = {}
	local out: { Offer } = {}

	local function tryDraw(respectCaps: boolean): boolean
		local total = 0
		for _, entry in pool do
			if not taken[entry.id] then
				local cap = if respectCaps then HourlyShopConfig.MaxPerRarity[entry.rarity] else nil
				if not cap or (perRarity[entry.rarity] or 0) < cap then
					total += HourlyShopConfig.weightOf(entry)
				end
			end
		end
		if total <= 0 then
			return false
		end
		local roll = rng:NextNumber() * total
		local cumulative = 0
		for _, entry in pool do
			if not taken[entry.id] then
				local cap = if respectCaps then HourlyShopConfig.MaxPerRarity[entry.rarity] else nil
				if not cap or (perRarity[entry.rarity] or 0) < cap then
					cumulative += HourlyShopConfig.weightOf(entry)
					if roll <= cumulative then
						taken[entry.id] = true
						perRarity[entry.rarity] = (perRarity[entry.rarity] or 0) + 1
						table.insert(out, entry)
						return true
					end
				end
			end
		end
		return false
	end

	for _ = 1, slots do
		if not tryDraw(true) then
			tryDraw(false) -- caps are a preference; a hole in the row is worse than two Legendaries
		end
	end
	-- Rarest first, so the row reads as a ladder rather than as the order the rng happened to pick.
	table.sort(out, function(a, b)
		return RarityConfig.rank(a.rarity) > RarityConfig.rank(b.rarity)
	end)
	return out
end

-- Studio only: an hour-long shelf cannot be watched rotate, so nothing about the rotation is testable
-- without waiting one out. Set workspace.HourlyShopSeconds to something short (60) and the countdown,
-- the service's sleep and the draw chain all follow it. Ignored outside Studio.
function HourlyShopConfig.resetSeconds(): number
	if RunService:IsStudio() then
		local override = tonumber(workspace:GetAttribute("HourlyShopSeconds"))
		if override and override > 0 then
			return override
		end
	end
	return HourlyShopConfig.ResetSeconds
end

-- The cycle covering `now`, and the unix time it ends.
function HourlyShopConfig.cycleAt(now: number): (number, number)
	local period = HourlyShopConfig.resetSeconds()
	local cycle = math.floor(now / period)
	return cycle, (cycle + 1) * period
end

return HourlyShopConfig
