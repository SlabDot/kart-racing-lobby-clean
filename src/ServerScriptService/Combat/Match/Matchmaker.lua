--[[
	Matchmaker — chooses an opponent for each player on PvP rounds.

	Rules:
	  1. Never pair a player with the same opponent they faced last PvP round
	     (unless there's no one else alive).
	  2. Each player gets ONE opponent per round. Pairs are symmetric where
	     possible — if A→B then B→A — but the pairing falls back to "pick any
	     living player I didn't just fight" when an even pairing isn't
	     achievable (odd living count, or constraints clash).
	  3. Any player left unpaired (solo, or odd living count) is mapped to
	     the `Matchmaker.AI` sentinel. CombatService swaps the AI sentinel
	     for an AiOpponent.SnapshotFor(stage)-generated team — so playtesting
	     alone produces real-feeling PvP rounds, scaling with stage.

	Reset between game runs: `Matchmaker.Reset()` wipes the last-opponent
	history.
--]]

local Players = game:GetService("Players")
local ServerScriptService = game:GetService("ServerScriptService")

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))
local BotManager  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Bot"):WaitForChild("BotManager"))

local Matchmaker = {}

-- Sentinel placed in the pairings table when a player has no human
-- opponent — CombatService treats this as "spawn an AI team".
Matchmaker.AI = "AI"

local lastOpponent = {}  -- [userId] = userId

local function isAlive(participant)
	local state = PlayerState.Get(participant)
	return state and not state.eliminated and (state.health or 0) > 0
end

-- Living roster = connected players + active bots. Bots have UserId < 0, so
-- they slot into the pairings map identically.
local function livingPlayers()
	local out = {}
	for _, p in ipairs(Players:GetPlayers()) do
		if isAlive(p) then out[#out + 1] = p end
	end
	for _, b in ipairs(BotManager.All()) do
		if isAlive(b) then out[#out + 1] = b end
	end
	return out
end

-- Pick the next opponent for `player` from `pool`, avoiding lastOpponent if
-- possible. Returns nil if the pool is empty after filtering.
local function chooseFrom(player, pool)
	if #pool == 0 then return nil end
	local prev = lastOpponent[player.UserId]
	-- First pass: anyone who isn't the previous opponent.
	local candidates = {}
	for _, p in ipairs(pool) do
		if p ~= player and p.UserId ~= prev then
			candidates[#candidates + 1] = p
		end
	end
	if #candidates == 0 then
		-- Fall back to including the previous opponent if it's the only option.
		for _, p in ipairs(pool) do
			if p ~= player then candidates[#candidates + 1] = p end
		end
	end
	if #candidates == 0 then return nil end
	return candidates[math.random(#candidates)]
end

-- Build a full round of pairings. We do this all-at-once so symmetric pairs
-- are preferred (A→B, B→A); falling back to one-sided assignment only when
-- needed. Returns a map [userId] = opponentPlayer or nil for bye.
function Matchmaker.PairAll()
	local living = livingPlayers()
	local pairings = {}

	local pool = {}
	for _, p in ipairs(living) do pool[#pool + 1] = p end

	-- Greedy: repeatedly take one player + the best opponent from the pool,
	-- record the pair, remove both. With an odd count, the last player is
	-- left unpaired and gets an AI opponent below.
	while #pool >= 2 do
		local a = table.remove(pool, math.random(#pool))
		local b = chooseFrom(a, pool)
		if not b then break end
		-- Remove b from pool.
		for i, p in ipairs(pool) do
			if p == b then table.remove(pool, i); break end
		end
		pairings[a.UserId] = b
		pairings[b.UserId] = a
	end

	-- Anyone still in the pool didn't get paired (solo, or odd count) —
	-- they face an AI team. AI opponents don't go into lastOpponent since
	-- they have no UserId to track.
	for _, leftover in ipairs(pool) do
		pairings[leftover.UserId] = Matchmaker.AI
	end

	-- Record history for the no-rematch rule. Only human-vs-human pairs
	-- contribute; AI rounds don't lock you out of facing anyone next round.
	for uidA, oppB in pairs(pairings) do
		if oppB ~= Matchmaker.AI then
			lastOpponent[uidA] = oppB.UserId
		end
	end
	return pairings
end

-- Convenience accessor for a single player's pairing in the current round.
-- The PairAll-returned map is the source of truth; this is just a helper
-- for callers that already have the map.
function Matchmaker.PairFor(player, pairings)
	return pairings and pairings[player.UserId] or nil
end

function Matchmaker.Reset()
	lastOpponent = {}
end

return Matchmaker
