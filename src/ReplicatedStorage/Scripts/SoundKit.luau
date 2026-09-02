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
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")

local SoundKit = {}

local LIBRARY_NAME = "SoundLibrary" -- under ReplicatedStorage.Sounds
local SFX_GROUP_NAME = "SFX"

local function libraryFolder(): Instance?
	local sounds = ReplicatedStorage:FindFirstChild("Sounds")
	return sounds and sounds:FindFirstChild(LIBRARY_NAME) or nil
end

local cachedGroup: SoundGroup? = nil

-- The SFX bus every game sound belongs on, so one fader owns them all. CREATED here rather than
-- looked up: the settings panel used to be the only thing that made it, and anything that played
-- before that controller loaded — the engine idle loop above all, built once per spawn and then held
-- for the session — was born ungrouped and stayed deaf to the slider forever after.
-- Client only. A group made on the server replicates as a SECOND "SFX" under SoundService, and from
-- then on FindFirstChild picks one of the two: half the sounds route into the copy the player's
-- slider doesn't own. Server-made sounds are adopted client-side instead (Controllers/Audio/SfxBus).
function SoundKit.sfxGroup(): SoundGroup?
	if cachedGroup and cachedGroup.Parent then
		return cachedGroup
	end
	local g = SoundService:FindFirstChild(SFX_GROUP_NAME)
	if g and g:IsA("SoundGroup") then
		cachedGroup = g
		return g
	end
	if not RunService:IsClient() then
		return nil
	end
	local ng = Instance.new("SoundGroup")
	ng.Name = SFX_GROUP_NAME
	ng.Parent = SoundService
	cachedGroup = ng
	return ng
end

-- Put `inst` on the SFX bus, descendants included — an authored VFX rig or kart model carries its
-- Sounds inside it, and routing only the top instance is how those slipped past the slider.
-- A Sound that already has a group is left alone: that's Music, whose fader is separate.
function SoundKit.route(inst: Instance): Instance
	local grp = SoundKit.sfxGroup()
	if not grp then
		return inst
	end
	if inst:IsA("Sound") and inst.SoundGroup == nil then
		inst.SoundGroup = grp
	end
	for _, d in inst:GetDescendants() do
		if d:IsA("Sound") and d.SoundGroup == nil then
			d.SoundGroup = grp
		end
	end
	return inst
end

-- A CLONE of SoundLibrary/<name> (caller owns + parents it), or nil if missing / not a Sound.
-- Recursive so callers stay flat (`get("Open UI")`) while the library is organised into
-- category subfolders (UI/, Summon/, ...).
function SoundKit.get(name: string): Sound?
	local f = libraryFolder()
	local s = f and f:FindFirstChild(name, true)
	if s and s:IsA("Sound") then
		return SoundKit.route(s:Clone()) :: Sound
	end
	return nil
end

-- A bare Sound on `soundId`, routed like a library one. For a cue that has to be audible before
-- its library entry is authored — the caller still prefers `get` and reaches for this on nil.
function SoundKit.fromId(soundId: string): Sound
	local s = Instance.new("Sound")
	s.SoundId = soundId
	return SoundKit.route(s) :: Sound
end

-- True if the library has a Sound named `name`.
function SoundKit.has(name: string): boolean
	local f = libraryFolder()
	local s = f and f:FindFirstChild(name, true)
	return s ~= nil and s:IsA("Sound")
end

-- A dead or private id never fires Loaded, so the reap cannot wait on it forever.
local LOAD_GRACE = 10

-- Destroy a one-shot once it has actually FINISHED. TimeLength reads 0 until the asset streams in, so
-- a lifetime measured on a cold clone is always the floor: a clip longer than that was cut off mid-cue,
-- and every short one sat parented for the whole floor rather than its own length. So the clock starts
-- when the sound is ready. `speed` is the PlaybackSpeed it will run at, which is what decides how long
-- the clip takes.
function SoundKit.reap(sound: Sound, speed: number?)
	local function drop()
		Debris:AddItem(sound, math.max(sound.TimeLength / (speed or 1) + 0.25, 3))
	end
	if sound.IsLoaded then
		drop()
		return
	end
	local done = false
	local function once()
		if done then
			return
		end
		done = true
		drop()
	end
	sound.Loaded:Once(once)
	task.delay(LOAD_GRACE, once)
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
	SoundKit.reap(s)
	return s
end

return SoundKit
