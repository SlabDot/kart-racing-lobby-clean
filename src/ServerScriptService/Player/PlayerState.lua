--[[
	Per-player game state (server-authoritative).

	Holds gold, level, xp, health, shop, bench, board. State is mutated by
	services (ShopService, BoardService…); after mutation, call
	PlayerState.PushSnapshot(player) to replicate to the client.

	Snapshots are small enough that full re-send on every change is fine; we
	can switch to diffs later if it becomes a bottleneck.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))
local Remotes = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))
local Schema = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Schemas"):WaitForChild("Schema"))

local PlayerState = {}

local states = {}   -- player -> state
local StateChanged = Remotes.Get("StateChanged")

function PlayerState.Create(player, slotIndex)
	local state = {
		slot     = slotIndex,
		gold     = Config.Economy.StartingGold,
		level    = Config.Economy.StartingLevel,
		xp       = 0,
		health   = Config.Economy.StartingHealth,
		streak   = 0,
		shop     = {},       -- [1..ShopSize] = championId | false (bought/empty)
		shopLocked = false,
		bench    = {},       -- [1..BenchSize] = { uid, championId, star, items } | nil
		board    = {},       -- [hexKey "c,r"] = { uid, championId, star, items } | nil
		itemBench = {},      -- [1..Items.BenchSize] = itemId | nil  (unequipped items)
		patron   = nil,      -- godId chosen at the start-of-match patron ceremony
		godAffinity = {},    -- [godId] = number of offers picked from that god
		activeBoon  = nil,   -- godId of the awakened boon (set at stage 5 if any god was picked >=2)
		interestCapPerm = 0, -- permanent interest cap bonus (Ekko's boon)
		matchDamageDealt = 0, -- running total of damage dealt by this player's units this match (fed by CombatStats)
		-- Trait-effect bookkeeping (server-side only; not replicated).
		lossStreak       = 0,   -- consecutive PvP losses; resets on win. Anima/Timebreaker read this.
		freeRerolls      = 0,   -- bank of free shop refreshes. Spent before gold.
		factoryNewStacks = 0,   -- Graves's accumulated armory upgrades. Per round, +1 if Factory New active.
		oracleNextRound  = 0,   -- round number at which Oracle's next gift will fire.
		-- One-shot trait pickers (Gun Goddess / Arbiter / N.O.V.A. Striker).
		-- Offered flags guard against re-firing once the picker has popped;
		-- the chosen-value field carries the player's pick into combat-start.
		gunGoddessOffered   = false,
		gunGoddessMode      = nil,   -- "conduit" | "challenger" | "replicator"
		arbiterOffered      = false,
		arbiterLaw          = nil,   -- "crit_mana" | "kill_as" | "low_hp_immune"
		novaStrikerOffered  = false,
		novaStriker         = nil,   -- championId string
	}
	states[player] = state
	return state
end

function PlayerState.Get(player)
	return states[player]
end

function PlayerState.Destroy(player)
	states[player] = nil
end

-- Fields the client reads. Everything else (lastResult, streak, eliminated,
-- bookkeeping) stays server-side. Filtering keeps the StateChanged payload
-- small AND avoids leaking server-only data into the client realm.
--
-- This list is the source of truth for the wire payload; `Schema.lua` is
-- the human-readable description that documents WHY each field exists.
-- A boot-time assertion below verifies the two don't drift.
local CLIENT_FIELDS = {
	"slot", "gold", "level", "xp", "health",
	"streak", "lastResult",
	"shop", "shopLocked",
	"bench", "board", "itemBench",
	"patron", "godAffinity", "activeBoon",
	"phase", "stage", "round", "phaseEndsAt", "roundLabel", "roundKind", "stageName",
}

-- Schema drift check — fails loudly if a field is added to either list
-- without updating the other. Cheap; runs once at module load.
do
	local ok, err = Schema.AssertClientFieldsMatch(CLIENT_FIELDS)
	if not ok then
		warn("[PlayerState] " .. err)
	end
end

-- Shrink a slot to the fields the client actually needs. Drops the
-- per-slot `location` reference (the hex key / bench index is implicit
-- in where the slot sits) and the `uid` which is server bookkeeping.
local function sanitizeSlot(slot)
	if not slot then return slot end
	return {
		championId = slot.championId,
		star       = slot.star,
		items      = slot.items,
	}
end

local function sanitize(state)
	local out = {}
	for _, key in ipairs(CLIENT_FIELDS) do
		out[key] = state[key]
	end
	-- Deep-trim board + bench slots so we don't ship uid / location.
	if state.board then
		local trimmed = {}
		for k, slot in pairs(state.board) do trimmed[k] = sanitizeSlot(slot) end
		out.board = trimmed
	end
	if state.bench then
		local trimmed = {}
		for i, slot in pairs(state.bench) do trimmed[i] = sanitizeSlot(slot) end
		out.bench = trimmed
	end
	return out
end

function PlayerState.PushSnapshot(player)
	local state = states[player]
	if not state then return end
	if type(player) == "table" and player.IsBot then return end
	StateChanged:FireClient(player, sanitize(state))
end

return PlayerState
