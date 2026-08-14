--!strict
--@title: HourlyShopConfig
--[[@description:
	The shop's HOURLY shelf: two rows of five -- SKINS on top (kart model + ability), sprays below --
	and when they turn over. Knobs at the top, the clock maths at the bottom.

	Cosmetics only. Karts and abilities have their own rotating shelves (KartStockConfig,
	StockShopConfig); this one sells what you put ON them.

	Read by Services/Economy/HourlyShopService (server, publishes it and honours the buys) and
	Controllers/Lobby/Panels/ShopHourly (client, paints the cards + countdown).

	Clock-derived like KartStockConfig and StockShopConfig -- a shelf is a pure function of the cycle,
	so nothing about it is stored.

	But it is PER PLAYER, which those are not, and in three ways. The draw leans toward skins for
	abilities and karts the player has already unlocked (the service passes that in as a weight, since
	this file has no business reading a profile). Every spray is sold for ONE of their own karts. And a
	player can pay to skip ahead:
	`RerollCost` Volts buys the NEXT shelf early, for that player only, which makes the draw a
	function of (cycle, reroll count) rather than of the cycle alone. That count is the only thing
	about this shelf that is ever stored, and it is dropped when the cycle rolls over -- so a player
	who pays is running ahead inside the hour, not building a permanent private catalogue.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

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

-- The TOP row is SKINS -- kart model skins and ability skins competing for the same five slots.
-- Deliberately mixed: two kinds each getting a guaranteed slot would make the row a fixed template,
-- and the point of a rotating shelf is that you don't know what is on it.
--
-- Skins ONLY. The karts and abilities themselves are not shelved here: they are the things a skin is
-- worn ON, they already have their own rotating shelves (KartStockConfig, StockShopConfig), and a kart
-- appearing beside a skin for it reads as the same item at two prices.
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

-- WHO EACH CARD IS FOR. The shelf is weighted three ways, and the gap between them is deliberate.
--
-- The card worth showing is one you can USE but do not HAVE: a Paraglider when you own BalloonBoost.
-- That is the whole shelf, so it gets the weight.
--
-- A skin for something you cannot use yet is worth a slot occasionally -- seeing one is half the
-- reason to want the ability it belongs to -- but it is a poster, not an offer.
--
-- A skin you ALREADY OWN is worth almost nothing: the card can only read OWNED, and a slot spent on it
-- is a slot that sold nothing. Not zero, because a shelf that could never show one would quietly
-- shrink to nothing for a player who has bought most of them.
HourlyShopConfig.OwnedParentBoost = 40
HourlyShopConfig.UnownedParentShare = 1
HourlyShopConfig.AlreadyOwnedShare = 0.05

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. HOW A SKIN IS SOLD (both flip back to false for the old behaviour)
-- ─────────────────────────────────────────────────────────────────────────────

-- A skin is only buyable once you own the thing it goes ON. Off, the garage sells a Paraglider to
-- someone with no BalloonBoost -- a purchase that shows up nowhere until they happen to unlock the
-- ability, which reads as a broken buy rather than as a keepsake.
HourlyShopConfig.RequireParentOwned = true

-- ...and only while the hourly shelf is actually carrying it. This is what makes the rotation mean
-- something: off, every skin is permanently on sale from the garage and the shelf is decoration.
--
-- Both are separate switches because they fail differently. The first is about whether the item makes
-- sense to own; the second is about whether it is for sale today.
HourlyShopConfig.RequireOnShelf = true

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

-- What a skin goes ON, and the kind that owns it -- the ability behind an ability skin, the kart behind
-- a model skin. Returned as a pair so the caller can ask the right owned-list without knowing how each
-- id is shaped. A spray has no parent: it fits any kart, which is why the shop picks one for it.
function HourlyShopConfig.parentOf(entry: Offer): (string?, string?)
	if entry.kind == "AbilitySkins" then
		local _, abilityId = AbilitySkinConfig.findSkin(entry.id)
		return "Abilities", abilityId
	elseif entry.kind == "ModelSkins" then
		local _, kartId = KartSkinConfig.findSkin(entry.id)
		return "Karts", kartId
	end
	return nil, nil
end

-- One row's worth, drawn without replacement. `rerolls` is how many times this player has paid to skip
-- ahead inside the current cycle, so it walks the same chain the clock would have reached on its own.
--
-- `weightFor` lets the caller bend the draw toward one player -- the service passes ownership in that
-- way, so the shelf leans on skins for things they already have. Kept as a HOOK rather than a player
-- argument: this file has no business reading a profile, and the draw stays a pure function of its
-- inputs, which is what makes it testable and what keeps two servers agreeing when nothing is passed.
function HourlyShopConfig.shelfFor(
	row: string,
	cycle: number,
	rerolls: number?,
	weightFor: ((Offer) -> number)?
): { Offer }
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
	local weigh = weightFor or HourlyShopConfig.weightOf

	local function tryDraw(respectCaps: boolean): boolean
		local total = 0
		for _, entry in pool do
			if not taken[entry.id] then
				local cap = if respectCaps then HourlyShopConfig.MaxPerRarity[entry.rarity] else nil
				if not cap or (perRarity[entry.rarity] or 0) < cap then
					total += weigh(entry)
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
					cumulative += weigh(entry)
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
	--
	-- The comparator MUST be a total order, and rank alone is not one: table.sort is unstable, so five
	-- sprays that share a rarity can come out in a different order every call. This function is run
	-- once to send the shelf and AGAIN to answer the buy -- the client says "slot 5" meaning the card
	-- it was shown, and an unstable sort made slot 5 a different offer on the second run. That is what
	-- "the card says Studs but the server refused Fabricator" was. Ties break on odds, then on id, so
	-- two runs of the same seed lay out identically.
	table.sort(out, function(a, b)
		local ra, rb = RarityConfig.rank(a.rarity), RarityConfig.rank(b.rarity)
		if ra ~= rb then
			return ra > rb
		end
		if a.volts ~= b.volts then
			return a.volts > b.volts
		end
		return a.id < b.id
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
