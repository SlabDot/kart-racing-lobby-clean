--[[
	Eradicator — combat-start enemy armor / ward shred. Singleton (tier 1).
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))

-- Flat armor/MR shred at combat start (TFT scale — see docs/balance/combat-math.md).
local SHRED = 30

local function onCombatStart(self, ctx)
	if self.side ~= "player" then return end
	if ctx._eradicatorApplied then return end
	ctx._eradicatorApplied = true
	for _, c in ipairs(ctx.combatants) do
		if c.side ~= self.side and not c.dead then
			c.armorDebuff = (c.armorDebuff or 0) + SHRED
			c.ward = math.max(0, (c.ward or 0) - SHRED)
		end
	end
end

TraitHooks.Register("Eradicator", "onCombatStart", 1, onCombatStart)

return {}
