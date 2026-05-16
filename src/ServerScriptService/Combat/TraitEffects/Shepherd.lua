--[[
	Shepherd — summon Bia / Bayin companions at combat start.
	  Tier 1 (3): Bia appears next to the strongest Shepherd.
	  Tier 2 (5): Bia + Bayin both appear, scaled stats.
	  Tier 3 (7): both appear at full strength, scaled with total star level.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatSpawn = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatSpawn"))
local Shared      = require(script.Parent:WaitForChild("_Shared"))

local BIA_TEMPLATE = {
	name = "Bia",
	color = Color3.fromRGB(220, 240, 255),
	hp = 600, ad = 50, as = 0.85, range = 1,
}
local BAYIN_TEMPLATE = {
	name = "Bayin",
	color = Color3.fromRGB(255, 200, 160),
	hp = 500, ad = 70, as = 0.95, range = 3,
}

local HP_MUL_PER_TIER = { 1.00, 1.20, 1.50 }
local AD_MUL_PER_TIER = { 1.00, 1.15, 1.35 }

local function spawnBondCompanion(self, ctx, template)
	local col, row = Shared.FindFreeNeighborHex(ctx.combatants, self)
	if not col then return nil end
	local hpMul = HP_MUL_PER_TIER[ctx.tier] or 1
	local adMul = AD_MUL_PER_TIER[ctx.tier] or 1
	return CombatSpawn.Spawn({
		side = self.side,
		col = col, row = row,
		template = {
			name = template.name,
			color = template.color,
			hp = math.floor(template.hp * hpMul),
			ad = math.floor(template.ad * adMul),
			as = template.as,
			range = template.range,
		},
		combatants = ctx.combatants,
		podium = ctx.podium,
		source = self,
	})
end

local function onCombatStart(self, ctx)
	if self.side ~= "player" then return end
	-- Only the strongest Shepherd spawns the companions, not one per member.
	if ctx._shepherdApplied then return end
	local strongest, bestScore = self, (self.ad or 0) * (self.star or 1)
	for _, c in ipairs(ctx.combatants) do
		if c.side == self.side and c.def and c.def.traits and not c.dead then
			for _, t in ipairs(c.def.traits) do
				if t == "Shepherd" then
					local score = (c.ad or 0) * (c.star or 1)
					if score > bestScore then strongest, bestScore = c, score end
					break
				end
			end
		end
	end
	if strongest ~= self then return end
	ctx._shepherdApplied = true

	spawnBondCompanion(self, ctx, BIA_TEMPLATE)
	if ctx.tier >= 2 then
		spawnBondCompanion(self, ctx, BAYIN_TEMPLATE)
	end
end

for tier = 1, 3 do TraitHooks.Register("Shepherd", "onCombatStart", tier, onCombatStart) end

return {}
