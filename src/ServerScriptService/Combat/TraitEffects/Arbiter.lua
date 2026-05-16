--[[
	Arbiter — consumes the flags planted by ArbiterService on combat start.

	The "Law of Insight" (crit_mana) is already realized via `c.manaOnCrit`,
	which CombatSim's auto-attack path consumes natively; this module handles
	the other two laws:

	  · "kill_as"      — on any ally death, each Arbiter with `arbiterKillAS`
	                     gains a +20% AS buff for 4 seconds.
	  · "low_hp_immune" — once per fight, when an Arbiter with
	                     `arbiterLowHpImmune` drops below 40% HP, set
	                     `ccImmune = true` for the rest of combat.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatStats = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatStats"))

local KILL_AS_DURATION = 4

local function killAsOnAllyDeath(self, _ctx)
	if self.dead then return end
	local bonus = self.arbiterKillAS
	if not bonus or bonus <= 0 then return end
	self.buffs = self.buffs or {}
	table.insert(self.buffs, {
		stat = "as",
		multiplier = 1 + bonus,
		expiresAt = CombatStats.Now() + KILL_AS_DURATION,
	})
end

local function lowHpOnDamageTaken(self, _ctx)
	if self.dead or not self.arbiterLowHpImmune then return end
	if self.ccImmune then return end
	if self.maxHp <= 0 then return end
	if (self.hp / self.maxHp) > 0.40 then return end
	self.ccImmune = true
end

for tier = 1, 2 do
	TraitHooks.Register("Arbiter", "onAllyDeath",   tier, killAsOnAllyDeath)
	TraitHooks.Register("Arbiter", "onDamageTaken", tier, lowHpOnDamageTaken)
end

return {}
