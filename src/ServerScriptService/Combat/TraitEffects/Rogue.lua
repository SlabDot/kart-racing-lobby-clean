--[[
	Rogue — first time crossing 40% HP, brief CC-immunity + AS spike + shield.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatStats = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatStats"))
local CombatVfx   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))
local Shared      = require(script.Parent:WaitForChild("_Shared"))

local SPIKE_DUR = 2

local function onDamageTaken(self, _ctx)
	if self.dead then return end
	local f = Shared.Flags(self)
	if f.rogueSlipped then return end
	if self.maxHp <= 0 then return end
	if (self.hp / self.maxHp) > 0.40 then return end
	f.rogueSlipped = true
	-- "Slip into shadows": brief CC immunity + AS spike + small redirect shield.
	self.ccImmune = true
	self.buffs = self.buffs or {}
	table.insert(self.buffs, {
		stat = "as",
		multiplier = 1.5,
		expiresAt = CombatStats.Now() + SPIKE_DUR,
	})
	self.shield = (self.shield or 0) + math.floor(self.maxHp * 0.10)
	self.shieldExpiresAt = CombatStats.Now() + SPIKE_DUR
	CombatVfx.PsionicRing(self)
end

for tier = 1, 4 do TraitHooks.Register("Rogue", "onDamageTaken", tier, onDamageTaken) end

return {}
