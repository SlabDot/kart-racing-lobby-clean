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

local Config = require(ReplicatedStorage:WaitForChild("Config"))
local Remotes = require(ReplicatedStorage:WaitForChild("Remotes"))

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
local CLIENT_FIELDS = {
	"slot", "gold", "level", "xp", "health",
	"shop", "shopLocked",
	"bench", "board", "itemBench",
	"phase", "stage", "round", "phaseEndsAt", "roundLabel", "roundKind",
}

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
	StateChanged:FireClient(player, sanitize(state))
end

return PlayerState
