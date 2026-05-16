--[[
	NovaStrikerService — when the N.O.V.A. trait first reaches tier 2 on a
	player's board (>= 5 distinct N.O.V.A. units), this service offers the
	player a one-time pick: choose one of their N.O.V.A. units to become
	the "Striker". The picked unit gets an extra burst of damage to the
	closest enemy during the N.O.V.A. power-surge proc (see
	`TraitEffects.lua` → novaOnTick handler), via the `c.isNovaStriker`
	flag planted in `ApplyAtCombatStart`.

	The picker UI piggybacks on `SpaceGodPicker` via a new offer mode
	("novaStriker") — payload shape mirrors SpaceGodOffer (phase / choices).

	Self-contained: holds its own state on the player's PlayerState table
	(`novaStrikerOffered`, `novaStriker`). Bots auto-pick choice 1.
--]]

local Players             = game:GetService("Players")
local ReplicatedStorage   = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Remotes   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Remotes"))

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))

-- BotManager is optional from this service's perspective — if the host
-- repo restructures or removes it, skip the bot auto-pick gracefully.
local BotManager
do
	local serverPlayer = ServerScriptService:FindFirstChild("Player")
	local botMod = serverPlayer and serverPlayer:FindFirstChild("BotManager")
	if botMod then
		local ok, mod = pcall(require, botMod)
		if ok then BotManager = mod end
	end
end

local NOVA_TRAIT = "N.O.V.A."
local TIER2_THRESHOLD = 5

local NovaStrikerService = {}

-- ─── Remote bootstrap ──────────────────────────────────────────────────
-- The base `Remotes.lua` doesn't list our two new remotes, so create them
-- lazily here before the first Get(). Idempotent — re-running is a no-op.

local function ensureRemote(name)
	local folder = ReplicatedStorage:WaitForChild("Remotes", 10)
	if not folder then return nil end
	local ev = folder:FindFirstChild(name)
	if not ev then
		ev = Instance.new("RemoteEvent")
		ev.Name = name
		ev.Parent = folder
	end
	return ev
end

ensureRemote("NovaStrikerOffer")
ensureRemote("NovaStrikerPick")

local NovaStrikerOffer = Remotes.Get("NovaStrikerOffer")

-- ─── Helpers ───────────────────────────────────────────────────────────

local function hasTrait(def, trait)
	if not def or not def.traits then return false end
	for _, t in ipairs(def.traits) do
		if t == trait then return true end
	end
	return false
end

-- Walks the player's board and returns one entry per *distinct* N.O.V.A.
-- champion id, keeping the strongest copy (by star). Sorted by
-- `star * cost` descending so the highest-impact candidates surface first.
local function collectNovaCandidates(state)
	if not state or not state.board then return {} end

	local bestByCost = {} -- [id] = { def = def, star = star }
	for _, slot in pairs(state.board) do
		if slot and slot.championId then
			local def = Champions.Get(slot.championId)
			if def and hasTrait(def, NOVA_TRAIT) then
				local star = slot.star or 1
				local existing = bestByCost[def.id]
				if not existing or star > existing.star then
					bestByCost[def.id] = { def = def, star = star }
				end
			end
		end
	end

	local list = {}
	for _, entry in pairs(bestByCost) do
		table.insert(list, entry)
	end
	table.sort(list, function(a, b)
		local av = (a.star or 1) * (a.def.cost or 1)
		local bv = (b.star or 1) * (b.def.cost or 1)
		if av == bv then
			return (a.def.name or "") < (b.def.name or "")
		end
		return av > bv
	end)
	return list
end

-- ─── Public API ────────────────────────────────────────────────────────

-- Returns true iff this call actually fired an offer to the player.
function NovaStrikerService.CheckAndOffer(player, state)
	if not player or not state then return false end
	if state.eliminated then return false end
	if state.novaStrikerOffered then return false end

	local candidates = collectNovaCandidates(state)
	if #candidates < TIER2_THRESHOLD then return false end

	-- Mark before any FireClient so a re-entrant board-change tick can't
	-- double-fire the offer.
	state.novaStrikerOffered = true

	local choices = {}
	for i = 1, math.min(3, #candidates) do
		local def = candidates[i].def
		table.insert(choices, {
			id   = def.id,
			name = def.name,
			desc = "Make " .. def.name .. " your Striker. During the N.O.V.A. surge they unleash a devastating strike on the closest enemy.",
		})
	end
	-- Pad if somehow fewer than 3 distinct N.O.V.A. champs exist (shouldn't
	-- happen at threshold 5, but defensive).
	if #choices < 3 and #candidates > 0 then
		while #choices < 3 do
			local def = candidates[#candidates].def
			table.insert(choices, {
				id   = def.id,
				name = def.name,
				desc = "Make " .. def.name .. " your Striker. During the N.O.V.A. surge they unleash a devastating strike on the closest enemy.",
			})
		end
	end

	local payload = {
		phase   = "open",
		mode    = "novaStriker",
		choices = choices,
	}
	NovaStrikerOffer:FireClient(player, payload)

	-- Bots never see the UI, so auto-pick on their behalf so the trait's
	-- striker effect still fires for them.
	if BotManager and BotManager.IsBot and BotManager.IsBot(player) then
		NovaStrikerService.OnPick(player, 1)
	end

	return true
end

-- Records the picked striker on the player's state. choiceIndex is 1..3
-- and refers to the order the choices were sent in CheckAndOffer.
function NovaStrikerService.OnPick(player, choiceIndex)
	if not player then return end
	local state = PlayerState.Get(player)
	if not state then return end
	if state.novaStriker then return end -- already chosen, ignore

	-- Re-derive the same ordered list the client saw. We don't trust the
	-- client to ship the champion id back; we only accept an index into
	-- our authoritative re-derivation.
	local candidates = collectNovaCandidates(state)
	if #candidates == 0 then return end

	local idx = tonumber(choiceIndex) or 1
	if idx < 1 then idx = 1 end
	if idx > #candidates then idx = #candidates end
	if idx > 3 then idx = 3 end

	state.novaStriker = candidates[idx].def.id
end

-- Convenience reader for outside modules (e.g. TraitEffects.novaOnTick).
function NovaStrikerService.GetStrikerId(state)
	if not state then return nil end
	return state.novaStriker
end

-- Called by the combat-start hook (Main / RoundManager) once combatants
-- have been built. Tags the matching player-side combatant so the trait
-- handler can dispatch the bonus strike.
function NovaStrikerService.ApplyAtCombatStart(player, state, combatants)
	if not state or not combatants then return end
	local strikerId = state.novaStriker
	if not strikerId then return end

	for _, c in ipairs(combatants) do
		if c and c.team == "player" and c.def and c.def.id == strikerId then
			c.isNovaStriker = true
		end
	end
end

return NovaStrikerService
