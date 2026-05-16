--[[
	TraitHooks — pluggable trait-effect dispatch table.

	Each trait registers per-tier handlers for named hook points. The
	combat simulator calls these hooks inline at the appropriate phases
	(see Fire* below). Hooks receive the relevant combatants plus a
	context table. Hooks read each combatant's `activeTraits` field
	(set by TraitResolver.Apply) to know which traits are at which tier.

	Why inline-call, not pub-sub: the sim is already procedural with
	clear phase boundaries; we want predictable single-pass behavior
	and no queue ordering surprises. The cost is a handful of explicit
	call sites in CombatSim/CombatDamage.

	Public:
	  TraitHooks.Register(traitName, hookName, tier, fn)
	  TraitHooks.FireCombatStart(combatants, podium)
	  TraitHooks.FireCastStart(caster, target, combatants, podium)
	  TraitHooks.FireCastEnd(caster, target, combatants, podium)
	  TraitHooks.FireAttackHit(attacker, target, amount, isCrit, combatants)
	  TraitHooks.FireDamageDealt(source, target, amount, dmgType)
	  TraitHooks.FireDamageTaken(victim, source, amount, dmgType)
	  TraitHooks.FireKill(killer, victim, combatants)
	  TraitHooks.FireUnitDeath(victim, killer, combatants)
	  TraitHooks.FireTick(combatants, dt)

	Hook signature contract: handlers receive (subject, ctx) where
	subject is the combatant the hook is firing on (the carrier of the
	trait), and ctx is a table with the rest of the args.
--]]

local TraitHooks = {}

-- registry[traitName][hookName][tier] = handler(subject, ctx)
local registry = {}

function TraitHooks.Register(traitName, hookName, tier, fn)
	local byTrait = registry[traitName]
	if not byTrait then byTrait = {}; registry[traitName] = byTrait end
	local byHook = byTrait[hookName]
	if not byHook then byHook = {}; byTrait[hookName] = byHook end
	byHook[tier] = fn
end

-- Look up the highest registered tier ≤ active tier for a (trait, hook).
local function resolveHandler(traitName, hookName, activeTier)
	local byTrait = registry[traitName]; if not byTrait then return nil end
	local byHook  = byTrait[hookName];   if not byHook  then return nil end
	for t = activeTier, 1, -1 do
		if byHook[t] then return byHook[t], t end
	end
	return nil
end

-- Iterate the trait handlers active on `subject` for `hookName`.
local function fireOn(subject, hookName, ctx)
	if not subject or subject.dead then return end
	local active = subject.activeTraits
	if not active then return end
	for traitName, tier in pairs(active) do
		local fn, resolvedTier = resolveHandler(traitName, hookName, tier)
		if fn then
			ctx.tier = resolvedTier
			fn(subject, ctx)
		end
	end
end

-- ─── Hook entry points (called from CombatSim / CombatDamage) ─────────────

function TraitHooks.FireCombatStart(combatants, podium)
	local ctx = { combatants = combatants, podium = podium }
	for _, c in ipairs(combatants) do
		fireOn(c, "onCombatStart", ctx)
	end
end

function TraitHooks.FireCastStart(caster, target, combatants, podium)
	fireOn(caster, "onCastStart", {
		target = target, combatants = combatants, podium = podium,
	})
end

function TraitHooks.FireCastEnd(caster, target, combatants, podium)
	fireOn(caster, "onCastEnd", {
		target = target, combatants = combatants, podium = podium,
	})
end

function TraitHooks.FireAttackHit(attacker, target, amount, isCrit, combatants)
	fireOn(attacker, "onAttackHit", {
		target = target, amount = amount, isCrit = isCrit,
		combatants = combatants,
	})
end

function TraitHooks.FireDamageDealt(source, target, amount, dmgType)
	if not source then return end
	fireOn(source, "onDamageDealt", {
		target = target, amount = amount, dmgType = dmgType,
	})
end

function TraitHooks.FireDamageTaken(victim, source, amount, dmgType)
	fireOn(victim, "onDamageTaken", {
		source = source, amount = amount, dmgType = dmgType,
	})
end

function TraitHooks.FireKill(killer, victim, combatants)
	fireOn(killer, "onKill", {
		victim = victim, combatants = combatants,
	})
end

function TraitHooks.FireUnitDeath(victim, killer, combatants)
	fireOn(victim, "onUnitDeath", {
		killer = killer, combatants = combatants,
	})
	-- Allies of the victim can react to its death via onAllyDeath.
	if combatants then
		local ctx = { victim = victim, killer = killer, combatants = combatants }
		for _, c in ipairs(combatants) do
			if not c.dead and c ~= victim and c.side == victim.side then
				fireOn(c, "onAllyDeath", ctx)
			end
		end
	end
end

function TraitHooks.FireTick(combatants, dt)
	local ctx = { combatants = combatants, dt = dt }
	for _, c in ipairs(combatants) do
		fireOn(c, "onTick", ctx)
	end
end

return TraitHooks
