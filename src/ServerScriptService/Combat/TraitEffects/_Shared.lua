--[[
	TraitEffects/_Shared — small helpers used by multiple trait modules.

	Kept private to the TraitEffects folder. Anything reused across the
	combat sim more broadly should live in CombatHex / CombatStats / etc.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local CombatHex = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatHex"))

local Shared = {}

-- Per-combatant scratchpad. Avoids polluting the top-level combatant table
-- with one field per trait — handlers store transient state under
-- c._traitFlags keyed by their own conventions.
function Shared.Flags(c)
	c._traitFlags = c._traitFlags or {}
	return c._traitFlags
end

-- Returns col, row for the first un-occupied neighbor hex of `c`, or nil
-- if every neighbor is taken. Used by Shepherd / Bulwark to anchor a
-- summon next to a carrier.
function Shared.FindFreeNeighborHex(combatants, c)
	local occupied = {}
	for _, other in ipairs(combatants) do
		if not other.dead then occupied[other.col .. "," .. other.row] = true end
	end
	for _, n in ipairs(CombatHex.Neighbors(c.col, c.row)) do
		local key = n[1] .. "," .. n[2]
		if not occupied[key] then return n[1], n[2] end
	end
	return nil
end

return Shared
