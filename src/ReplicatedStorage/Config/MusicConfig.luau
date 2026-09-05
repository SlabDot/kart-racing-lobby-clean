--!strict
--@title: MusicConfig
--[[@description:
	Phase-driven music for MusicController. PhaseSets maps each round phase
	(Shared.Enums.Phase) to a track-set in Sets; phases sharing a set keep the song playing
	across the transition. A track entry is either a SoundLibrary Sound name (preferred) or
	a raw "rbxassetid://<id>" (played at DefaultTrackVolume). A missing/empty/unresolvable
	set means silence for that phase.
]]

return {
	-- Seconds for the volume crossfade when the active set changes.
	CrossfadeTime = 1.5,

	-- Default music level (SoundService "Music" SoundGroup). Per-track authored
	-- volume is preserved; this scales everything at once (also the mute target).
	-- Kept low so SFX (which have no master group) sit clearly on top of the music.
	-- The settings panel overrides it per category below.
	Volume = 0.10,

	-- Ceiling for the two settings sliders. The saved pref IS the group level, so an uncapped 0..1
	-- track topped out 10x above Volume -- loud enough that the top of the slider was unusable.
	MaxVolume = 0.5,

	-- Set name -> which volume the player controls it with ("lobby" / "game"). The settings panel
	-- ships one slider per category, so a set added here without an entry rides DefaultCategory.
	SetCategory = {
		Lobby = "lobby",
		Garage = "lobby",
	} :: { [string]: string },
	DefaultCategory = "game",

	-- Set name -> extra scale on top of the slider its category rides, the same lever FinaleVolumeScale
	-- pulls for the last lap. The garage is a room the player stands still in with the lobby's own
	-- slider, and at the shared level its theme sat under the panel cues.
	SetVolumeScale = {
		Garage = 3,
	} :: { [string]: number },

	-- Volume used for raw rbxassetid entries that carry no authored Sound.
	DefaultTrackVolume = 0.5,

	-- Random track order within a set, never repeating the same track twice in a row.
	Shuffle = true,

	-- Phase -> set name. A phase not listed here is silent.
	PhaseSets = {
		Intermission = "Lobby",
		Voting = "Lobby",
		Loading = "Lobby",
		Countdown = "Race",
		Racing = "Race",
		PostRace = "Race",
	},

	-- Phases whose RoundPhase payload carries data.mapName and should use map-specific
	-- race music when MapSets has an entry for that map (else they fall back to PhaseSets).
	RacePhases = {
		Countdown = true,
		Racing = true,
		PostRace = true,
	},

	-- Final stretch: the last FinaleLeadTime seconds of a race — and all of overtime — swap to
	-- FinaleSet, played at FinaleVolumeScale x the master level so the close is louder than the race.
	-- A race shorter than the lead time is finale from the start. FinaleSet = nil disables it.
	FinaleSet = "RaceFinale",
	FinaleLeadTime = 30,
	FinaleVolumeScale = 1.6,

	-- mapName (MapConfig key) -> set name. Overrides PhaseSets for the RacePhases above,
	-- so each track gets its own race music. A map without an entry uses the "Race" set.
	MapSets = {
		Ocean = "RaceOcean",
		Desert = "RaceDesert",
		Forest = "RaceForest",
		Studs = "RaceStuds",
		LongHallway = "RaceLongHallway",
	},

	-- Set name -> track entries. Entries are a SoundLibrary Sound name OR a raw
	-- "rbxassetid://<id>" (played at DefaultTrackVolume). Multiple entries shuffle.
	-- An entry may carry volume = <0..1> to trim a track mastered louder than the rest of its set.
	-- An entry may instead be { track = <entry>, after = <seconds> }: it joins the shuffle only once
	-- the session is that old. A played track's decoded audio (~10 MB/min) stays resident for the
	-- session, so staging keeps a short session at one track's cost without losing long-session variety.
	Sets = {
		Lobby = {
			"rbxassetid://70585660195571", -- Lobby theme
			{ track = "rbxassetid://109104310033261", after = 240 }, -- Race Lobby loop
		},
		-- The garage owns the music while it is open (GarageAudio.holdMusic), so this replaces the
		-- lobby track rather than layering under it. "sunder_garabe_noBass" (77606276138666) is the
		-- same theme without the low end, if the podium cues need more room.
		Garage = {
			"rbxassetid://83038722190500", -- Garage theme
		},
		-- Fallback race set for maps without a MapSets entry (e.g. Default):
		-- a generic mix of the available race tracks instead of silence.
		Race = {
			"rbxassetid://113532570663121", -- Water Race
			"rbxassetid://121446233265216", -- Desert Race
		},
		RaceOcean = {
			"rbxassetid://113532570663121", -- Water Race
			{ track = "rbxassetid://138329871916448", after = 480 }, -- Water Race (Underwater)
		},
		RaceDesert = {
			"rbxassetid://121446233265216", -- Desert Race
		},
		RaceForest = {
			"rbxassetid://118568009919315", -- Forest Race
		},
		RaceStuds = {
			"rbxassetid://72825310175155", -- Studs Race
		},
		-- Same two tracks the generic Race set shuffles, trimmed: they are mastered hotter than the
		-- per-map songs, so at the shared DefaultTrackVolume this map ran louder than the others.
		RaceLongHallway = {
			{ track = "rbxassetid://113532570663121", volume = 0.3 }, -- Water Race
			{ track = "rbxassetid://121446233265216", volume = 0.3 }, -- Desert Race
		},
		RaceFinale = {
			"rbxassetid://118568009919315", -- Forest Race
		},
	} :: { [string]: { string | { track: string, after: number?, volume: number? } } },
}
