--!strict
--@title: Abilities.Util.Assets
--[[
	Asset loader for ability VFX / Models / Sounds.

	Layout: ReplicatedStorage.Shared.AbilityAssets.<AbilityId>.<Category>.<Name>
	  Category is one of "VFX", "Models", "Sounds" (free-form — anything
	  the ability puts under its folder works).
	  Each leaf is a Studio-authored Instance (ParticleEmitter rig parented
	  to a Part, a Model, a Sound). The loader clones it so callers can
	  Destroy freely.

	Design choices:
	  * Lookup is by ability Id, so a new ability gets its folder by
	    convention (no registry edits).
	  * Returns nil when an asset is missing. Abilities are expected to
	    keep their procedural fallback VFX in place — assets are an
	    upgrade, not a hard requirement. This lets artists drop assets in
	    incrementally without breaking the build.
	  * No yields. Uses FindFirstChild walks, never WaitForChild, so a
	    missing asset is detected immediately and the fallback runs.

	API:
	  Assets.get(abilityId, "VFX/Burst")            -> Instance? (clone)
	  Assets.get(abilityId, "VFX/Burst", skinId)    -> tries Skins/<skinId>/<path> first
	  Assets.has(abilityId, "Sounds/Pop")           -> boolean
	  Assets.getFolder(abilityId, "VFX")            -> Folder? (live; do not mutate)

	Skin resolution:
	  Each ability folder may contain a `Skins/<skinId>/...` subtree
	  mirroring the root layout. When a skinId is supplied, the loader
	  resolves `Skins/<skinId>/<path>` first, then falls back to
	  `<path>` (the default look), then to nil (procedural). This lets
	  a skin override only the slots it cares about and inherit the
	  rest from the default.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Assets = {}

-- Used only by playSoundWithFallback below. VFX has no requires of its own, so
-- this sibling require introduces no dependency cycle.
local VFX = require(script.Parent.VFX)

local ROOT_NAME = "AbilityAssets"

local function getRoot(): Instance?
	local shared = ReplicatedStorage:FindFirstChild("Shared")
	if not shared then return nil end
	return shared:FindFirstChild(ROOT_NAME)
end

local function resolveByPath(parent: Instance, path: string): Instance?
	local cur: Instance = parent
	for segment in string.gmatch(path, "[^/]+") do
		local nxt = cur:FindFirstChild(segment)
		if not nxt then return nil end
		cur = nxt
	end
	return cur
end

-- Resolve the live (unclonsed) Instance at AbilityAssets/<id>/<path>,
-- trying the skin overlay first if `skinId` is supplied. Returns nil
-- when no overlay and no default exists.
local function resolveSkinned(abilityId: string, path: string, skinId: string?): Instance?
	local root = getRoot()
	if not root then return nil end
	local abilityFolder = root:FindFirstChild(abilityId)
	if not abilityFolder then return nil end
	if skinId and #skinId > 0 then
		local skinned = resolveByPath(abilityFolder, "Skins/" .. skinId .. "/" .. path)
		if skinned then return skinned end
	end
	return resolveByPath(abilityFolder, path)
end

-- Returns a CLONE of the asset at AbilityAssets/<abilityId>/<path>. The
-- caller owns the clone (parent it, Destroy it, etc.). Nil if missing.
-- If `skinId` is supplied, the Skins/<skinId>/ overlay wins.
function Assets.get(abilityId: string, path: string, skinId: string?): Instance?
	local found = resolveSkinned(abilityId, path, skinId)
	if not found then return nil end
	return found:Clone()
end

function Assets.has(abilityId: string, path: string, skinId: string?): boolean
	return resolveSkinned(abilityId, path, skinId) ~= nil
end

-- Returns the LIVE folder (not a clone). Useful for iterating a category
-- (e.g. "give me every model under Models/" to drop randomly). Do not
-- reparent or destroy the returned folder.
function Assets.getFolder(abilityId: string, path: string?): Folder?
	local root = getRoot()
	if not root then return nil end
	local abilityFolder = root:FindFirstChild(abilityId)
	if not abilityFolder then return nil end
	local target: Instance = abilityFolder
	if path and #path > 0 then
		local r = resolveByPath(abilityFolder, path)
		if not r then return nil end
		target = r
	end
	return if target:IsA("Folder") then target :: Folder else nil
end

-- Convenience: clones a Sound under AbilityAssets/<id>/Sounds/<name>,
-- parents it to `parent`, plays it, and schedules destruction. Falls
-- back to a no-op when the sound asset is missing. Returns the Sound or
-- nil so callers can hook .Ended if needed.
function Assets.playSound(abilityId: string, name: string, parent: Instance, volume: number?, skinId: string?): Sound?
	local clone = Assets.get(abilityId, "Sounds/" .. name, skinId)
	if not clone or not clone:IsA("Sound") then return nil end
	if volume then clone.Volume = volume end
	clone.Parent = parent
	clone:Play()
	local Debris = game:GetService("Debris")
	Debris:AddItem(clone, math.max(clone.TimeLength + 0.25, 5))
	return clone
end

-- Asset-first sound with a raw-id fallback: play the authored Sounds/<name>
-- asset; if it's missing, play `fallbackId` on the same parent at the same (or
-- an override) volume. Collapses the `if not Assets.playSound(...) then
-- VFX.playSound(...) end` block every ability hand-wrote. Returns the asset
-- Sound (or nil if the fallback was used).
function Assets.playSoundWithFallback(abilityId: string, name: string, parent: Instance, volume: number, fallbackId: string, fallbackVolume: number?, skinId: string?): Sound?
	local s = Assets.playSound(abilityId, name, parent, volume, skinId)
	if not s then
		VFX.playSound(parent, fallbackId, fallbackVolume or volume)
	end
	return s
end

-- Clones the VFX template under AbilityAssets/<id>/VFX/<name> and
-- parents it to `parent` at `cframe` (if the clone has a PrimaryPart or
-- is itself a BasePart). Auto-cleans after `lifetime` seconds. Returns
-- the clone or nil if the asset is missing — caller draws procedural
-- fallback in that branch.
function Assets.spawnVFX(abilityId: string, name: string, parent: Instance, cframe: CFrame, lifetime: number, skinId: string?): Instance?
	local clone = Assets.get(abilityId, "VFX/" .. name, skinId)
	if not clone then return nil end
	if clone:IsA("BasePart") then
		clone.CFrame = cframe
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
	elseif clone:IsA("Model") then
		if clone.PrimaryPart then
			clone:PivotTo(cframe)
		end
	elseif clone:IsA("Attachment") then
		clone.WorldCFrame = cframe
	end
	clone.Parent = parent
	local Debris = game:GetService("Debris")
	Debris:AddItem(clone, lifetime)
	return clone
end

return Assets
