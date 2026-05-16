--[[
	RoundTraitEffects — planning-phase / between-rounds trait procs.

	Combat-only procs live in ServerScriptService/Combat/TraitEffects.lua via
	TraitHooks. *This* module is for trait effects that happen outside combat:
	rewards on win/loss, per-round accumulators, gold/XP gifts.

	The handlers are dispatched by inspecting the player's BOARD, computing
	which traits are active at which tier (same logic the UI uses), and
	calling each trait's handler with (player, state, tier, eco).

	Hook surfaces:
	  ApplyOnWin(player, state)    — fires when state.lastResult == "win"
	  ApplyOnLoss(player, state)   — fires when state.lastResult == "loss"
	  ApplyPerRound(player, state) — fires at the same point as the Boon hook
	                                  (RoundManager.awardIncome, line ~412)
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Traits    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Traits"))

local RoundTraitEffects = {}

-- ─── Compute active traits from the board (mirrors UI logic) ──────────────

local function activeTraits(board)
	if type(board) ~= "table" then return {} end
	local counts, seen = {}, {}
	for _, slot in pairs(board) do
		if type(slot) == "table" and slot.championId and not seen[slot.championId] then
			seen[slot.championId] = true
			local champ = Champions.Get(slot.championId)
			if champ and champ.traits then
				for _, t in ipairs(champ.traits) do
					counts[t] = (counts[t] or 0) + 1
				end
			end
		end
	end
	local active = {}
	for name, count in pairs(counts) do
		local tier = Traits.TierFor(name, count)
		if tier and tier > 0 then active[name] = tier end
	end
	return active
end

-- ─── Handler registry ─────────────────────────────────────────────────────
-- HANDLERS[trait][event][tier] = fn(player, state, tier)
--   event = "onWin" | "onLoss" | "perRound"

local HANDLERS = {}

local function register(trait, event, tier, fn)
	local byTrait = HANDLERS[trait]
	if not byTrait then byTrait = {}; HANDLERS[trait] = byTrait end
	local byEvent = byTrait[event]
	if not byEvent then byEvent = {}; byTrait[event] = byEvent end
	byEvent[tier] = fn
end

local function lookup(trait, event, tier)
	local byTrait = HANDLERS[trait];     if not byTrait then return nil end
	local byEvent = byTrait[event];      if not byEvent then return nil end
	for t = tier, 1, -1 do
		if byEvent[t] then return byEvent[t] end
	end
	return nil
end

-- ─── TIMEBREAKER ──────────────────────────────────────────────────────────
-- Loss → free rerolls; Win → XP banked into the Temporal Core.

local TIMEBREAKER_REROLLS_PER_TIER = { 2, 3, 4 }
local TIMEBREAKER_XP_PER_TIER      = { 2, 3, 4 }

for tier = 1, 3 do
	register("Timebreaker", "onLoss", tier, function(_, state)
		state.freeRerolls = (state.freeRerolls or 0)
			+ TIMEBREAKER_REROLLS_PER_TIER[tier]
	end)
	register("Timebreaker", "onWin", tier, function(_, state)
		state.xp = (state.xp or 0) + TIMEBREAKER_XP_PER_TIER[tier]
	end)
end

-- ─── ANIMA ────────────────────────────────────────────────────────────────
-- Loss → gain "Tech" (modeled as gold), scales with consecutive losses.

local ANIMA_BASE_GOLD_PER_TIER   = { 2, 4 }
local ANIMA_STREAK_GOLD_PER_TIER = { 1, 2 }

for tier = 1, 2 do
	register("Anima", "onLoss", tier, function(_, state)
		local streak = state.lossStreak or 0
		local gold = ANIMA_BASE_GOLD_PER_TIER[tier]
			+ ANIMA_STREAK_GOLD_PER_TIER[tier] * math.max(0, streak - 1)
		state.gold = (state.gold or 0) + gold
	end)
end

-- ─── FACTORY NEW ──────────────────────────────────────────────────────────
-- Each round, Graves picks up a permanent armory upgrade. Stacks read by
-- TraitResolver during combat (see TraitResolver.applyFactoryNewStacks).

register("Factory New", "perRound", 1, function(_, state)
	state.factoryNewStacks = (state.factoryNewStacks or 0) + 1
end)

-- ─── ORACLE ───────────────────────────────────────────────────────────────
-- Tahm Kench grants a reward every 3 rounds. We use state.oracleNextRound
-- to track when the next gift is due (round counter ticks server-side).

local ORACLE_INTERVAL = 3
local ORACLE_GIFT_GOLD = 8

register("Oracle", "perRound", 1, function(_, state)
	state.oracleNextRound = state.oracleNextRound or 0
	-- We don't have a stable "current round number" in this hook — instead
	-- we tick a counter on the player state. Every Nth call, fire.
	state.oracleNextRound = state.oracleNextRound + 1
	if state.oracleNextRound >= ORACLE_INTERVAL then
		state.oracleNextRound = 0
		state.gold = (state.gold or 0) + ORACLE_GIFT_GOLD
	end
end)

-- ─── MEEPLE ───────────────────────────────────────────────────────────────
-- Approximation of the "cloning slot": at high tiers, a small gold gift
-- each round in lieu of the cloning UI.

register("Meeple", "perRound", 3, function(_, state)
	state.gold = (state.gold or 0) + 2
end)
register("Meeple", "perRound", 4, function(_, state)
	state.gold = (state.gold or 0) + 4
end)

-- ─── Public dispatch ──────────────────────────────────────────────────────

local function applyEvent(player, state, event)
	if not state or state.eliminated then return end
	local active = activeTraits(state.board)
	for trait, tier in pairs(active) do
		local fn = lookup(trait, event, tier)
		if fn then fn(player, state, tier) end
	end
end

function RoundTraitEffects.ApplyOnWin(player, state)
	applyEvent(player, state, "onWin")
end

function RoundTraitEffects.ApplyOnLoss(player, state)
	applyEvent(player, state, "onLoss")
end

function RoundTraitEffects.ApplyPerRound(player, state)
	applyEvent(player, state, "perRound")
end

return RoundTraitEffects
