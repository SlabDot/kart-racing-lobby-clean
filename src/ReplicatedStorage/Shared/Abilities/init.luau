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

local Types = require(script.Parent.Kart:WaitForChild("Types"))

export type Ability = {
	Id: string,
	Name: string,
	Icon: string,
	Description: string,
	Cooldown: number,
	Apply: ((state: Types.KartState) -> ())?,
	OnActivated: ((ownerId: number, abilityId: string, kartModel: Model?) -> ())?,
	-- Optional server-side activation gate. Called inside tryActivate
	-- BEFORE the cooldown is committed; returning false refuses the
	-- activation with the given reason string. Use for abilities that
	-- need a valid target (e.g. Magnetizer requires someone in front)
	-- and shouldn't trigger cooldown on a no-op cast.
	CanActivate: ((ownerId: number) -> (boolean, string?))?,
	-- Called server-side AFTER tryActivate succeeds and AbilityActivated
	-- has been broadcast. Use to stamp Effects on kart Models (Magnetizer
	-- pull, slow, etc.) so the effect lifecycle isn't tangled with the
	-- per-client OnActivated VFX path.
	OnServerActivated: ((ownerId: number) -> ())?,
}

local AbilityConfigs = {}
local Catalog: { [string]: Ability } = {}
local OrderList: { string } = {}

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
	return result :: any
end

for _, child in script:GetChildren() do
	if child:IsA("ModuleScript") then
		local ability = tryLoad(child)
		if ability then
			if Catalog[ability.Id] then
				warn(string.format("[AbilityConfigs] duplicate Id %q (from %q)", ability.Id, child.Name))
			else
				Catalog[ability.Id] = ability
				table.insert(OrderList, ability.Id)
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

function AbilityConfigs.allIds(): { string }
	return table.clone(OrderList)
end

return AbilityConfigs
