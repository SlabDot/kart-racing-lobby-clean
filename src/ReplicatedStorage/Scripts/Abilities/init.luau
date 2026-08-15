--!strict
--@title: AbilityConfigs
--[[@description:
	Catalog loader: each child ModuleScript returns an Ability descriptor, indexed
	by Id. Add one by dropping a module in this folder.
]]

local RunService = game:GetService("RunService")

local Types = require(script.Parent.Kart:WaitForChild("Types"))

export type ForceCtx = { forcedVictimId: number?, act: any? }

export type Ability = {
	Id: string,
	Name: string,
	Icon: string,
	-- Optional Roblox image asset ("rbxassetid://…"); UI prefers it and falls back to the Icon emoji.
	Image: string?,
	Description: string,
	Cooldown: number,
	-- The DECLARED cooldown, before the Studio dev clamp below. Set by the loader, not by a module.
	-- Anything sizing its own cadence off "how often can this really be cast" wants this, not
	-- Cooldown — a bot pacing itself by the clamped value machine-guns in Studio only.
	BaseCooldown: number?,
	-- How long the ability stays IN USE after the press (an armed launcher, a running buff). The
	-- recharge starts when this window ends, not at the press, so "cooldown" always means "time since
	-- it finished". Absent/0 = the recharge starts at the press, as it always did.
	ActiveSeconds: number?,
	-- The ability ENDS ITSELF and says so (AbilityService.reportFinished), for windows whose real
	-- length isn't knowable at cast — a launcher that spends its ammo in 3s instead of timing out at
	-- 20. ActiveSeconds is then the worst case, and a report can only bring the recharge FORWARD.
	ReportsFinish: boolean?,
	-- Driver-only state mutation on success.
	Apply: ((state: Types.KartState, act: any?) -> ())?,
	-- Every client: VFX / props / local AoE. Absent -> fallback sphere burst.
	OnActivated: ((ownerId: number, abilityId: string, kartModel: Model?, ctx: ForceCtx?) -> ())?,
	-- Server gate before cooldown commits; false refuses without burning it.
	CanActivate: ((ownerId: number) -> (boolean, string?))?,
	-- Server-side, after success + broadcast. Stamp Effects on kart Models here.
	OnServerActivated: ((ownerId: number, ctx: ForceCtx?) -> ())?,
	-- Auto-set for Admin/ modules: refused for players, kept for force-cast VFX.
	AdminOnly: boolean?,
	-- Roster kill-switch: kept in the catalog but hidden from players and gated off.
	Disabled: boolean?,
	-- Admin force-cast routing: "self" (default) | "trap" | "nearest" | "aoe".
	Shape: ("self" | "trap" | "nearest" | "aoe")?,
	-- Co-located Garage preview: plays a tailored effect on the showroom kart. Client-only (run by
	-- AbilityPreviews); `kit` is the bound PreviewKit, `ctx` = { color, shape, setOffset }.
	Preview: ((kart: Model, kit: any, ctx: any) -> ())?,
}

local AbilityConfigs = {}
local Catalog: { [string]: Ability } = {}
local OrderList: { string } = {}

-- Clamp every Cooldown to a tiny value for spam-testing. On by default in Studio;
-- override via Workspace "AbilityDevCooldowns" (false = off, true = default, number = seconds).
local DEV_COOLDOWN_DEFAULT = 0.5
local function resolveDevCooldown(): number?
	local attr = workspace:GetAttribute("AbilityDevCooldowns")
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
	result.BaseCooldown = result.Cooldown
	if DEV_COOLDOWN ~= nil then
		result.Cooldown = math.min(result.Cooldown, DEV_COOLDOWN)
		-- Clamped too, or spam-testing an ability would still sit out its whole in-use window.
		if type(result.ActiveSeconds) == "number" then
			result.ActiveSeconds = math.min(result.ActiveSeconds, DEV_COOLDOWN)
		end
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

-- Doc-only modules return {} on purpose; skip them so they don't warn as malformed.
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

function AbilityConfigs.allIds(): { string }
	return table.clone(OrderList)
end

function AbilityConfigs.isAdminOnly(id: string): boolean
	local cfg = Catalog[resolve(id)]
	return cfg ~= nil and cfg.AdminOnly == true
end

-- Unknown ids report disabled, so this doubles as a "usable?" check.
function AbilityConfigs.isDisabled(id: string): boolean
	local cfg = Catalog[resolve(id)]
	return cfg == nil or cfg.Disabled == true
end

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

-- What a picker should LIST for someone holding `owned`: the player-facing roster, plus anything they
-- actually own that isn't in it. An admin ability can only enter a profile by being handed over
-- (AdminGifts), so ownership is the licence -- and a gift nothing renders is a gift that never arrived.
function AbilityConfigs.visibleIds(owned: { string }?): { string }
	local out = AbilityConfigs.playerIds()
	for _, id in (owned or {}) do
		local cfg = if type(id) == "string" then Catalog[resolve(id)] else nil
		if cfg and not cfg.Disabled and not table.find(out, cfg.Id) then
			table.insert(out, cfg.Id)
		end
	end
	return out
end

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
