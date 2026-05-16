--[[
	Marauder — overheal converts to shield (capped at 30% maxHp).
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))

local SHIELD_CAP_PCT = 0.30

local function onDamageDealt(self, ctx)
	if not self.lifesteal or self.lifesteal <= 0 then return end
	if not ctx.amount or ctx.amount <= 0 then return end
	local healWasted = self.lifesteal * ctx.amount
	local hpRoom = self.maxHp - self.hp
	if healWasted <= hpRoom then return end
	local overflow = healWasted - math.max(0, hpRoom)
	local cap = self.maxHp * SHIELD_CAP_PCT
	local current = self.shield or 0
	if current >= cap then return end
	self.shield = math.min(cap, current + overflow)
	self.shieldExpiresAt = math.huge
end

for tier = 1, 3 do TraitHooks.Register("Marauder", "onDamageDealt", tier, onDamageDealt) end

return {}
