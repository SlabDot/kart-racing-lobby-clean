--[[
	Challenger — on-kill: temporary AS stack + snap to nearest enemy.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks       = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatStats      = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatStats"))
local CombatTargeting  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatTargeting"))

local AS_PER_TIER = { 0.20, 0.30, 0.40, 0.50 }
local AS_DUR = 4

local function onKill(self, ctx)
	if self.dead then return end
	local bonus = AS_PER_TIER[ctx.tier] or 0.20
	self.buffs = self.buffs or {}
	table.insert(self.buffs, {
		stat = "as",
		multiplier = 1 + bonus,
		expiresAt = CombatStats.Now() + AS_DUR,
	})
	local nextTarget = CombatTargeting.ClosestEnemy(ctx.combatants, self)
	if nextTarget then self.target = nextTarget end
end

for tier = 1, 4 do TraitHooks.Register("Challenger", "onKill", tier, onKill) end

return {}
