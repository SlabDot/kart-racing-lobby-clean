--!strict
--@title: AbilityConfigs
--[[@description:
	Catalog loader for kart abilities. Each child ModuleScript under
	this folder is a single ability descriptor; they're discovered at
	load time and indexed by Id.

	Ability module shape:
	  return {
	    Id = "Shockwave",          -- string, matches DataService EquippedAbility
	    Name = "Shockwave",        -- display
	    Icon = "🟣",               -- emoji / glyph for HUD
	    Description = "...",       -- HUD subtitle / tooltip
	    Cooldown = 8.0,            -- seconds, server-enforced
	    Apply = function(state)    -- OPTIONAL — driver-only mutation on success
	      state.boostMagnitude = ...
	    end,
	    OnActivated = function(ownerId, abilityId, kartModel)  -- OPTIONAL
	      -- Runs on every client (driver + spectators) when AbilityActivated
	      -- multicasts. Spawn world-VFX, world-props, apply local AoE pushes
	      -- against the local player's kart, etc. If absent, a fallback
	      -- colored-sphere burst is drawn (AbilityHUD.playActivationFX).
	    end,
	  }

	To add a new ability:
	  1. Drop a ModuleScript next to this init.luau (kart Abilities folder).
	  2. Return the descriptor above. No registry edits required.
	  3. Optionally /grantability + /equipability or use the K dev panel.
]]

local RunService = game:GetService("RunService")

local Types = require(script.Parent.Kart:WaitForChild("Types"))

-- Context threaded to OnActivated/OnServerActivated/Apply. `forcedVictimId` is
-- the admin force-cast victim (nil on a normal cast; offensive abilities resolve
-- via Karts.resolveOffensive). `act` is the ActivationContext — a snapshot of
-- HOW the ability was cast (input modifier + kart state) — used to pick context
-- variants (airborne/drift/Shift-charged) and resolve combos. Structurally
-- identical to Karts.ForceCtx + AbilityClient.ActivationContext.
export type ForceCtx = { forcedVictimId: number?, act: any? }

export type Ability = {
	Id: string,
	Name: string,
	Icon: string,
	Description: string,
	Cooldown: number,
	-- Apply's optional 2nd arg is the ActivationContext (input/state at cast).
	Apply: ((state: Types.KartState, act: any?) -> ())?,
	OnActivated: ((ownerId: number, abilityId: string, kartModel: Model?, ctx: ForceCtx?) -> ())?,
	-- Optional server-side activation gate. Called inside tryActivate
	-- BEFORE the cooldown is committed; returning false refuses the
	-- activation with the given reason string. Use for abilities that
	-- need a valid target (e.g. Magnetizer requires someone in front)
	-- and shouldn't trigger cooldown on a no-op cast.
	CanActivate: ((ownerId: number) -> (boolean, string?))?,
	-- Called server-side AFTER tryActivate succeeds and AbilityActivated
	-- has been broadcast. Use to stamp Effects on kart Models (Magnetizer
	-- pull, slow, etc.) so the effect lifecycle isn't tangled with the
	-- per-client OnActivated VFX path. `ctx` carries the forced victim on an
	-- admin force-cast (nil on a normal cast).
	OnServerActivated: ((ownerId: number, ctx: ForceCtx?) -> ())?,
	-- ADMIN-ONLY: set automatically for any module dropped under the
	-- `Admin/` subfolder. These never reach normal players — they can't be
	-- self-cast or dev-equipped (the server gate in AbilityService rejects
	-- them) and are hidden from the K dev menu. They live in the SAME catalog
	-- so the client still resolves their VFX when an admin force-casts them
	-- via the admin panel.
	AdminOnly: boolean?,
	-- TARGET SHAPE: how the ability picks who it affects. Drives admin
	-- force-cast routing so "apply ability to player X" lands correctly:
	--   "self"    (default) — affects the caster; force-cast makes X the caster.
	--   "trap"    — deploys near the caster; force-cast drops it near X.
	--   "nearest" — hits the caster's nearest opponent; force-cast hits X.
	--   "aoe"     — hits everyone around the caster; force-cast centres on X.
	-- Offensive shapes ("nearest"/"aoe") read a forced-victim ctx via
	-- Karts.resolveOffensive; self/trap omit this and behave unchanged.
	Shape: ("self" | "trap" | "nearest" | "aoe")?,
}

local AbilityConfigs = {}
local Catalog: { [string]: Ability } = {}
local OrderList: { string } = {}

-- DEV cooldowns: clamp every ability's Cooldown to a tiny value so you can
-- spam-test abilities. On by default in Studio; controllable anywhere via the
-- Workspace attribute "AbilityDevCooldowns" (see resolveDevCooldown below).
-- Computed once at catalog load; this module is shared, so the server gate and the
-- client HUD ring use the same reduced value.
local DEV_COOLDOWN_DEFAULT = 0.5
local function resolveDevCooldown(): number?
	local attr = workspace:GetAttribute("AbilityDevCooldowns")
	-- Explicit override wins (works in any environment):
	--   false   -> off, even in Studio (use real cooldowns)
	--   true    -> default tiny cooldown
	--   number  -> that many seconds (0 = no cooldown at all)
	if attr == false then return nil end
	if attr == true then return DEV_COOLDOWN_DEFAULT end
	if typeof(attr) == "number" and attr >= 0 then return attr end
	-- No explicit override: on by default in Studio, off in a live game.
	if RunService:IsStudio() then return DEV_COOLDOWN_DEFAULT end
	return nil
end
local DEV_COOLDOWN = resolveDevCooldown()

local function tryLoad(child: ModuleScript): Ability?
	local ok, result = pcall(require, child)
	if not ok then
		warn(string.format("[AbilityConfigs] failed to load %q: %s", child.Name, tostring(result)))
		return nil
	end
	if type(result) ~= "table" then
		warn(string.format("[AbilityConfigs] %q did not return a table", child.Name))
		return nil
	end
	if type(result.Id) ~= "string" or #result.Id == 0 then
		warn(string.format("[AbilityConfigs] %q missing Id field", child.Name))
		return nil
	end
	if type(result.Cooldown) ~= "number" then
		warn(string.format("[AbilityConfigs] %q missing numeric Cooldown", child.Name))
		return nil
	end
	if DEV_COOLDOWN ~= nil then
		-- Never raise a cooldown, only shorten it for testing.
		result.Cooldown = math.min(result.Cooldown, DEV_COOLDOWN)
	end
	return result :: any
end

local function register(child: ModuleScript, adminOnly: boolean)
	local ability = tryLoad(child)
	if not ability then return end
	if Catalog[ability.Id] then
		warn(string.format("[AbilityConfigs] duplicate Id %q (from %q)", ability.Id, child.Name))
		return
	end
	if adminOnly then
		ability.AdminOnly = true
	end
	Catalog[ability.Id] = ability
	table.insert(OrderList, ability.Id)
end

for _, child in script:GetChildren() do
	if child:IsA("ModuleScript") then
		-- Direct children are normal, player-facing abilities.
		register(child, false)
	elseif child:IsA("Folder") and child.Name == "Admin" then
		-- Anything under Abilities/Admin is auto-flagged admin-only.
		for _, sub in child:GetChildren() do
			if sub:IsA("ModuleScript") then
				register(sub, true)
			end
		end
	end
end
table.sort(OrderList)

-- Aliases preserve compatibility with profiles saved under earlier ids.
local Aliases: { [string]: string } = {
	Boost = "NitroBoost",
}

local function resolve(id: string): string
	return Aliases[id] or id
end

function AbilityConfigs.get(id: string): Ability?
	return Catalog[resolve(id)]
end

function AbilityConfigs.exists(id: string): boolean
	return Catalog[resolve(id)] ~= nil
end

-- Every id in the catalog (player + admin-only). Use this where the caller is
-- already admin-gated (the admin panel) or for diagnostics.
function AbilityConfigs.allIds(): { string }
	return table.clone(OrderList)
end

-- True if `id` is an admin-only ability (lives under Abilities/Admin). The
-- server gate and the normal-player UI both branch on this.
function AbilityConfigs.isAdminOnly(id: string): boolean
	local cfg = Catalog[resolve(id)]
	return cfg ~= nil and cfg.AdminOnly == true
end

-- Target shape (defaults to "self"). Admin force-cast routing branches on this:
-- self/trap → owner becomes the victim; nearest/aoe → admin casts, effect on
-- the chosen victim via Karts.resolveOffensive.
function AbilityConfigs.shapeOf(id: string): string
	local cfg = Catalog[resolve(id)]
	return (cfg and cfg.Shape) or "self"
end

-- Player-facing ids only (admin-only abilities filtered out). Used by the K
-- dev menu and anything a normal player can equip.
function AbilityConfigs.playerIds(): { string }
	local out: { string } = {}
	for _, id in OrderList do
		if not Catalog[id].AdminOnly then
			table.insert(out, id)
		end
	end
	return out
end

-- Admin-only ids only. Used by the admin panel to render them as a separate
-- section from the normal roster.
function AbilityConfigs.adminIds(): { string }
	local out: { string } = {}
	for _, id in OrderList do
		if Catalog[id].AdminOnly then
			table.insert(out, id)
		end
	end
	return out
end

return AbilityConfigs
