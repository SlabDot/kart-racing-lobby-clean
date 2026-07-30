--!strict
--@title: SoundKit
--[[
	Resolves Sounds by name from ReplicatedStorage.Sounds.SoundLibrary. Never yields and
	returns nil when absent, so callers keep a procedural fallback (a library sound is an
	upgrade, not a hard dependency).

	  SoundKit.get("Car Idle")           -> Sound? (a clone the caller owns)
	  SoundKit.play("Coin", parent, 0.6) -> Sound? (cloned, parented, played, auto-cleaned)
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local Debris = game:GetService("Debris")

local SoundKit = {}

local LIBRARY_NAME = "SoundLibrary" -- under ReplicatedStorage.Sounds

local function libraryFolder(): Instance?
	local sounds = ReplicatedStorage:FindFirstChild("Sounds")
	return sounds and sounds:FindFirstChild(LIBRARY_NAME) or nil
end

-- Route through the "SFX" SoundGroup when it exists (SettingsController creates it), so the
-- SFX toggle can fade library sounds. Absent group = ungrouped, same as before.
local function sfxGroup(): SoundGroup?
	local g = SoundService:FindFirstChild("SFX")
	return (g and g:IsA("SoundGroup")) and g or nil
end

-- A CLONE of SoundLibrary/<name> (caller owns + parents it), or nil if missing / not a Sound.
-- Recursive so callers stay flat (`get("Open UI")`) while the library is organised into
-- category subfolders (UI/, Summon/, ...).
function SoundKit.get(name: string): Sound?
	local f = libraryFolder()
	local s = f and f:FindFirstChild(name, true)
	if s and s:IsA("Sound") then
		local clone = s:Clone()
		local grp = sfxGroup()
		if grp then
			clone.SoundGroup = grp
		end
		return clone
	end
	return nil
end

-- A bare Sound on `soundId`, routed like a library one. For a cue that has to be audible before
-- its library entry is authored — the caller still prefers `get` and reaches for this on nil.
function SoundKit.fromId(soundId: string): Sound
	local s = Instance.new("Sound")
	s.SoundId = soundId
	local grp = sfxGroup()
	if grp then
		s.SoundGroup = grp
	end
	return s
end

-- True if the library has a Sound named `name`.
function SoundKit.has(name: string): boolean
	local f = libraryFolder()
	local s = f and f:FindFirstChild(name, true)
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
