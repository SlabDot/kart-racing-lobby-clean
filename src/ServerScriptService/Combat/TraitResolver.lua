--[[
	TraitResolver — computes active trait bonuses from a player's board and
	applies them to the combatant list at the start of combat.

	Flow:
	  1. Count unique champion names per trait (bench doesn't count).
	  2. Determine which tier each trait is at (using Traits.TierFor).
	  3. Apply the bonuses for each active trait to the matching combatants.

	Bonuses are applied as flat stat additions directly to the combatant
	table — same fields makeCombatant produces. This runs once before the
	first tick, so the baseline stats already include trait bonuses.

	Adding a new trait bonus = one new entry in BONUSES below.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TraitBonuses = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("TraitBonuses"))
local Traits = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Traits"))

local TraitResolver = {}

-- ─── Bonus definitions ────────────────────────────────────────────────────
-- Each entry: [traitName] = { [tier] = fn(combatant, traitTier) }
-- The function mutates the combatant's stat fields directly.

local BONUSES = TraitBonuses.BONUSES

-- ─── Public ───────────────────────────────────────────────────────────────

-- Counts unique champion names per trait from the player's board, then
-- returns a table of { traitName → { tier, memberIds } }.
local function computeTraits(boardSlots)
	local traitCounts = {}   -- traitName → set of champion ids
	for _, slot in pairs(boardSlots) do
		if slot then
			local def = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions")).Get(slot.championId)
			if def and def.traits then
				for _, traitName in ipairs(def.traits) do
					local s = traitCounts[traitName] or {}
					s[slot.championId] = true
					traitCounts[traitName] = s
				end
			end
		end
	end

	local active = {}
	for traitName, idSet in pairs(traitCounts) do
		local count = 0
		for _ in pairs(idSet) do count = count + 1 end
		local tier, _ = Traits.TierFor(traitName, count)
		if tier and tier > 0 then
			active[traitName] = { tier = tier, count = count }
		end
	end
	return active
end

-- Apply all active trait bonuses to every player-side combatant.
-- Call this after buildCombatants, before the first tick.
-- `state` is the player state (optional) — used to read trait stacks that
-- persist across rounds, e.g. Factory New's per-round armory upgrades.
function TraitResolver.Apply(combatants, boardSlots, state)
	if not boardSlots then return end
	local active = computeTraits(boardSlots)

	-- Tag every player combatant with the set of active traits they're a
	-- *member* of (and their tier). TraitHooks reads this to dispatch procs.
	for _, c in ipairs(combatants) do
		if c.side == "player" and c.def and c.def.traits then
			c.activeTraits = c.activeTraits or {}
			for _, traitName in ipairs(c.def.traits) do
				local info = active[traitName]
				if info then
					c.activeTraits[traitName] = info.tier
				end
			end
		end
	end

	-- Count how many distinct traits are active (for Redeemer).
	local activeTraitCount = 0
	for _ in pairs(active) do
		activeTraitCount = activeTraitCount + 1
	end

	for traitName, info in pairs(active) do
		local bonusByTier = BONUSES[traitName]
		if not bonusByTier then continue end

		local fn
		if traitName == "Redeemer" then
			-- Redeemer: per OTHER active trait, all allies gain +3% AS and +4 flat armor.
			-- Capture the count of OTHER active traits (total minus Redeemer itself).
			local otherTraits = activeTraitCount - 1
			fn = function(c, _)
				c.as    = c.as * (1 + 0.03 * otherTraits)
				c.armor = (c.armor or 0) + 4 * otherTraits
			end
		else
			fn = bonusByTier[info.tier]
			if not fn then
				-- use highest available tier below active tier
				for t = info.tier, 1, -1 do
					if bonusByTier[t] then fn = bonusByTier[t]; break end
				end
			end
		end
		if not fn then continue end

		for _, c in ipairs(combatants) do
			if c.side == "player" then
				local isMember = c.def and c.def.traits and
					(function()
						for _, t in ipairs(c.def.traits) do
							if t == traitName then return true end
						end
						return false
					end)()
				fn(c, isMember)
			end
		end
	end

	-- Persistent stacks: traits that accumulate between rounds (Factory New).
	if state and state.factoryNewStacks and state.factoryNewStacks > 0 then
		local stacks = state.factoryNewStacks
		for _, c in ipairs(combatants) do
			if c.side == "player" and c.def and c.def.id == "graves" then
				c.ad = c.ad + stacks * 5
				c.critChance = math.min(1.0, (c.critChance or 0) + stacks * 0.02)
			end
		end
	end
end

return TraitResolver
