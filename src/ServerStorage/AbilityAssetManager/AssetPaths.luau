--!nonstrict
-- nonstrict: Studio plugin module; pure Instance navigation, no `plugin` global.
--@title: AssetPaths
--[[@description:
	Shared location / resolve helpers for the Ability Asset Manager plugin, mirroring
	Util/Assets.luau's path scheme (ReplicatedStorage.Assets.AbilityAssets.<id>.<Cat>.<Name>).

	Factored out of AssetManager.core so the core (scan/report) and the scaffold
	(stub creation) navigate the tree through ONE nil-safe implementation instead of
	each carrying its own copy. See Util/Assets.luau for the runtime path scheme.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AssetPaths = {}

-- ── locations (mirror Util/Assets.luau's scheme) ─────────────────────────────
local ASSETS_ROOT_PATH = { "Assets", "AbilityAssets" } -- under ReplicatedStorage
local ABILITIES_ROOT_PATH = { "Scripts", "Abilities" }  -- code to parse

-- The leaf categories under each ability folder.
AssetPaths.CATEGORIES = { "VFX", "Sounds", "Models" }

-- Walk a fixed array of child names from `root`, nil-safe at every hop.
local function resolvePathArray(root: Instance?, parts: { string }): Instance?
	local cur = root
	for _, p in parts do
		if not cur then return nil end
		cur = cur:FindFirstChild(p)
	end
	return cur
end

-- ReplicatedStorage.Assets.AbilityAssets (the asset tree root), or nil if absent.
function AssetPaths.assetsRoot(): Instance?
	return resolvePathArray(ReplicatedStorage, ASSETS_ROOT_PATH)
end

-- ReplicatedStorage.Shared.Abilities (the code to parse), or nil if absent.
function AssetPaths.abilitiesRoot(): Instance?
	return resolvePathArray(ReplicatedStorage, ABILITIES_ROOT_PATH)
end

-- AbilityAssets/<id> (the per-ability folder), or nil if either hop is absent.
function AssetPaths.idFolder(id: string): Instance?
	local root = AssetPaths.assetsRoot()
	if not root then return nil end
	return root:FindFirstChild(id)
end

-- AbilityAssets/<id>/Skins/<skinId>, or nil if any hop is absent.
function AssetPaths.skinFolder(id: string, skinId: string): Instance?
	return resolvePathArray(AssetPaths.idFolder(id), { "Skins", skinId })
end

-- Walk a "Cat/Name" or "Cat/Sub/Name" path (split on "/") from `start`, nil-safe.
function AssetPaths.resolveLeaf(start: Instance?, path: string): Instance?
	local cur = start
	for seg in string.gmatch(path, "[^/]+") do
		if not cur then return nil end
		cur = cur:FindFirstChild(seg)
	end
	return cur
end

return AssetPaths
