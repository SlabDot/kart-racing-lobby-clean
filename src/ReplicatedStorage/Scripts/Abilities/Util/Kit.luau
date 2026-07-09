--@title: Abilities.Util.Kit  (v4 ADAPTER — overwrites the live v3 standalone on integrate)
--[[
	Thin adapter over the v4 Runtime engine. Reproduces the v3 `Kit.define` authoring
	surface (Target / Effects / VFX / canActivate / onServer / onClient), lowering the spec
	into a Runtime step list and delegating to Runtime.compile.

	Authoring surface (required: Id, Cooldown):
	  Kit.define({
	    Id, Name, Icon, Description, Cooldown, AdminOnly?,
	    Target = { shape = "self"|"trap"|"nearest"|"aoe", range = 40?, requireTarget = false? },
	    Effects = { { kind = "fling", up = 140, out = 6 }, ... },
	    VFX     = { { kind = "ring", at = "origin", color = .., to = 22 }, ... },
	    canActivate = function(ownerId) -> (ok, reason),
	    onServer    = function(c) end,   -- c = { ownerId, ctx, victims, origin, casterBody }
	    onClient    = function(c) end,   -- c = { ..., casterKart, scope }
	    Variants = { { match=(act)->bool, steps={Step} } },
	    Combos   = { { needs={...}, steps={Step}, consume=bool } },
	  })
]]

local Runtime = require(script.Parent:WaitForChild("Runtime"))
local Karts = require(script.Parent:WaitForChild("Karts"))

local Kit = {}

-- Register onto the shared Runtime EFFECT table so Kit- and Step-authored abilities share.
Kit.registerEffect = Runtime.registerEffect

-- Effects entry -> a server `effect` step (kind + its params ride along verbatim).
local function effectStep(entry: any): any
	local step: any = { prim = "effect", on = "server" }
	for k, v in entry do
		step[k] = v
	end
	return step
end

-- VFX entry -> a client `vfx` step.
local function vfxStep(entry: any): any
	local step: any = { prim = "vfx", on = "client" }
	for k, v in entry do
		step[k] = v
	end
	return step
end

-- Rebuild the v3 { ownerId, ctx, victims, origin, casterBody } shape for the escape hooks
-- through the same shared Karts paths the engine uses.
local function resolveVictims(ownerId: number, ctxIn: any, shape: string, range: number): { any }
	if shape == "self" or shape == "trap" then
		local kart = Karts.findByOwner(ownerId)
		local body = Karts.getBody(kart)
		if kart and body then
			return { { kart = kart, body = body, pos = Karts.getPos(kart) or body.Position, ownerId = ownerId } }
		end
		return {}
	end
	return Karts.resolveOffensive(ownerId, ctxIn, shape, range)
end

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
		Image = spec.Image,
		Description = spec.Description,
		Cooldown = spec.Cooldown,
		Shape = shape,
		Range = range,
		requireTarget = target.requireTarget,
		Steps = steps,
		Variants = spec.Variants,
		Combos = spec.Combos,
	}
	if spec.AdminOnly ~= nil then
		rspec.AdminOnly = spec.AdminOnly
	end
	if spec.Disabled ~= nil then
		rspec.Disabled = spec.Disabled
	end
	-- Forward a co-located Garage preview (compile preserves it; Kit.define would otherwise drop it).
	if spec.Preview ~= nil then
		rspec.Preview = spec.Preview
	end

	-- Runtime already chains its own no-target gate when requireTarget is set; just forward.
	if spec.canActivate then
		rspec.CanActivate = function(ownerId: number): (boolean, string?)
			return spec.canActivate(ownerId)
		end
	end

	-- onServer escape hook -> Runtime OnServerActivated, after the declarative effect steps.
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

	-- onClient escape hook -> Runtime OnActivated (incl. casterKart + a fresh Scope).
	-- Runs after the declarative `vfx` steps.
	if spec.onClient then
		rspec.OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?, ctxIn: any)
			local origin = Karts.resolveOrigin(ownerId, ctxIn)
			local casterKart = kartModel or Karts.findByOwner(ownerId)
			local casterBody = Karts.getBody(casterKart)
			local victims = resolveVictims(ownerId, ctxIn, shape, range)
			-- Tracked VFX (beams/props) self-clean on this scope after the longest decay.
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
