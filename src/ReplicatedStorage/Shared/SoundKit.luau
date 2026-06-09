--!strict
--@title: SoundKit
--[[
	Runtime accessor for the loose sound library at ReplicatedStorage.Shared.SoundLibrary
	(authored by the AbilityAssetManager "Fill Sounds" action from SoundManifest). This is
	the kart / race / UI counterpart to Abilities/Util/Assets: resolve a Sound by its
	descriptive name, never yield, and return nil when it's absent so callers keep a
	procedural fallback — a library sound is an upgrade, never a hard dependency.

	  SoundKit.get("Car Idle")           -> Sound? (a clone the caller owns)
	  SoundKit.play("Coin", parent, 0.6) -> Sound? (cloned, parented, played, auto-cleaned)
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Debris = game:GetService("Debris")

local SoundKit = {}

local LIBRARY_NAME = "SoundLibrary" -- under ReplicatedStorage.Shared

local function libraryFolder(): Instance?
	local shared = ReplicatedStorage:FindFirstChild("Shared")
	return shared and shared:FindFirstChild(LIBRARY_NAME) or nil
end

-- A CLONE of SoundLibrary/<name> (caller owns + parents it), or nil if missing / not a Sound.
function SoundKit.get(name: string): Sound?
	local f = libraryFolder()
	local s = f and f:FindFirstChild(name)
	if s and s:IsA("Sound") then
		return s:Clone()
	end
	return nil
end

-- True if the library has a Sound named `name`.
function SoundKit.has(name: string): boolean
	local f = libraryFolder()
	local s = f and f:FindFirstChild(name)
	return s ~= nil and s:IsA("Sound")
end

-- Clone <name>, parent + play it, auto-clean when it finishes. Nil if missing (the
-- caller can then fall back). `volume` overrides the authored default if given.
function SoundKit.play(name: string, parent: Instance, volume: number?): Sound?
	local s = SoundKit.get(name)
	if not s then
		return nil
	end
	if volume ~= nil then
		s.Volume = volume
	end
	s.Parent = parent
	s:Play()
	Debris:AddItem(s, math.max(s.TimeLength + 0.25, 5))
	return s
end

return SoundKit
