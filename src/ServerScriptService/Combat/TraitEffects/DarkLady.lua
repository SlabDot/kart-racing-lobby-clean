--[[
	Dark Lady — "Morgana Dark Form".

	Singleton trait (Morgana only, tier 1). When Morgana casts her ability,
	she enters Dark Form: the entire player team gains a durability surge
	(Ward + Armor) plus a short magic-resist buff window.

	Single-fire per combat — the buff is the Dark Form "transformation", not
	a per-cast stack. Subsequent casts no-op via the _traitFlags guard.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatStats = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatStats"))
local CombatVfx   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))
local Shared      = require(script.Parent:WaitForChild("_Shared"))

-- Armor / MR are TFT-flat (see docs/balance/combat-math.md). Old 0.15 / 0.10
-- ≈ 15% / 10% DR was roughly equivalent to flat +20 / +15 with the new
-- dr = armor/(armor+100) formula, so values stay close.
local WARD_BONUS    = 20
local ARMOR_BONUS   = 15
local DEFENSE_CAP   = 400
local MR_MULTIPLIER = 1.10
local MR_DURATION   = 8

local function onCastStart(subject, ctx)
	-- Only Morgana herself triggers Dark Form. Any other future Dark Lady
	-- carrier (none exist today — singleton trait) is a no-op.
	if not subject.def or subject.def.id ~= "morgana" then return end

	local f = Shared.Flags(subject)
	if f.morganaDarkForm then return end
	f.morganaDarkForm = true

	CombatVfx.PsionicRing(subject)

	local now = CombatStats.Now()
	for _, c in ipairs(ctx.combatants) do
		if c.side == "player" and not c.dead then
			c.ward  = math.min(DEFENSE_CAP, (c.ward  or 0) + WARD_BONUS)
			c.armor = math.min(DEFENSE_CAP, (c.armor or 0) + ARMOR_BONUS)
			c.buffs = c.buffs or {}
			table.insert(c.buffs, {
				stat = "ad",
				multiplier = MR_MULTIPLIER,
				expiresAt = now + MR_DURATION,
			})
			CombatVfx.AoeBurst(c, 1, "spell")
		end
	end
end

TraitHooks.Register("Dark Lady", "onCastStart", 1, onCastStart)

return {}
