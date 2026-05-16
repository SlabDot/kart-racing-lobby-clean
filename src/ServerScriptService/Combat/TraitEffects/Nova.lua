--[[
	N.O.V.A. — 6s into combat, a one-shot team-wide AS surge (3s). BONUSES
	gives flat AS at combat start; this is the *pulse* on top.

	If a NovaStriker has been chosen (see Round/NovaStrikerService), that
	champion also unleashes a damage burst on the closest enemy when the
	surge fires.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks       = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatStats      = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatStats"))
local CombatVfx        = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))
local CombatTargeting  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatTargeting"))
local CombatDamage     = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatDamage"))
local Shared           = require(script.Parent:WaitForChild("_Shared"))

local SURGE_AT    = 6
local SURGE_DUR   = 3
local SURGE_BONUS = { 0.30, 0.50 }

local function onCombatStart(self, _ctx)
	Shared.Flags(self).novaStartT = CombatStats.Now()
end

local function onTick(self, ctx)
	if self.dead then return end
	local f = Shared.Flags(self)
	if f.novaSurgeFired then return end
	if not f.novaStartT then return end
	if CombatStats.Now() - f.novaStartT < SURGE_AT then return end
	f.novaSurgeFired = true
	local bonus = SURGE_BONUS[ctx.tier] or 0.30
	for _, c in ipairs(ctx.combatants) do
		if c.side == self.side and not c.dead then
			c.buffs = c.buffs or {}
			table.insert(c.buffs, {
				stat = "as",
				multiplier = 1 + bonus,
				expiresAt = CombatStats.Now() + SURGE_DUR,
			})
			CombatVfx.CastCharge(c, "magic")
			if c.isNovaStriker then
				local target = CombatTargeting.ClosestEnemy(ctx.combatants, c)
				if target then
					CombatDamage.Apply(target, (c.ad or 0) * 3, c, "magic")
					CombatVfx.Beam(c, target, "spell", 0.6)
				end
			end
		end
	end
end

for tier = 1, 2 do
	TraitHooks.Register("N.O.V.A.", "onCombatStart", tier, onCombatStart)
	TraitHooks.Register("N.O.V.A.", "onTick", tier, onTick)
end

return {}
