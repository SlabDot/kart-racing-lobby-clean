--[[
	Assets — validated registry of ReplicatedStorage assets the game
	references at runtime.

	Pattern from andrewens/example-roblox-architecture: centralise asset
	paths in ONE place, validate them at boot, and surface a missing /
	wrong-typed asset as a friendly error before any gameplay code tries
	to use it.

	Usage:
	  local Assets = require(ReplicatedStorage.Scripts.Assets)
	  local prefab = Assets.Get("LittleLegend"):Clone()

	If the underlying instance is missing or has the wrong ClassName,
	the load-time validation prints a warning. Get() at runtime returns
	nil for a missing optional asset (`required = false`) so callers can
	provide a fallback.

	To add an asset:
	  1. Drop the instance into ReplicatedStorage (or wherever the path
	     points).
	  2. Add a row to ASSETS below.
	  3. Anyone needing it does `Assets.Get("YourKey")`.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Assets = {}

-- Asset declarations. `path` is a list of child names from the parent.
-- `class` is the expected ClassName (or a list to accept several).
-- `required = false` means a missing asset triggers a fallback at the
-- call site rather than a hard warning.
-- Asset instances live under ReplicatedStorage/Assets/, grouped by kind
-- (Objects/, UI/, VFX/). Paths below start from ReplicatedStorage.
local ASSETS = {
	LittleLegend = {
		path = { "Assets", "Objects", "LittleLegend" },
		class = "Model",
		required = false,
		notes = "On-podium avatar prefab. ArenaSeats falls back to a built-in cube if missing.",
	},
	-- Future entries land here. Examples that we'll probably add:
	-- HexTileMesh   = { path = { "Assets", "Objects", "HexTileMesh" }, class = "MeshPart", required = false },
	-- LegendStyles  = { path = { "Assets", "Objects", "LegendStyles" }, class = "Folder", required = false },
}

local cache = {}      -- [key] = Instance (after first resolve)
local warned = {}     -- [key] = true (so we warn once per key)

local function resolveFromParent(parent, path)
	local node = parent
	for _, name in ipairs(path) do
		if not node then return nil end
		node = node:FindFirstChild(name)
	end
	return node
end

local function matchesClass(inst, class)
	if type(class) == "string" then
		return inst:IsA(class)
	end
	for _, c in ipairs(class) do
		if inst:IsA(c) then return true end
	end
	return false
end

-- Resolve and validate one asset. Cached after first success.
function Assets.Get(key)
	local cached = cache[key]
	if cached and cached.Parent then return cached end

	local spec = ASSETS[key]
	if not spec then
		if not warned[key] then
			warn(("[Assets] Unknown key '%s' — add a row to ASSETS in Assets.lua."):format(key))
			warned[key] = true
		end
		return nil
	end

	local inst = resolveFromParent(ReplicatedStorage, spec.path)
	if not inst then
		if spec.required and not warned[key] then
			warn(("[Assets] Required asset '%s' missing at ReplicatedStorage.%s"):format(
				key, table.concat(spec.path, ".")))
			warned[key] = true
		end
		return nil
	end

	if spec.class and not matchesClass(inst, spec.class) then
		if not warned[key] then
			local expected = type(spec.class) == "table" and table.concat(spec.class, "/") or spec.class
			warn(("[Assets] '%s' is a %s, expected %s"):format(key, inst.ClassName, expected))
			warned[key] = true
		end
		return nil
	end

	cache[key] = inst
	return inst
end

-- Boot-time validation. Walks ASSETS and warns about every required
-- entry that's missing. Optional entries are checked lazily on first
-- Get() — they don't pollute the boot log if the game ships without
-- the optional prefabs.
function Assets.Validate()
	local missing = 0
	for key, spec in pairs(ASSETS) do
		if spec.required then
			if not Assets.Get(key) then
				missing = missing + 1
			end
		end
	end
	if missing == 0 then
		print(("[Assets] %d required, all present."):format(0))
	end
end

return Assets
