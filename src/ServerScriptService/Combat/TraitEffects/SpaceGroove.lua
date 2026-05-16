--[[
	Space Groove — per-second stacking AS and AD while in combat.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local Shared     = require(script.Parent:WaitForChild("_Shared"))

local AS_STACK_PER_TIER = { 0.02, 0.03, 0.04, 0.05, 0.06 }
local AD_STACK_PER_TIER = {   2,    3,    4,    5,    7 }
local MAX_STACKS = 30

local function onTick(self, ctx)
	if self.dead then return end
	local f = Shared.Flags(self)
	f.grooveAccum = (f.grooveAccum or 0) + ctx.dt
	if f.grooveAccum < 1 then return end
	f.grooveAccum = f.grooveAccum - 1
	f.grooveStacks = (f.grooveStacks or 0) + 1
	if f.grooveStacks > MAX_STACKS then
		f.grooveStacks = MAX_STACKS
		return
	end
	local asStack = AS_STACK_PER_TIER[ctx.tier] or 0.02
	local adStack = AD_STACK_PER_TIER[ctx.tier] or 2
	self.as = self.as * (1 + asStack)
	self.ad = self.ad + adStack
end

for tier = 1, 5 do TraitHooks.Register("Space Groove", "onTick", tier, onTick) end

return {}
