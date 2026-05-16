--[[
	Mecha — "Ultimate Form" transform on first cast.

	The flat stat bonus that every Mecha unit gets at combat start is handled
	by TraitResolver.BONUSES. This module adds the on-cast transformation:
	the first time a Mecha unit casts in a combat, it permanently upgrades
	for the rest of the round — bigger model, ForceField flash, shield pulse,
	and a stat spike on top of the trait-tier bonus.

	Trigger:    onCastStart, once per combatant per combat.
	Tiers:      1 (3 units), 2 (4 units), 3 (6 units).
	Effect:     +50% maxHp, +50% AD baseline; tier 2 adds +15% AS,
	            tier 3 adds +25% AS and +0.10 armorPen.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatVfx   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))
local CombatBars  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatBars"))
local Shared      = require(script.Parent:WaitForChild("_Shared"))

local HP_MUL  = 1.50
local AD_MUL  = 1.50
local AS_BONUS_PER_TIER       = { 0.00, 0.15, 0.25 }
local ARMORPEN_PER_TIER       = { 0.00, 0.00, 0.10 }
local MODEL_SCALE             = 1.4
local FORCEFIELD_DURATION     = 0.6

local function flashForceField(model, duration)
	local pp = model and model.PrimaryPart
	if not pp then return end
	local parts = {}
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("BasePart") then
			table.insert(parts, { part = d, mat = d.Material })
			d.Material = Enum.Material.ForceField
		end
	end
	task.delay(duration, function()
		for _, entry in ipairs(parts) do
			if entry.part and entry.part.Parent then
				entry.part.Material = entry.mat
			end
		end
	end)
end

local function onCastStart(self, ctx)
	if self.dead then return end
	local f = Shared.Flags(self)
	if f.mechaTransformed then return end
	f.mechaTransformed = true

	local oldMax = self.maxHp or 0
	local newMax = math.floor(oldMax * HP_MUL)
	local hpGain = newMax - oldMax
	self.maxHp = newMax
	self.hp = math.min(newMax, (self.hp or 0) + math.max(0, hpGain))
	self.ad = (self.ad or 0) * AD_MUL

	local asBonus = AS_BONUS_PER_TIER[ctx.tier] or 0
	if asBonus > 0 then
		self.as = (self.as or 0) * (1 + asBonus)
	end
	local apenBonus = ARMORPEN_PER_TIER[ctx.tier] or 0
	if apenBonus > 0 then
		self.armorPen = (self.armorPen or 0) + apenBonus
	end

	local model = self.model
	local pp = model and model.PrimaryPart
	if pp then
		pp.Size = pp.Size * MODEL_SCALE
	end
	flashForceField(model, FORCEFIELD_DURATION)
	CombatVfx.CastCharge(self, "spell")
	CombatVfx.ShieldBubble(self)
	CombatBars.UpdateHp(self)
end

for tier = 1, 3 do TraitHooks.Register("Mecha", "onCastStart", tier, onCastStart) end

return {}
