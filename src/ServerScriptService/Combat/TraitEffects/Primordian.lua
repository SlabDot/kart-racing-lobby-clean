--[[
	Primordian — chance on hit to spawn a Swarmling strike (extra true dmg).
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatVfx    = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))
local CombatDamage = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatDamage"))

local SWARM_CHANCE   = { 0.18, 0.30 }
local SWARM_DMG_FRAC = { 0.20, 0.35 }   -- of base attack damage

local function onAttackHit(self, ctx)
	if not ctx.target or ctx.target.dead then return end
	local p = SWARM_CHANCE[ctx.tier] or 0.18
	if math.random() >= p then return end
	local frac = SWARM_DMG_FRAC[ctx.tier] or 0.20
	local bonus = (self.ad or 0) * frac
	if bonus > 0 then
		CombatDamage.Apply(ctx.target, bonus, self, "true")
		CombatVfx.Beam(self, ctx.target, "true", 0.18)
	end
end

for tier = 1, 2 do TraitHooks.Register("Primordian", "onAttackHit", tier, onAttackHit) end

return {}
