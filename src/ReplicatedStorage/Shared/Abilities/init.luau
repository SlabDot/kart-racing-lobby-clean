--!strict
--@title: AbilityConfigs
--[[@description:
	Catalog loader for kart abilities. Each child ModuleScript is an ability
	descriptor (shape = the Ability type below), discovered at load and indexed by
	Id. To add one: drop a ModuleScript here returning the descriptor — no registry
	edits required.
]]

local RunService = game:GetService("RunService")

local Types = require(script.Parent.Kart:WaitForChild("Types"))

-- Threaded to OnActivated/OnServerActivated/Apply. `forcedVictimId` = admin
-- force-cast victim (nil on normal cast). `act` = ActivationContext snapshot of how
-- the ability was cast (input modifier + kart state), for context variants + combos.
export type ForceCtx = { forcedVictimId: number?, act: any? }

export type Ability = {
	Id: string,
	Name: string,
	Icon: string,
	Description: string,
	Cooldown: number,
	-- Optional driver-only mutation on success. 2nd arg = ActivationContext.
	Apply: ((state: Types.KartState, act: any?) -> ())?,
	-- Runs on every client when AbilityActivated multicasts (VFX, world props, local
	-- AoE). Absent -> a fallback colored-sphere burst is drawn.
	OnActivated: ((ownerId: number, abilityId: string, kartModel: Model?, ctx: ForceCtx?) -> ())?,
	-- Optional server-side gate, called in tryActivate BEFORE cooldown commits;
	-- returning false refuses without burning cooldown (e.g. Magnetizer needs a target).
	CanActivate: ((ownerId: number) -> (boolean, string?))?,
	-- Server-side, AFTER tryActivate succeeds + broadcast. Stamp Effects on kart
	-- Models here (keeps effect lifecycle off the per-client OnActivated VFX path).
	OnServerActivated: ((ownerId: number, ctx: ForceCtx?) -> ())?,
	-- Auto-set for any module under the `Admin/` subfolder. Never reach normal
	-- players (server gate rejects self-cast / dev-equip, hidden from K menu) but
	-- stay in the catalog so the client resolves their VFX on admin force-cast.
	AdminOnly: boolean?,
	-- Roster kill-switch. A disabled ability stays in the catalog (saved profiles
	-- and admin force-cast VFX keep resolving) but is hidden from every player
	-- surface (HUD dev panel, admin NORMAL list) and refused by the server gates
	-- (tryActivate, dev-equip, /grantability, /equipability). Loadout slots holding
	-- a disabled id are scrubbed to an enabled ability on profile load.
	Disabled: boolean?,
	-- How the ability picks targets; drives admin force-cast routing:
	--   "self" (default) — caster; force-cast makes X the caster.
	--   "trap"    — near the caster; force-cast drops it near X.
	--   "nearest" — caster's nearest opponent; force-cast hits X.
	--   "aoe"     — everyone around the caster; force-cast centres on X.
	-- Offensive shapes read forced-victim ctx via Karts.resolveOffensive.
	Shape: ("self" | "trap" | "nearest" | "aoe")?,
}

local AbilityConfigs = {}
local Catalog: { [string]: Ability } = {}
local OrderList: { string } = {}

-- DEV cooldowns: clamp every ability's Cooldown to a tiny value for spam-testing.
-- On by default in Studio; override anywhere via Workspace "AbilityDevCooldowns".
-- Computed once at load so the server gate and client HUD ring share the value.
local DEV_COOLDOWN_DEFAULT = 0.5
local function resolveDevCooldown(): number?
	local attr = workspace:GetAttribute("AbilityDevCooldowns")
	-- Explicit override wins: false = off (real cooldowns), true = default tiny,
	-- number = that many seconds (0 = none).
	if attr == false then return nil end
	if attr == true then return DEV_COOLDOWN_DEFAULT end
	if typeof(attr) == "number" and attr >= 0 then return attr end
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

-- Co-located doc modules (e.g. ARCHITECTURE.luau) return {} on purpose; skip them
-- so they don't warn as malformed, while still catching a real ability missing Id.
local NON_ABILITY_MODULES: { [string]: boolean } = { ARCHITECTURE = true }

for _, child in script:GetChildren() do
	if child:IsA("ModuleScript") and not NON_ABILITY_MODULES[child.Name] then
		register(child, false)
	elseif child:IsA("Folder") and child.Name == "Admin" then
		for _, sub in child:GetChildren() do
			if sub:IsA("ModuleScript") then
				register(sub, true)
			end
		end
	end
end
table.sort(OrderList)

-- Aliases keep profiles saved under earlier ids resolving.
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

-- Every id in the catalog (player + admin-only). For admin-gated callers / diagnostics.
function AbilityConfigs.allIds(): { string }
	return table.clone(OrderList)
end

function AbilityConfigs.isAdminOnly(id: string): boolean
	local cfg = Catalog[resolve(id)]
	return cfg ~= nil and cfg.AdminOnly == true
end

-- Disabled = parked roster entry; see the Disabled field doc above. Unknown ids
-- report disabled so callers can use this as a single "usable?" check.
function AbilityConfigs.isDisabled(id: string): boolean
	local cfg = Catalog[resolve(id)]
	return cfg == nil or cfg.Disabled == true
end

-- Target shape (defaults to "self"). See the Ability.Shape field for routing.
function AbilityConfigs.shapeOf(id: string): string
	local cfg = Catalog[resolve(id)]
	return (cfg and cfg.Shape) or "self"
end

-- Player-facing ids only (admin-only and disabled filtered out).
function AbilityConfigs.playerIds(): { string }
	local out: { string } = {}
	for _, id in OrderList do
		local cfg = Catalog[id]
		if not cfg.AdminOnly and not cfg.Disabled then
			table.insert(out, id)
		end
	end
	return out
end

-- Admin-only ids only.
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
