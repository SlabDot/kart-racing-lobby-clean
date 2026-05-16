--[[
	Doomer — combat-start mark on enemies. Mark consumption (which boosts the
	strongest Vex on the player team) is handled inline in CombatDamage,
	because it fires on the target's damage event, not the carrier's.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatVfx  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))

local function onCombatStart(self, ctx)
	if self.side ~= "player" then return end
	if ctx._doomerApplied then return end
	ctx._doomerApplied = true
	-- Find the strongest Vex on this side (highest AD * star). Enemies'
	-- doomMarker pointer is read by CombatDamage to apply the consumption.
	local strongestVex, bestScore = self, (self.ad or 0) * (self.star or 1)
	for _, c in ipairs(ctx.combatants) do
		if c.side == self.side and c.def and c.def.id == "vex" and not c.dead then
			local score = (c.ad or 0) * (c.star or 1)
			if score > bestScore then strongestVex, bestScore = c, score end
		end
	end
	for _, enemy in ipairs(ctx.combatants) do
		if enemy.side ~= self.side and not enemy.dead then
			enemy.doomMark = true
			enemy.doomMarker = strongestVex
			CombatVfx.DoomCrown(enemy)
		end
	end
end

TraitHooks.Register("Doomer", "onCombatStart", 1, onCombatStart)

return {}
