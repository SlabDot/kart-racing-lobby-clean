--@title: Abilities.Util.Kit
--[[
	Declarative ability builder ("AbilityKit"). An ability becomes mostly DATA —
	a Target spec + an ordered list of Effect specs + a list of VFX specs — and
	Kit.define() compiles it into a plain Abilities.Ability table (the same shape
	the catalog loader and AbilityService already consume). New mechanics drop to
	~10-20 lines instead of a hand-written file, and they are FORCE-CAST-AWARE BY
	DEFAULT: every offensive ability resolves its victims through the one shared
	Karts.resolveOffensive path, so admin "apply ability to player X" lands on X
	for free (most hand-written abilities forget this).

	This is OPT-IN and additive: existing imperative abilities are untouched, and
	anything the kit can't express drops back to onServer/onClient escape hatches
	or a fully hand-written descriptor.

	Spec shape (all fields optional unless noted):
	  Kit.define({
	    Id, Name, Icon, Description, Cooldown,   -- passed straight through (required: Id, Cooldown)
	    AdminOnly = true?,                        -- usually inferred from the Admin/ folder instead
	    Target = { shape = "self"|"trap"|"nearest"|"aoe", range = 40?, requireTarget = false? },
	    Effects = { { kind = "fling", up = 140, out = 6 }, { kind = "tumble", radPerSec = .., duration = .. } },
	    VFX     = { { kind = "ring", at = "origin", color = .., to = 22 }, { kind = "beam", color = .. } },
	    canActivate = function(ownerId) -> (ok, reason),   -- extra gate, chained after the auto one
	    onServer    = function(c) end,            -- escape hatch, runs AFTER the declarative Effects
	    onClient    = function(c) end,            -- escape hatch, runs AFTER the declarative VFX (c.scope)
	  })

	Effect kinds map 1:1 onto the existing Effects.* setters; see EFFECT below.
	The compiler owns the three things hand-written abilities repeat: iterating
	victims, wiring source/origin (pull's srcId, vortex's centre, fling/knockback's
	outward direction), and immunity (free — every hostile setter self-gates).
]]

local Karts = require(script.Parent:WaitForChild("Karts"))
local Effects = require(script.Parent:WaitForChild("Effects"))
local Scope = require(script.Parent:WaitForChild("Scope"))
local VfxKit = require(script.Parent:WaitForChild("VfxKit"))

local Kit = {}

-- ── effect-spec registry ──────────────────────────────────────────────────
-- Each handler: (victimKart, victimBody, entry, c) where
--   c = { ownerId, origin: Vector3?, casterBody: BasePart? }
-- entry is the declarative { kind = ..., <params> } table.
local EFFECT: { [string]: (Model, BasePart, any, any) -> () } = {}

local function flatten(v: Vector3): Vector3
	local f = Vector3.new(v.X, 0, v.Z)
	return if f.Magnitude > 1e-3 then f.Unit else Vector3.new(0, 0, 1)
end

-- Outward direction for fling/knockback: explicit `dir`, or flatten(victim - from)
-- where `from` is the AoE origin by default (or the caster for dirFrom="caster").
local function dirFor(entry: any, victimBody: BasePart, c: any): Vector3
	if typeof(entry.dir) == "Vector3" then return flatten(entry.dir) end
	local from = if entry.dirFrom == "caster" and c.casterBody then c.casterBody.Position else c.origin
	if not from then return Vector3.new(0, 0, 1) end
	return flatten(victimBody.Position - from)
end

EFFECT.slow = function(kart, _b, e, _c) Effects.slow(kart, e.factor or 0.5, e.duration or 2) end
EFFECT.stun = function(kart, _b, e, _c) Effects.stun(kart, e.duration or 1.5) end
EFFECT.tumble = function(kart, _b, e, _c) Effects.tumble(kart, e.radPerSec or math.rad(360), e.duration or 1) end
EFFECT.brakesCut = function(kart, _b, e, _c) Effects.brakesCut(kart, e.duration or 1.5) end
EFFECT.boost = function(kart, _b, e, _c) Effects.boost(kart, e.magnitude or 30, e.duration or 5) end
EFFECT.speedFloor = function(kart, _b, e, _c) Effects.speedFloor(kart, e.floor or 60, e.duration or 2) end
EFFECT.fling = function(kart, b, e, c) Effects.fling(kart, dirFor(e, b, c), e.out or 60, e.up or 80) end
EFFECT.knockback = function(kart, b, e, c) Effects.knockback(kart, dirFor(e, b, c), e.speed or 80) end
EFFECT.levitate = function(kart, _b, e, _c) Effects.levitate(kart, e.lift or 20, e.duration or 1.5) end
EFFECT.pull = function(kart, _b, e, c) Effects.pull(kart, c.ownerId, e.mode or "park-behind", e.duration or 3) end
EFFECT.vortex = function(kart, _b, e, c) if c.origin then Effects.singularity(kart, c.origin, e.duration or 3) end end
EFFECT.teleport = function(kart, _b, e, _c) if typeof(e.pos) == "Vector3" then Effects.teleport(kart, e.pos, e.yaw) end end
EFFECT.cloak = function(kart, _b, e, _c) Effects.cloak(kart, e.duration or 4) end
EFFECT.noCollide = function(kart, _b, e, _c) Effects.noCollide(kart, e.duration or 3) end
EFFECT.immune = function(kart, _b, e, _c) Effects.grantImmunity(kart, e.duration or 3) end

-- Register a custom effect kind (kind -> handler(kart, body, entry, c)).
function Kit.registerEffect(kind: string, handler: (Model, BasePart, any, any) -> ())
	EFFECT[kind] = handler
end

local warnedEffect: { [string]: boolean } = {}
local function applyEffect(victim: any, entry: any, c: any)
	local fn = EFFECT[entry.kind]
	if not fn then
		if not warnedEffect[entry.kind] then
			warnedEffect[entry.kind] = true
			warn(string.format("[Kit] unknown effect kind %q (ability dropped this entry)", tostring(entry.kind)))
		end
		return
	end
	local ok, err = pcall(fn, victim.kart, victim.body, entry, c)
	if not ok then
		warn(string.format("[Kit] effect %q errored: %s", tostring(entry.kind), tostring(err)))
	end
end

-- ── victim resolution (the ONE shared path; force-cast correct for free) ───
local function resolveVictims(ownerId: number, ctx: any, target: any): { any }
	local shape = target.shape or "self"
	if shape == "self" or shape == "trap" then
		local kart = Karts.findByOwner(ownerId)
		local body = Karts.getBody(kart)
		if kart and body then
			return { { kart = kart, body = body, ownerId = ownerId } }
		end
		return {}
	end
	-- nearest / aoe — admin force-cast (ctx.forcedVictimId) is handled inside.
	return Karts.resolveOffensive(ownerId, ctx, shape, target.range or 40)
end

-- ── the builder ────────────────────────────────────────────────────────────
function Kit.define(spec: any): any
	local target = spec.Target or { shape = "self" }
	local shape = target.shape or "self"

	local ability: any = {
		Id = spec.Id,
		Name = spec.Name,
		Icon = spec.Icon,
		Description = spec.Description,
		Cooldown = spec.Cooldown,
		Shape = shape,
	}
	if spec.AdminOnly ~= nil then
		ability.AdminOnly = spec.AdminOnly
	end

	-- Auto CanActivate: refuse a no-target offensive cast (so no cooldown is
	-- burned) when the spec asks for it, then chain any custom gate.
	if (target.requireTarget and (shape == "nearest" or shape == "aoe")) or spec.canActivate then
		ability.CanActivate = function(ownerId: number): (boolean, string?)
			if target.requireTarget and (shape == "nearest" or shape == "aoe") then
				if #resolveVictims(ownerId, nil, target) == 0 then
					return false, "no-target"
				end
			end
			if spec.canActivate then
				return spec.canActivate(ownerId)
			end
			return true
		end
	end

	-- Server: apply declarative Effects to each resolved victim, then onServer.
	if spec.Effects or spec.onServer then
		ability.OnServerActivated = function(ownerId: number, ctx: any)
			local origin = Karts.resolveOrigin(ownerId, ctx)
			local casterBody = Karts.getBody(Karts.findByOwner(ownerId))
			local victims = resolveVictims(ownerId, ctx, target)
			local c = { ownerId = ownerId, origin = origin, casterBody = casterBody }
			if spec.Effects then
				for _, victim in victims do
					for _, entry in spec.Effects do
						applyEffect(victim, entry, c)
					end
				end
			end
			if spec.onServer then
				local ok, err = pcall(spec.onServer, {
					ownerId = ownerId, ctx = ctx, victims = victims,
					origin = origin, casterBody = casterBody,
				})
				if not ok then warn(string.format("[Kit] %s onServer errored: %s", tostring(spec.Id), tostring(err))) end
			end
		end
	end

	-- Client: draw declarative VFX per victim/origin under one Scope, then onClient.
	if spec.VFX or spec.onClient then
		ability.OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?, ctx: any)
			local origin = Karts.resolveOrigin(ownerId, ctx)
			local casterKart = kartModel or Karts.findByOwner(ownerId)
			local casterBody = Karts.getBody(casterKart)
			local victims = resolveVictims(ownerId, ctx, target)
			local scope = Scope.new()
			local c = {
				ownerId = ownerId, origin = origin,
				casterKart = casterKart, casterBody = casterBody, scope = scope,
			}
			if spec.VFX then
				for _, entry in spec.VFX do
					VfxKit.draw(c, entry, victims)
				end
			end
			if spec.onClient then
				local ok, err = pcall(spec.onClient, {
					ownerId = ownerId, ctx = ctx, victims = victims,
					origin = origin, casterBody = casterBody, scope = scope,
				})
				if not ok then warn(string.format("[Kit] %s onClient errored: %s", tostring(spec.Id), tostring(err))) end
			end
			-- Self-clean any Scope-tracked VFX (beams/props) after the longest decay.
			scope:CleanAfter(spec.vfxLifetime or 6)
		end
	end

	return ability
end

return Kit
