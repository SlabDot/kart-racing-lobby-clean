--!nonstrict
-- Audio: single-require facade for the audio stack.
--
-- Layout (flat .luau files grouped by role, no per-module init.luau bloat):
--   Audio/init.luau          (this file — the only thing consumers require)
--   Audio/Mixer.luau         SoundGroup tree: Master + Music/SFX/UI/Ambient/Voice
--   Audio/Playback/Music.luau   crossfaded playlist
--   Audio/Playback/SFX.luau     registered library, 2D + 3D one-shots
--   Audio/Playback/Stinger.luau musical cue that auto-ducks Music
--   Audio/Spatial/Ambient.luau  client-side zone soundscapes
--
-- local Audio = require(Packages.Audio)
--
-- Audio.init({                                   -- one-time boot wiring
--   sfxLibrary    = ReplicatedStorage.Sounds,    -- Folder of Sound templates
--   musicPlaylist = SoundService.Playlist,       -- Folder/array of Sound templates
--   musicShuffle  = true,
--   volumes       = { Music = 0.6, SFX = 1.0 },  -- initial bus volumes
--   preload       = { "Click", "Hover" },
-- })
--
-- Audio.play("Click")                            -- 2D SFX
-- Audio.playAt("Explosion", part)                -- 3D SFX
-- Audio.Music.play(); Audio.Music.skip()
-- Audio.Ambient.zone({ parts = {...}, sound = ... })
-- Audio.Stinger.play(template)
-- Audio.Mixer.set("Music", 0.4); Audio.Mixer.mute("SFX", true)

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Self     = Packages.Audio
local Mixer    = require(Self.Mixer)
local Music    = require(Self.Playback.Music)
local SFX      = require(Self.Playback.SFX)
local Stinger  = require(Self.Playback.Stinger)
local Ambient  = require(Self.Spatial.Ambient)

local Audio = {
	Mixer   = Mixer,
	Music   = Music,
	SFX     = SFX,
	Stinger = Stinger,
	Ambient = Ambient,
}

local _booted = false

function Audio.init(cfg)
	cfg = cfg or {}
	Mixer.init()

	if cfg.sfxLibrary then
		SFX.registerLibrary(cfg.sfxLibrary)
	end
	if cfg.musicPlaylist then
		local tracks = cfg.musicPlaylist
		if typeof(tracks) == "Instance" then
			local list = {}
			for _, child in ipairs(tracks:GetChildren()) do
				if child:IsA("Sound") then table.insert(list, child) end
			end
			tracks = list
		end
		Music.setPlaylist({ tracks = tracks, shuffle = cfg.musicShuffle == true })
	end
	if cfg.volumes then
		for name, v in pairs(cfg.volumes) do
			Mixer.set(name, v)
		end
	end
	if cfg.preload then
		SFX.preload(cfg.preload)
	end
	_booted = true
end

function Audio.isReady(): boolean
	return _booted
end

function Audio.play(name: string, opts)
	return SFX.play(name, opts)
end

function Audio.playAt(name: string, target: Instance, opts)
	return SFX.playAt(name, target, opts)
end

return Audio
