--[[
	CombatDamage — single funnel for HP changes during combat.

	  Apply(target, amount, source, dmgType)   — auto-attack / spell damage
	  ApplyAbility(target, amount, caster)     — spell wrapper (rolls crit
	                                              if abilityCanCrit is set)
	  ApplyStun(target, duration)              — CC routed through ccImmune /
	                                              ccReduce so item stats apply

	dmgType:
	  "physical" — auto-attacks; armor + armorDebuff + armorPen, can crit
	  "magic"    — abilities; ward, scaled by source.magicAmp
	  "true"     — bypass armor + ward
	  "thorns"   — internal; bypass all reductions; prevents recursion loop

	Damage flow goes through Apply so shield absorption, mana gain on hit,
	lifesteal, thorns reflection, and on-death cleanup all live in one
	place.

	Extracted from CombatSim.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local CombatBars  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatBars"))
local CombatStats = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatStats"))
local CombatVfx   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("CombatVfx"))

local CombatDamage = {}

function CombatDamage.Apply(target, amount, source, dmgType)
	if not target or target.dead or amount <= 0 then return end
	dmgType = dmgType or "magic"

	-- Magic amp scales the source's ability damage (not auto-attacks).
	if dmgType == "magic" and source and source.magicAmp and source.magicAmp > 0 then
		amount = amount * (1 + source.magicAmp)
	end

	-- Armor / ward reductions.
	if dmgType == "physical" then
		local effA = (target.armor or 0) - (target.armorDebuff or 0) - (source and source.armorPen or 0)
		amount = amount * (1 - math.clamp(effA, 0, 0.9))
	elseif dmgType == "magic" then
		amount = amount * (1 - math.clamp(target.ward or 0, 0, 0.9))
	end
	-- "true" and "thorns" bypass reductions.

	-- Shield absorbs next.
	if target.shield and target.shield > 0 then
		local absorbed = math.min(target.shield, amount)
		target.shield = target.shield - absorbed
		amount = amount - absorbed
	end

	target.hp = target.hp - amount

	-- Mana gain on damage taken (base) + manaOnDmgTaken (item bonus).
	if target.maxMana and target.maxMana > 0 then
		target.mana = math.min(target.maxMana, (target.mana or 0) + math.min(amount * 0.025, 20))
		if target.manaOnDmgTaken and target.manaOnDmgTaken > 0 then
			target.mana = math.min(target.maxMana, target.mana + target.manaOnDmgTaken)
		end
		CombatBars.UpdateMana(target)
	end

	-- Lifesteal: source heals a fraction of damage dealt. Skip for thorns
	-- damage so an attacker can't lifesteal off its own thorns reflection.
	if source and source ~= target and source.lifesteal and source.lifesteal > 0
		and dmgType ~= "thorns" and amount > 0 then
		source.hp = math.min(source.maxHp, source.hp + amount * source.lifesteal)
		CombatBars.UpdateHp(source)
	end

	-- Thorns: target reflects fraction of physical damage to source (one hop).
	if source and source ~= target and target.thorns and target.thorns > 0
		and dmgType == "physical" and amount > 0 then
		CombatDamage.Apply(source, amount * target.thorns, target, "thorns")
	end

	CombatBars.UpdateHp(target)
	CombatVfx.FlashHit(target)
	if target.hp <= 0 then
		target.dead = true
		CombatVfx.KillVisual(target)
	end
end

-- Apply an ability hit. Magic damage type (reduced by ward, scaled by
-- source.magicAmp inside Apply). If the caster has the abilityCanCrit item,
-- abilities can also crit using the same chance/dmg rolls as autos.
function CombatDamage.ApplyAbility(target, amount, caster)
	if caster and caster.abilityCanCrit and caster.critChance and caster.critChance > 0 then
		if math.random() < caster.critChance then
			amount = amount * (1.5 + (caster.critDmg or 0))
		end
	end
	CombatDamage.Apply(target, amount, caster, "magic")
end

function CombatDamage.ApplyStun(target, duration)
	if not target or target.dead then return end
	if target.ccImmune then return end
	local dur = duration * (1 - (target.ccReduce or 0))
	if dur <= 0 then return end
	target.stunnedUntil = math.max(target.stunnedUntil or 0, CombatStats.Now() + dur)
end

return CombatDamage
