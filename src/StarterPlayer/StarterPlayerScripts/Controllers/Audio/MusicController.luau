--!strict
--@title: MusicController
--[[@description:
	Client music manager. Listens to the RoundPhase broadcast and keeps the track
	set mapped in Config.MusicConfig playing for the current phase: same set
	across a transition keeps the song going, a different set volume-crossfades.
	A race set only plays while the player is IN the race (zone Match or Spectate); leaving one
	falls back to the lobby set whether or not a closing phase ever arrives.
	Tracks resolve from Shared.SoundLibrary by name (SoundKit) or from raw
	"rbxassetid://" entries; an unresolvable set just stays silent (music is an
	upgrade, never a dependency). All Sounds route through one SoundService
	"Music" SoundGroup, whose level follows the ACTIVE set's category
	(MusicConfig.SetCategory -- lobby music and race music have their own slider).
	The last MusicConfig.FinaleLeadTime
	seconds of a race, and all of overtime, crossfade to FinaleSet at a louder level.

	API (for a future settings menu):
		MusicController:SetVolume(category: string, scale: number)  -- 0..1 level for "lobby" / "game"
		MusicController:SetMuted(muted: boolean)
		MusicController:SetSilenced(key, on, fadeTime)  -- area hold: fades the group out, track keeps running
		MusicController:SetAreaSet(key, setName?)       -- area music: this set beats the phase's until released
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local SoundKit = require(Shared.SoundKit)
local PlayerState = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("PlayerState"))
local Enums = require(Shared.Enums)
local MusicConfig = require(Config.MusicConfig)
local Log = require(ReplicatedStorage.Scripts.Log)

local MusicController = {}

local musicGroup: SoundGroup
local currentSetName: string? = nil
local currentSound: Sound? = nil
local currentTrackIndex = 0
local endedConn: RBXScriptConnection? = nil
-- Generation token: every set change bumps it so stale Ended/fade callbacks
-- from the previous set can't advance or stop the new one.
local generation = 0
local muted = false
-- Areas that want the music out of the way while they own the screen (the garage). Keyed rather than
-- a boolean so two of them can overlap and the second one leaving doesn't unsilence for the first.
local silencers: { [string]: true } = {}
local silenced = false
local groupTween: Tween? = nil
local warnedSets: { [string]: boolean } = {}
local finale = false
-- Bumped by every race phase, so a scheduled finale from a race that already ended can't fire into
-- the next one.
local finaleToken = 0

local function fadeInfo(): TweenInfo
	return TweenInfo.new(MusicConfig.CrossfadeTime, Enum.EasingStyle.Linear)
end

local categoryVolume: { [string]: number } = {}

local function categoryFor(setName: string?): string
	local c = if setName then MusicConfig.SetCategory[setName] else nil
	return c or MusicConfig.DefaultCategory
end

local function setScale(setName: string?): number
	local scale = if setName then (MusicConfig.SetVolumeScale or {})[setName] else nil
	return if type(scale) == "number" then scale else 1
end

local function groupVolume(): number
	if muted or silenced then
		return 0
	end
	local scale = if finale then (MusicConfig.FinaleVolumeScale or 1) else 1
	local level = categoryVolume[categoryFor(currentSetName)] or MusicConfig.Volume
	return math.clamp(level * scale * setScale(currentSetName), 0, 1)
end

-- A fade left running would keep writing Volume over whatever a later call set, so every apply cancels
-- the one before it — leaving a garage mid fade-out has to win, not queue behind it.
local function applyGroupVolume(fade: (boolean | number)?)
	if not musicGroup then
		return
	end
	if groupTween then
		groupTween:Cancel()
		groupTween = nil
	end
	local seconds = if type(fade) == "number" then fade elseif fade then MusicConfig.CrossfadeTime else 0
	if seconds <= 0 then
		musicGroup.Volume = groupVolume()
		return
	end
	local t = TweenService:Create(musicGroup, TweenInfo.new(seconds, Enum.EasingStyle.Sine), {
		Volume = groupVolume(),
	})
	groupTween = t
	t.Completed:Once(function()
		if groupTween == t then
			groupTween = nil
		end
	end)
	t:Play()
end

-- Resolve one config entry to an owned, unparented Sound (nil if unplayable).
local function resolveTrack(entry: string): Sound?
	if type(entry) ~= "string" then
		return nil
	end
	if entry:match("^rbxassetid://") then
		local s = Instance.new("Sound")
		s.SoundId = entry
		s.Volume = MusicConfig.DefaultTrackVolume
		return s
	end
	return SoundKit.get(entry)
end

local sessionStart = os.clock()

local function entryName(entry: any): string
	if type(entry) == "table" then
		return entry.track
	end
	return entry
end

-- Per-entry level for a track mastered hotter (or quieter) than the rest of its set. nil keeps the
-- resolved sound as-is: the SoundLibrary authored volume, or DefaultTrackVolume for a raw id.
local function entryVolume(entry: any): number?
	if type(entry) == "table" and type(entry.volume) == "number" then
		return entry.volume
	end
	return nil
end

-- A staged entry ({ track =, after = seconds }) joins the rotation only once the session is that
-- old: a played track's decoded audio stays resident, so early sessions pay for one track, not all.
local function entryReady(entry: any): boolean
	if type(entry) == "table" and type(entry.after) == "number" then
		return os.clock() - sessionStart >= entry.after
	end
	return true
end

-- Play order for this pick: eligible indices, shuffled (or rotated from the current index), never
-- opening on the track that just played when there is any alternative.
local function pickOrder(tracks: { any }): { number }
	local order: { number } = {}
	for i, entry in tracks do
		if entryReady(entry) then
			table.insert(order, i)
		end
	end
	if #order == 0 then
		return { 1 }
	end
	if MusicConfig.Shuffle then
		for i = #order, 2, -1 do
			local j = math.random(i)
			order[i], order[j] = order[j], order[i]
		end
		if #order > 1 and order[1] == currentTrackIndex then
			order[1], order[2] = order[2], order[1]
		end
	else
		local startPos = 1
		for pos, i in order do
			if i > currentTrackIndex then
				startPos = pos
				break
			end
		end
		local rotated: { number } = {}
		for k = 0, #order - 1 do
			table.insert(rotated, order[((startPos - 1 + k) % #order) + 1])
		end
		order = rotated
	end
	return order
end

-- On their way out. A crossfade is the ONE moment two tracks may be audible, so a second switch inside
-- CrossfadeTime cuts the first one dead instead of stacking a third voice.
local fading: { [Sound]: true } = {}

local function drop(sound: Sound)
	fading[sound] = nil
	sound:Stop()
	sound:Destroy()
end

local function fadeOutAndStop(sound: Sound)
	for other in fading do
		drop(other)
	end
	fading[sound] = true
	local tween = TweenService:Create(sound, fadeInfo(), { Volume = 0 })
	tween.Completed:Once(function()
		if fading[sound] then
			drop(sound)
		end
	end)
	tween:Play()
end

-- Where a set was when an AREA took the music off it (the garage opening over the lobby). Coming back
-- to the song a minute in is what makes the two rooms read as one place; only an area handoff stamps
-- this, so a race still opens its set on the downbeat.
local resumeAt: { [string]: { index: number, position: number } } = {}

local function stashResume()
	local sound = currentSound
	if sound and currentSetName and currentTrackIndex > 0 then
		resumeAt[currentSetName] = { index = currentTrackIndex, position = sound.TimePosition }
	end
end

-- A TimePosition written before the asset has streamed in is thrown away when it lands, so a resume
-- onto a cold track has to be applied a second time, and clamped: the set may have been edited to a
-- shorter track since.
local function seek(sound: Sound, position: number)
	local function apply()
		local len = sound.TimeLength
		sound.TimePosition = if len > 0 then math.min(position, math.max(len - 0.5, 0)) else position
	end
	apply()
	if not sound.IsLoaded then
		sound.Loaded:Once(function()
			if sound.Parent then
				apply()
			end
		end)
	end
end

-- ONE VOICE. `currentSound` plus whatever is mid-crossfade is the whole of the music we own; any other
-- Sound on the group is an orphan -- a switch interrupted mid-fade, a track from a client reloaded in
-- Studio -- and every race set is natively Looped, so it would play under the new one for the rest of
-- the session with nothing left holding a reference to stop it.
local function stopOrphans()
	for _, inst in SoundService:GetChildren() do
		if inst:IsA("Sound") and inst ~= currentSound and not fading[inst] and inst.SoundGroup == musicGroup then
			inst:Stop()
			inst:Destroy()
		end
	end
end

local playTrack -- forward decl: playTrack and the Ended advance recurse

playTrack = function(setName: string)
	local tracks = MusicConfig.Sets[setName]
	if not tracks or #tracks == 0 then
		return
	end

	-- Try every track once, starting from the shuffled pick, so one bad entry
	-- doesn't silence a set that has playable siblings.
	local myGen = generation
	-- A one-track set loops NATIVELY instead of restarting through Ended. The restart path rebuilds
	-- the Sound and fades it up from silence over CrossfadeTime, which lands as a hole in the music --
	-- and every race track is shorter than a race (Forest is 72s against 120s + 30s of overtime), so
	-- that hole reliably fell in the final stretch. Multi-track sets still advance on Ended, which is
	-- what makes them shuffle -- and what lets a staged sibling join once its window opens.
	local loopSingle = #tracks == 1
	stopOrphans()
	-- Consumed on the way in: a resume belongs to the handoff that stamped it, not to every later visit.
	local resume = resumeAt[setName]
	resumeAt[setName] = nil
	local order = pickOrder(tracks)
	if resume and tracks[resume.index] then
		table.insert(order, 1, resume.index)
	end
	for _, tryIdx in order do
		local entry = tracks[tryIdx]
		local sound = resolveTrack(entryName(entry))
		if sound then
			currentTrackIndex = tryIdx
			local targetVolume = entryVolume(entry) or sound.Volume
			sound.Volume = 0
			sound.Looped = loopSingle
			sound.SoundGroup = musicGroup
			sound.Name = `Music_{setName}_{tryIdx}`
			sound.Parent = SoundService
			sound:Play()
			if resume and tryIdx == resume.index then
				seek(sound, resume.position)
			end
			TweenService:Create(sound, fadeInfo(), { Volume = targetVolume }):Play()
			currentSound = sound
			if not loopSingle then
				endedConn = sound.Ended:Once(function()
					sound:Destroy()
					if generation == myGen then
						currentSound = nil
						playTrack(setName)
					end
				end)
			end
			return
		end
	end
	if not warnedSets[setName] then
		warnedSets[setName] = true
		warn(`[MusicController] no playable track in set '{setName}' (SoundLibrary missing entries?); staying silent`)
	end
end

-- BOOT GATE ------------------------------------------------------------------
-- Nothing plays under the boot loading screen. The logo intro has its own pacing, and a track coming
-- up behind a black overlay reads as the game already running without you.
--
-- Phase changes that land during the intro are REMEMBERED, not dropped: a player joining
-- mid-Intermission still hears the right set the moment the screen lifts, rather than silence until
-- the next phase change. `currentSetName` is deliberately left alone while gated, so the deferred
-- switch isn't swallowed by the no-op check below.
local BOOT_ATTR = "BootScreenDone" -- stamped by ReplicatedFirst/LoadingScreen once the overlay is gone
local BOOT_FAILSAFE = 35 -- longer than that screen's own 30s failsafe, so normal completion wins

local booted = false
local pendingSet: string? = nil
local hasPending = false

local switchToSet -- forward declaration: releaseBoot replays through it

local function releaseBoot()
	if booted then
		return
	end
	booted = true
	if hasPending then
		local wanted = pendingSet
		pendingSet, hasPending = nil, false
		switchToSet(wanted)
	end
end

function switchToSet(setName: string?)
	if not booted then
		pendingSet, hasPending = setName, true
		return
	end
	if setName == currentSetName then
		return
	end
	local categoryChanged = categoryFor(setName) ~= categoryFor(currentSetName)
	currentSetName = setName
	if categoryChanged then
		applyGroupVolume(true) -- the new set answers to the other slider; ride it in on the crossfade
	end
	generation += 1
	currentTrackIndex = 0
	if endedConn then
		endedConn:Disconnect()
		endedConn = nil
	end
	if currentSound then
		fadeOutAndStop(currentSound)
		currentSound = nil
	end
	if setName then
		playTrack(setName)
	else
		stopOrphans()
	end
end

-- Resolve which set a phase should play. Race phases (Countdown/Racing/PostRace) prefer the
-- map-specific set keyed off payload.data.mapName, falling back to the plain PhaseSets
-- entry when the map has no dedicated music.
local function setForPhase(phase: string, data: any): string?
	if MusicConfig.RacePhases and MusicConfig.RacePhases[phase] then
		local mapName = if type(data) == "table" then data.mapName else nil
		local mapSet = mapName and MusicConfig.MapSets and MusicConfig.MapSets[mapName]
		if mapSet and MusicConfig.Sets[mapSet] then
			return mapSet
		end
	end
	return MusicConfig.PhaseSets[phase]
end

-- Two set names that resolve to the same tracks (the Forest map races to the finale song already)
-- must not "switch": that would restart the song for the last 30 seconds. Only the level lifts.
local function sameTracks(a: string?, b: string?): boolean
	if a == b then
		return true
	end
	local ta = if a then MusicConfig.Sets[a] else nil
	local tb = if b then MusicConfig.Sets[b] else nil
	if not (ta and tb) or #ta ~= #tb then
		return false
	end
	for i, entry in ta do
		if entryName(tb[i]) ~= entryName(entry) then
			return false
		end
	end
	return true
end

-- THE PHASE STREAM HAS NO PACKET FOR LEAVING. Teardown's Intermission reaches the roster only, and a
-- spectator is never on it -- they are handed PostRace/RaceOvertime and then nothing -- so a race set
-- (single-track, natively looped) played over the lobby for the rest of the session. The zone is the
-- truth the phase can miss, same authority LightingController uses to drop the arena look.
local phaseSet: string? = nil
local hasPhase = false

local function inRace(): boolean
	local zone = PlayerState.get()
	return zone == PlayerState.Zone.Match or zone == PlayerState.Zone.Spectate
end

-- An area that owns the screen can own the music with it (the garage): its set beats whatever the
-- phase asks for, and leaving hands the phase back. One holder, not a key set like `silencers` --
-- two areas cannot both own the room, and the second one in wins.
local areaSet: string? = nil
local areaKey: string? = nil

local function applyPhaseSet()
	if areaSet then
		switchToSet(areaSet)
		return
	end
	switchToSet(if inRace() and hasPhase then phaseSet else MusicConfig.PhaseSets.Intermission)
end

local function enterFinale()
	if finale or not inRace() then
		return
	end
	finale = true
	local set = MusicConfig.FinaleSet
	if set and MusicConfig.Sets[set] and not sameTracks(currentSetName, set) then
		phaseSet = set -- so a re-apply doesn't restart the race track over the finale
		switchToSet(set)
	end
	applyGroupVolume(true)
end

-- Leaving the race (win screen, stopping spectate, teardown clearing the watcher) drops the phase
-- with it: a set the stream never closes must not survive into the next zone.
local function onZoneChanged()
	if not inRace() then
		finaleToken += 1
		finale = false
		phaseSet, hasPhase = nil, false
	end
	applyPhaseSet()
	applyGroupVolume(true)
end

local function onRoundPhase(payload: any)
	local phase = if type(payload) == "table" then payload.phase else nil
	if type(phase) ~= "string" then
		return
	end
	finaleToken += 1
	local token = finaleToken
	finale = false
	phaseSet, hasPhase = setForPhase(phase, payload.data), true
	applyPhaseSet()
	applyGroupVolume(true)

	local duration = tonumber(payload.duration)
	if phase == Enums.Phase.Racing and duration and MusicConfig.FinaleSet then
		task.delay(math.max(0, duration - (MusicConfig.FinaleLeadTime or 0)), function()
			if finaleToken == token then
				enterFinale()
			end
		end)
	end
end

-- Overtime is all finale, however long the race was.
local function onOvertime()
	enterFinale()
end

-- Capped at MaxVolume, not 1: the ceiling has to bind on a level saved before it existed (and on any
-- caller that isn't the slider), or lowering the slider's top only helps players who touch it again.
function MusicController:SetVolume(category: string, scale: number)
	categoryVolume[category] = math.clamp(scale, 0, MusicConfig.MaxVolume)
	applyGroupVolume()
end

function MusicController:SetMuted(value: boolean)
	muted = value
	applyGroupVolume()
end

-- Silence the music for an area that owns the screen and wants only its own SFX heard (the garage),
-- WITHOUT stopping the track: this is a group fade, so the song keeps running and you come back to it
-- where it got to. Stopping and re-picking on every visit would restart the lobby loop each time you
-- glanced at a kart. `fadeTime` defaults to the crossfade; pass 0 for a hard cut.
function MusicController:SetSilenced(key: string, on: boolean, fadeTime: number?)
	if on then
		silencers[key] = true
	else
		silencers[key] = nil
	end
	local want = next(silencers) ~= nil
	if want == silenced then
		return
	end
	silenced = want
	applyGroupVolume(fadeTime or MusicConfig.CrossfadeTime)
end

-- The area's own music, for as long as it is open. `setName` nil releases it, but only for the key
-- that took it -- a teardown racing the next area's Open must not pull the music out from under it.
-- Both directions resume where the outgoing set got to, so the garage and the lobby read as one place
-- rather than two songs starting over at each other.
function MusicController:SetAreaSet(key: string, setName: string?)
	if setName and MusicConfig.Sets[setName] then
		areaKey, areaSet = key, setName
	elseif areaKey == key then
		areaKey, areaSet = nil, nil
	else
		-- An area asking for a set that isn't there is silence with nothing to look at, and the
		-- likeliest cause is a config edited during a live playtest: MusicConfig was required at
		-- boot, so a set added after that does not exist for this session until it is restarted.
		if setName and not warnedSets[setName] then
			warnedSets[setName] = true
			warn(`[MusicController] area '{key}' asked for set '{setName}', which this session's MusicConfig has no entry for -- restart the playtest if you just added it`)
		end
		return
	end
	stashResume() -- both directions: the lobby track on the way in, the area's own on the way out
	applyPhaseSet()
	applyGroupVolume(true)
end

function MusicController:Init()
	local existing = SoundService:FindFirstChild("Music")
	if existing and existing:IsA("SoundGroup") then
		musicGroup = existing
	else
		musicGroup = Instance.new("SoundGroup")
		musicGroup.Name = "Music"
		musicGroup.Parent = SoundService
	end
	stopOrphans() -- the group can outlive us (a reloaded client script rejoins the one already there)
	applyGroupVolume()
end

function MusicController:Start()
	Network.onClient("RoundPhase", onRoundPhase)
	Network.onClient("RaceOvertime", onOvertime)
	PlayerState.Changed:Connect(onZoneChanged)
	-- Before the first phase broadcast lands (fresh join mid-intermission),
	-- default to the lobby mood instead of silence.
	applyPhaseSet()

	-- Held until the boot loading screen has gone. Spawned, never blocking: Start runs on the loader's
	-- chain, and waiting here would stall every controller after this one.
	task.spawn(function()
		local player = Players.LocalPlayer
		if player:GetAttribute(BOOT_ATTR) then
			releaseBoot()
			return
		end
		local conn: RBXScriptConnection
		conn = player:GetAttributeChangedSignal(BOOT_ATTR):Connect(function()
			if player:GetAttribute(BOOT_ATTR) then
				conn:Disconnect()
				releaseBoot()
			end
		end)
		-- A loading screen that never finishes must not leave the game permanently silent — music is
		-- an upgrade, never a dependency (same rule as an unresolvable track set).
		task.delay(BOOT_FAILSAFE, function()
			if not booted then
				conn:Disconnect()
				Log.print(`[MusicController] no {BOOT_ATTR} after {BOOT_FAILSAFE}s; starting music anyway`)
				releaseBoot()
			end
		end)
	end)
end

return MusicController
