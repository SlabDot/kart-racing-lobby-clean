--!nonstrict
-- Audio/Mixer: master mixer built on Roblox SoundGroups.
--
-- Sounds parented under a SoundGroup get their effective volume multiplied by
-- that group's Volume, which in turn nests under a Master group. This is the
-- Roblox-blessed way to wire a mixer — no per-sound tween bookkeeping needed.
--
-- Buses: Master, Music, SFX, UI, Ambient, Voice.
-- The non-Master buses are children of Master, so Mixer.set("Master", 0)
-- silences everything. Music/SFX/Ambient/UI/Voice resolve to a SoundGroup
-- callers can parent their Sound clones into.
--
-- local Mixer = require(Packages.Audio.Mixer)
-- Mixer.set("Music", 0.6)
-- Mixer.mute("SFX", true)
-- local group = Mixer.group("UI")   -- SoundGroup instance
-- Mixer.Changed:Connect(function(name, volume, muted) end)

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService      = game:GetService("SoundService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Signal   = require(Packages.Signal)

local Mixer = {}
Mixer.Changed = Signal.new()

local ROOT_NAME = "_AudioBus"
local BUSES = { "Music", "SFX", "UI", "Ambient", "Voice" }

local _state = {}  -- name -> { volume, muted, group }
local _root: SoundGroup? = nil

local function ensureGroup(name: string, parent: Instance): SoundGroup
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA("SoundGroup") then
		return existing
	end
	local g = Instance.new("SoundGroup")
	g.Name = name
	g.Volume = 1
	g.Parent = parent
	return g
end

local function ensureBuilt()
	if _root and _root.Parent then return end
	_root = ensureGroup(ROOT_NAME, SoundService)
	_state.Master = _state.Master or { volume = 1, muted = false, group = _root }
	_state.Master.group = _root
	for _, name in ipairs(BUSES) do
		local g = ensureGroup(name, _root)
		_state[name] = _state[name] or { volume = 1, muted = false, group = g }
		_state[name].group = g
		-- Restore last-known volume if the group was re-created (e.g. hot reload).
		g.Volume = _state[name].muted and 0 or _state[name].volume
	end
	_root.Volume = _state.Master.muted and 0 or _state.Master.volume
end

local function names(): { string }
	local out = { "Master" }
	for _, n in ipairs(BUSES) do table.insert(out, n) end
	return out
end

function Mixer.init()
	ensureBuilt()
end

function Mixer.group(name: string): SoundGroup
	ensureBuilt()
	local s = _state[name]
	assert(s, "Audio.Mixer: unknown bus '" .. tostring(name) .. "'")
	return s.group
end

function Mixer.set(name: string, volume: number)
	ensureBuilt()
	local s = _state[name]; assert(s, "Audio.Mixer: unknown bus '" .. tostring(name) .. "'")
	s.volume = math.clamp(volume, 0, 1)
	if not s.muted then s.group.Volume = s.volume end
	Mixer.Changed:Fire(name, s.volume, s.muted)
end

function Mixer.get(name: string): number
	ensureBuilt()
	local s = _state[name]; assert(s, "Audio.Mixer: unknown bus '" .. tostring(name) .. "'")
	return s.volume
end

function Mixer.mute(name: string, muted: boolean)
	ensureBuilt()
	local s = _state[name]; assert(s, "Audio.Mixer: unknown bus '" .. tostring(name) .. "'")
	s.muted = muted == true
	s.group.Volume = s.muted and 0 or s.volume
	Mixer.Changed:Fire(name, s.volume, s.muted)
end

function Mixer.isMuted(name: string): boolean
	ensureBuilt()
	return _state[name] and _state[name].muted == true or false
end

function Mixer.snapshot(): { [string]: { volume: number, muted: boolean } }
	ensureBuilt()
	local out = {}
	for _, n in ipairs(names()) do
		local s = _state[n]
		out[n] = { volume = s.volume, muted = s.muted }
	end
	return out
end

function Mixer.restore(snap: { [string]: { volume: number, muted: boolean } })
	ensureBuilt()
	for n, v in pairs(snap) do
		if _state[n] then
			Mixer.set(n, v.volume or 1)
			Mixer.mute(n, v.muted == true)
		end
	end
end

function Mixer.names(): { string }
	return names()
end

return Mixer
