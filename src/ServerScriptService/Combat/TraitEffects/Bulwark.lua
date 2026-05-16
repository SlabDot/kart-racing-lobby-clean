--[[
	Bulwark — singleton (1 tier). At combat start:
	  1. Find the strongest player ally (highest AD * star).
	  2. Spawn an inert relic combatant on a free neighbor hex.
	  3. Shield + Attack Speed buff every player ally within 1 hex of the
	     relic for the rest of combat.

	The relic itself is a non-attacking dummy unit (range = 0) so it counts
	as a board occupant for adjacency / blocking but never fires.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatVfx   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))
local CombatHex   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatHex"))
local CombatSpawn = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatSpawn"))
local Shared      = require(script.Parent:WaitForChild("_Shared"))

local SHIELD_PCT = 0.12   -- 12% of maxHp
local AS_BONUS   = 0.15   -- +15% attack speed
local ADJ_RADIUS = 1      -- hex

local RELIC_TEMPLATE = {
	name  = "Bulwark Relic",
	color = Color3.fromRGB(180, 200, 220),
	hp    = 1200,
	ad    = 0,
	as    = 0,
	range = 0,
}

local function onCombatStart(self, ctx)
	if self.side ~= "player" then return end
	if ctx._bulwarkApplied then return end
	ctx._bulwarkApplied = true

	local strongest, bestScore = self, (self.ad or 0) * (self.star or 1)
	for _, c in ipairs(ctx.combatants) do
		if c.side == self.side and not c.dead then
			local score = (c.ad or 0) * (c.star or 1)
			if score > bestScore then strongest, bestScore = c, score end
		end
	end

	local col, row = Shared.FindFreeNeighborHex(ctx.combatants, strongest)
	if not col then return end

	local relic = CombatSpawn.Spawn({
		side = self.side,
		col = col, row = row,
		template = RELIC_TEMPLATE,
		combatants = ctx.combatants,
		podium = ctx.podium,
		source = self,
	})
	if not relic then return end
	relic._isBulwarkRelic = true

	CombatVfx.ShieldBubble(relic)

	local relicPos = { col = relic.col, row = relic.row }
	for _, c in ipairs(ctx.combatants) do
		if c.side == self.side and not c.dead and c ~= relic then
			if CombatHex.Distance(relicPos, c) <= ADJ_RADIUS then
				c.shield = (c.shield or 0) + math.floor(c.maxHp * SHIELD_PCT)
				c.shieldExpiresAt = math.huge
				c.buffs = c.buffs or {}
				table.insert(c.buffs, {
					stat = "as",
					multiplier = 1 + AS_BONUS,
					expiresAt = math.huge,
				})
				CombatVfx.ShieldBubble(c)
			end
		end
	end
end

TraitHooks.Register("Bulwark", "onCombatStart", 1, onCombatStart)

return {}
