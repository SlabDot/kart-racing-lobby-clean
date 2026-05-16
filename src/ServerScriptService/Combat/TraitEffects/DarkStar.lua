--[[
	Dark Star — kill spawns a small magic AoE burst around the victim.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatVfx    = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))
local CombatHex    = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatHex"))
local CombatDamage = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatDamage"))

local BURST_DAMAGE = { 60, 90, 130, 180 }
local BURST_RADIUS = 1

local function onKill(self, ctx)
	if not ctx.victim or not ctx.combatants then return end
	local victim = ctx.victim
	local dmg = BURST_DAMAGE[ctx.tier] or 60
	CombatVfx.DarkStarPulse(victim)
	for _, e in ipairs(ctx.combatants) do
		if not e.dead and e.side ~= self.side and e ~= victim then
			if CombatHex.Distance(victim, e) <= BURST_RADIUS then
				CombatDamage.Apply(e, dmg, self, "magic")
			end
		end
	end
end

for tier = 1, 4 do TraitHooks.Register("Dark Star", "onKill", tier, onKill) end

return {}
