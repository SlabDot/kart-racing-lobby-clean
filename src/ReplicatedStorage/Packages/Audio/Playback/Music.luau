--!nonstrict
-- Audio/Music: playlist runner with crossfade + ducking.
--
-- Music.setPlaylist({ tracks = SoundService.Playlist, shuffle = true })
-- Music.play()                          -- idempotent start
-- Music.skip():andThen(function() end)  -- crossfade to next
-- Music.duck(0.3, 1.5)                  -- duck to 30% over 1.5s (cinematics)
-- Music.unduck(0.8)                     -- restore over 0.8s
-- Music.Stopped:Connect(function() end)

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService      = game:GetService("SoundService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Audio    = Packages.Audio
local Signal   = require(Packages.Signal)
local Promise  = require(Packages.Promise)
local Motion   = require(Packages.Motion)
local Mixer    = require(Audio.Mixer)

local Music = {}

local CROSSFADE = 1.5
local RECENT_MEMORY = 3

local _playlist    = nil    -- { tracks = { Sound }, shuffle = bool }
local _running     = false
local _current     = nil    -- live clone in SoundService
local _index       = 0      -- last-played index for non-shuffle
local _recent      = {}     -- recent templates (avoid immediate repeats in shuffle)
local _volume      = 1
local _duck        = 1      -- multiplier (1 = no duck)
local _skipPromise = nil

Music.Stopped = Signal.new()
Music.TrackChanged = Signal.new()  -- (Sound clone)

local function effective(): number
	return _volume * _duck
end

local function rememberRecent(template: Sound)
	table.insert(_recent, template)
	while #_recent > RECENT_MEMORY do
		table.remove(_recent, 1)
	end
end

local function isRecent(template: Sound): boolean
	for _, t in ipairs(_recent) do
		if t == template then return true end
	end
	return false
end

local function pickNext(): Sound?
	local tracks = _playlist and _playlist.tracks
	if not tracks or #tracks == 0 then return nil end
	if _playlist.shuffle then
		-- Try a few random picks avoiding recents; if all are recent fall back.
		for _ = 1, 8 do
			local pick = tracks[math.random(1, #tracks)]
			if not isRecent(pick) then return pick end
		end
		return tracks[math.random(1, #tracks)]
	else
		_index = (_index % #tracks) + 1
		return tracks[_index]
	end
end

local function fadeOutAndDestroy(sound: Sound, secs: number)
	if not sound then return end
	Motion.tween(sound, { Volume = 0 }, secs):finally(function()
		if sound then sound:Destroy() end
	end)
end

local function startNext(fadeSecs: number?)
	local template = pickNext()
	if not template then
		_running = false; Music.Stopped:Fire(); return nil
	end
	rememberRecent(template)

	local secs = fadeSecs or CROSSFADE
	local newSound = template:Clone()
	newSound.Volume = 0
	newSound.SoundGroup = Mixer.group("Music")
	newSound.Parent = SoundService
	newSound:Play()
	local old = _current
	_current = newSound

	-- Auto-advance when the track ends naturally.
	newSound.Ended:Once(function()
		if _current == newSound and _running then startNext(CROSSFADE) end
	end)

	Motion.tween(newSound, { Volume = effective() }, secs)
	if old then fadeOutAndDestroy(old, secs) end
	Music.TrackChanged:Fire(newSound)
	return newSound
end

function Music.setPlaylist(opts)
	_playlist = {
		tracks  = opts.tracks or {},
		shuffle = opts.shuffle == true,
	}
	_index = 0
	_recent = {}
end

function Music.play()
	if _running then return end
	assert(_playlist, "Music.play: call setPlaylist first")
	_running = true
	startNext(CROSSFADE)
end

function Music.stop(fadeSecs: number?)
	_running = false
	local sound = _current
	_current = nil
	if sound then fadeOutAndDestroy(sound, fadeSecs or CROSSFADE) end
	Music.Stopped:Fire()
end

function Music.skip(fadeSecs: number?)
	if _skipPromise then return _skipPromise end
	assert(_playlist, "Music.skip: call setPlaylist first")
	_running = true
	local secs = fadeSecs or CROSSFADE
	_skipPromise = Promise.new(function(resolve)
		startNext(secs)
		task.delay(secs, function() _skipPromise = nil; resolve() end)
	end)
	return _skipPromise
end

function Music.setVolume(v: number, fadeSecs: number?)
	_volume = math.clamp(v, 0, 1)
	if _current then
		Motion.tween(_current, { Volume = effective() }, fadeSecs or 0.2)
	end
end

function Music.duck(level: number, secs: number?)
	_duck = math.clamp(level, 0, 1)
	if _current then
		Motion.tween(_current, { Volume = effective() }, secs or 1.0)
	end
end

function Music.unduck(secs: number?)
	_duck = 1
	if _current then
		Motion.tween(_current, { Volume = effective() }, secs or 1.0)
	end
end

function Music.current(): Sound?
	return _current
end

return Music
