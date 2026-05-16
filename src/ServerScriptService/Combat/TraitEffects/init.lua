--[[
	TraitEffects — declarative trait proc handlers registered with TraitHooks.

	Stat-only bonuses live in TraitResolver.BONUSES (applied once at combat
	start). Procs (on-cast / on-kill / on-damage-taken / per-tick / etc.)
	live in this folder, one file per trait. Each sub-module self-registers
	with TraitHooks at require-time; this init exists to pull them all in.

	Add a new trait: drop `MyTrait.lua` into this folder following the same
	pattern (require TraitHooks, define handler(s), Register per tier) and
	add a require line below.

	Conventions:
	  · Handler signature: (subject, ctx). subject is the trait carrier.
	  · ctx.tier is the active tier as resolved by TraitHooks.
	  · Mutate combatant state and play VFX directly; the sim is procedural,
	    no queue.
	  · Per-combatant transient state lives under c._traitFlags keyed by
	    trait name so we don't pollute the top-level combatant table.
	    Use _Shared.Flags(c) to access it.
--]]

local function load(name)
	require(script:WaitForChild(name))
end

-- Multi-tier traits with inline-style procs.
load("Challenger")
load("Eradicator")
load("Marauder")
load("Rogue")
load("Vanguard")
load("Doomer")
load("DarkStar")
load("SpaceGroove")
load("Nova")
load("Primordian")
load("Shepherd")

-- Per-champion / singleton traits with bespoke transform logic.
load("Mecha")
load("Bulwark")
load("Stargazer")
load("DarkLady")
load("Arbiter")

return {}
