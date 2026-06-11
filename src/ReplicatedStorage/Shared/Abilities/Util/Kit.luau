--@title: Abilities.Util.Kit  (v4 ADAPTER — overwrites the live v3 standalone on integrate)
--[[
	THIN ADAPTER over the v4 Runtime engine.

	This file reproduces the EXACT v3 `Kit.define` authoring surface (Target /
	Effects / VFX / canActivate / onServer / onClient) so every existing kit
	ability (FrostNova / IceLance / StaticShock) keeps compiling byte-for-byte —
	but instead of owning its own victim-resolution + effect + VFX loops, it now
	LOWERS the spec into a Runtime step list and delegates to `Runtime.compile`.
	One engine, one victim path, one combo/variant resolver underneath everything.

	The v3 → v4 translation, term by term:
	  Target.shape          -> Shape          (self|trap|nearest|aoe)
	  Target.range          -> Range
	  Target.requireTarget  -> requireTarget
	  Effects = { {kind,...} }  -> a { prim="effect", on="server", kind, ... } step each
	  VFX     = { {kind,...} }  -> a { prim="vfx",    on="client", kind, ... } step each
	  canActivate           -> CanActivate
	  onServer(c)           -> wrapped into a Runtime OnServerActivated escape hook
	  onClient(c)           -> wrapped into a Runtime OnActivated     escape hook
	  AdminOnly / Variants / Combos  -> passed straight through to Runtime

	The legacy escape hooks (onServer/onClient) receive the SAME ctx table v3 gave
	them — { ownerId, ctx, victims, origin, casterBody } (+ casterKart/scope on the
	client) — reconstructed here via Karts so hand-written escape code is untouched.

	Authoring surface (all fields optional unless noted) — IDENTICAL to v3:
	  Kit.define({
	    Id, Name, Icon, Description, Cooldown,        -- passed through (required: Id, Cooldown)
	    AdminOnly = true?,                            -- usually inferred from the Admin/ folder
	    Target = { shape = "self"|"trap"|"nearest"|"aoe", range = 40?, requireTarget = false? },
	    Effects = { { kind = "fling", up = 140, out = 6 }, ... },
	    VFX     = { { kind = "ring", at = "origin", color = .., to = 22 }, ... },
	    canActivate = function(ownerId) -> (ok, reason),
	    onServer    = function(c) end,   -- c = { ownerId, ctx, victims, origin, casterBody }
	    onClient    = function(c) end,   -- c = { ..., casterKart, scope }
	    -- v4 extras (ignored by old abilities, available to new ones authored via Kit):
	    Variants = { { match=(act)->bool, steps={Step} } },
	    Combos   = { { needs={...}, steps={Step}, consume=bool } },
	  })
]]

local Runtime = require(script.Parent:WaitForChild("Runtime"))
local Karts = require(script.Parent:WaitForChild("Karts"))

local Kit = {}

-- Custom effect kinds register straight onto the shared Runtime EFFECT table so
-- both Kit-authored and Step-authored abilities see them. (Same signature as v3.)
Kit.registerEffect = Runtime.registerEffect

-- ── spec lowering ──────────────────────────────────────────────────────────
-- Effects entry -> a server `effect` step (kind + its params ride along verbatim).
local function effectStep(entry: any): any
	local step: any = { prim = "effect", on = "server" }
	for k, v in entry do
		step[k] = v
	end
	return step
end

-- VFX entry -> a client `vfx` step (kind + its params ride along verbatim).
local function vfxStep(entry: any): any
	local step: any = { prim = "vfx", on = "client" }
	for k, v in entry do
		step[k] = v
	end
	return step
end

-- ── legacy ctx reconstruction (so onServer/onClient escape hooks are faithful) ─
-- v3 handed onServer { ownerId, ctx, victims, origin, casterBody } and onClient
-- the same plus { casterKart, scope }. Runtime's escape hooks fire with the raw
-- (ownerId, ctxIn) / (ownerId, abilityId, kart, ctxIn) — so rebuild the v3 shape
-- here through the SAME shared Karts paths the engine uses.
local function resolveVictims(ownerId: number, ctxIn: any, shape: string, range: number): { any }
	if shape == "self" or shape == "trap" then
		local kart = Karts.findByOwner(ownerId)
		local body = Karts.getBody(kart)
		if kart and body then
			return { { kart = kart, body = body, ownerId = ownerId } }
		end
		return {}
	end
	return Karts.resolveOffensive(ownerId, ctxIn, shape, range)
end

-- ── the builder ─────────────────────────────────────────────────────────────
function Kit.define(spec: any): any
	local target = spec.Target or { shape = "self" }
	local shape = target.shape or "self"
	local range = target.range or 40

	-- Lower the declarative Effects/VFX lists into Runtime Steps.
	local steps: { any } = {}
	if spec.Effects then
		for _, entry in spec.Effects do
			table.insert(steps, effectStep(entry))
		end
	end
	if spec.VFX then
		for _, entry in spec.VFX do
			table.insert(steps, vfxStep(entry))
		end
	end

	local rspec: any = {
		Id = spec.Id,
		Name = spec.Name,
		Icon = spec.Icon,
		Description = spec.Description,
		Cooldown = spec.Cooldown,
		Shape = shape,
		Range = range,
		requireTarget = target.requireTarget,
		Steps = steps,
		-- v4 extras pass straight through; nil for plain v3 specs.
		Variants = spec.Variants,
		Combos = spec.Combos,
	}
	if spec.AdminOnly ~= nil then
		rspec.AdminOnly = spec.AdminOnly
	end
	if spec.Disabled ~= nil then
		rspec.Disabled = spec.Disabled
	end

	-- canActivate -> CanActivate (Runtime already chains its own no-target gate
	-- in front when requireTarget is set, so we just forward the custom one).
	if spec.canActivate then
		rspec.CanActivate = function(ownerId: number): (boolean, string?)
			return spec.canActivate(ownerId)
		end
	end

	-- onServer escape hook -> Runtime OnServerActivated, fed the faithful legacy
	-- ctx. Runs AFTER the declarative `effect` steps (same ordering as v3, where
	-- onServer ran after the Effects loop).
	if spec.onServer then
		rspec.OnServerActivated = function(ownerId: number, ctxIn: any)
			local origin = Karts.resolveOrigin(ownerId, ctxIn)
			local casterBody = Karts.getBody(Karts.findByOwner(ownerId))
			local victims = resolveVictims(ownerId, ctxIn, shape, range)
			local ok, err = pcall(spec.onServer, {
				ownerId = ownerId, ctx = ctxIn, victims = victims,
				origin = origin, casterBody = casterBody,
			})
			if not ok then
				warn(string.format("[Kit] %s onServer errored: %s", tostring(spec.Id), tostring(err)))
			end
		end
	end

	-- onClient escape hook -> Runtime OnActivated, fed the faithful legacy ctx
	-- (incl. casterKart + a fresh Scope). Runs AFTER the declarative `vfx` steps.
	if spec.onClient then
		rspec.OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?, ctxIn: any)
			local origin = Karts.resolveOrigin(ownerId, ctxIn)
			local casterKart = kartModel or Karts.findByOwner(ownerId)
			local casterBody = Karts.getBody(casterKart)
			local victims = resolveVictims(ownerId, ctxIn, shape, range)
			-- Tracked VFX (beams/props) self-clean on this scope after the longest
			-- decay, mirroring v3's scope:CleanAfter(spec.vfxLifetime or 6).
			local scope = require(script.Parent:WaitForChild("Scope")).new()
			local ok, err = pcall(spec.onClient, {
				ownerId = ownerId, ctx = ctxIn, victims = victims,
				origin = origin, casterKart = casterKart, casterBody = casterBody, scope = scope,
			})
			if not ok then
				warn(string.format("[Kit] %s onClient errored: %s", tostring(spec.Id), tostring(err)))
			end
			scope:CleanAfter(spec.vfxLifetime or 6)
		end
	end

	return Runtime.compile(rspec)
end

return Kit
