--[[
	Vanguard — at 50% HP, one-shot shield refresh. Combat-start shield comes
	from BONUSES; this is the drop-below-threshold trigger.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatVfx  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))
local Shared     = require(script.Parent:WaitForChild("_Shared"))

local REFRESH_PCT = { 0.10, 0.15, 0.25 }

local function onDamageTaken(self, ctx)
	if self.dead then return end
	local f = Shared.Flags(self)
	if f.vanguardRefreshed then return end
	if self.maxHp <= 0 then return end
	if (self.hp / self.maxHp) > 0.50 then return end
	f.vanguardRefreshed = true
	local pct = REFRESH_PCT[ctx.tier] or 0.10
	self.shield = (self.shield or 0) + math.floor(self.maxHp * pct)
	self.shieldExpiresAt = math.huge
	CombatVfx.ShieldBubble(self)
end

for tier = 1, 3 do TraitHooks.Register("Vanguard", "onDamageTaken", tier, onDamageTaken) end

return {}
