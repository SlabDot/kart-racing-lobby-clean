--[[
	CombatTargeting — picks a combatant from the list for a given targeting
	mode.

	  ClosestEnemy(list, c)                       — nearest by hex distance
	  Extreme(list, c, sameSide, lowest, byHpFr)  — min/max HP-or-fraction
	  Resolve(mode, caster, list)                 — dispatch on string keys

	Supported `mode` keys: "self", "current_target", "nearest_enemy",
	"lowest_hp_enemy", "highest_hp_enemy", "lowest_hp_ally". Unknown values
	fall back to caster.target.

	Extracted from CombatSim. No state of its own.
--]]

local ServerScriptService = game:GetService("ServerScriptService")
local CombatHex = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatHex"))

local CombatTargeting = {}

function CombatTargeting.ClosestEnemy(combatants, c)
	local best, bestDist
	for _, other in ipairs(combatants) do
		if not other.dead and other.side ~= c.side then
			local d = CombatHex.Distance(c, other)
			if not bestDist or d < bestDist then best, bestDist = other, d end
		end
	end
	return best
end

function CombatTargeting.Extreme(combatants, c, sameSide, pickLowest, byHpFraction)
	local best, bestKey
	for _, other in ipairs(combatants) do
		local match = sameSide and (other.side == c.side) or (other.side ~= c.side)
		if not other.dead and match then
			local key = byHpFraction and (other.hp / other.maxHp) or other.hp
			if not bestKey or (pickLowest and key < bestKey) or (not pickLowest and key > bestKey) then
				best, bestKey = other, key
			end
		end
	end
	return best
end

function CombatTargeting.Resolve(targeting, caster, combatants)
	targeting = targeting or "current_target"
	if targeting == "self" then return caster end
	if targeting == "current_target" then
		if caster.target and not caster.target.dead then return caster.target end
		return CombatTargeting.ClosestEnemy(combatants, caster)
	end
	if targeting == "nearest_enemy"   then return CombatTargeting.ClosestEnemy(combatants, caster) end
	if targeting == "lowest_hp_enemy" then return CombatTargeting.Extreme(combatants, caster, false, true,  false) end
	if targeting == "highest_hp_enemy"then return CombatTargeting.Extreme(combatants, caster, false, false, false) end
	if targeting == "lowest_hp_ally"  then return CombatTargeting.Extreme(combatants, caster, true,  true,  true)  end
	return caster.target
end

return CombatTargeting
