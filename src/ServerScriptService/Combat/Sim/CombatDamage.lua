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

local CombatBars  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatBars"))
local CombatStats = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Sim"):WaitForChild("CombatStats"))
local CombatVfx   = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))
local TraitHooks  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local UnitAnim    = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("UnitAnim"))

local CombatDamage = {}

function CombatDamage.Apply(target, amount, source, dmgType)
	if not target or target.dead or amount <= 0 then return end
	dmgType = dmgType or "magic"

	-- Magic amp scales the source's ability damage (not auto-attacks).
	if dmgType == "magic" and source and source.magicAmp and source.magicAmp > 0 then
		amount = amount * (1 + source.magicAmp)
	end

	-- Armor / ward reductions — TFT-style flat armor + dr = armor/(armor+100).
	-- See docs/balance/combat-math.md.
	--   physical: armorPen reduces target armor by a fraction (0–1).
	--   magic:    ward is reduced flat by source.wardPen (currently unused).
	if dmgType == "physical" then
		local base = (target.armor or 0) - (target.armorDebuff or 0)
		base = base * (1 - math.clamp(source and source.armorPen or 0, 0, 1))
		local eff = math.max(0, base)
		local dr = math.min(0.8, eff / (eff + 100))
		amount = amount * (1 - dr)
	elseif dmgType == "magic" then
		local eff = math.max(0, (target.ward or 0) - (target.wardDebuff or 0))
		local dr = math.min(0.8, eff / (eff + 100))
		amount = amount * (1 - dr)
	end
	-- "true" and "thorns" bypass reductions.

	-- Shield absorbs next.
	if target.shield and target.shield > 0 then
		local absorbed = math.min(target.shield, amount)
		target.shield = target.shield - absorbed
		amount = amount - absorbed
	end

	target.hp = target.hp - amount
	-- Per-combat stat tracking (Damage / Defend tabs of CombatStats panel).
	-- We track POST-mitigation damage — what the player actually feels —
	-- and include thorns (reflected damage is still damage dealt).
	if amount > 0 then
		target.damageTaken = (target.damageTaken or 0) + amount
		if source and source ~= target then
			source.damageDealt = (source.damageDealt or 0) + amount
		end
		-- Fire trait hooks on both sides (skip reflected-damage recursion).
		if dmgType ~= "thorns" then
			TraitHooks.FireDamageDealt(source, target, amount, dmgType)
			TraitHooks.FireDamageTaken(target, source, amount, dmgType)
		end

		-- Doomer: first damage to a marked enemy consumes the mark and grants
		-- the marker (strongest Vex) a one-shot AD/AP steal. This fires from
		-- the target side and can't be expressed via TraitHooks because the
		-- victim doesn't carry the Doomer trait — the carrier does.
		if target.doomMark and not target.doomConsumed and target.doomMarker and not target.doomMarker.dead then
			target.doomConsumed = true
			target.doomMark = false
			local stolen = math.floor((target.ad or 0) * 0.08)
			target.ad = math.max(0, target.ad - stolen)
			target.doomMarker.ad = (target.doomMarker.ad or 0) + stolen
		end
	end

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
		local heal = amount * source.lifesteal
		source.hp = math.min(source.maxHp, source.hp + heal)
		source.healingDone = (source.healingDone or 0) + heal
		CombatBars.UpdateHp(source)
		if heal >= 1 then CombatVfx.DamageNumber(source, heal, "heal") end
	end

	-- Thorns: target reflects fraction of physical damage to source (one hop).
	if source and source ~= target and target.thorns and target.thorns > 0
		and dmgType == "physical" and amount > 0 then
		CombatDamage.Apply(source, amount * target.thorns, target, "thorns")
	end

	CombatBars.UpdateHp(target)
	if amount > 0 then
		local isCrit = source and source._lastCrit and dmgType == "physical"
		CombatVfx.DamageNumber(target, amount, dmgType, isCrit)
		-- 3D-positional hit SFX (per-target throttled inside PlayHit so
		-- a burst of autos doesn't smother the player in noise). Skip
		-- thorns reflections so the bouncing damage doesn't double-fire
		-- a hit sound on top of the original attack's sound.
		if dmgType ~= "thorns" then
			CombatVfx.PlayHit(target, dmgType, isCrit)
		end
	end
	CombatVfx.FlashHit(target)
	if target.model then UnitAnim.Play(target.model, "hit") end
	if target.hp <= 0 then
		target.dead = true
		CombatVfx.KillVisual(target)
		CombatVfx.PlayDeath(target)
		TraitHooks.FireUnitDeath(target, source, target._combatants)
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
