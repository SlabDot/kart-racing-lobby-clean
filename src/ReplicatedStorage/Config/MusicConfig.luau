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

	-- Set name -> which volume the player controls it with ("lobby" / "game"). The settings panel
	-- ships one slider per category, so a set added here without an entry rides DefaultCategory.
	SetCategory = {
		Lobby = "lobby",
	} :: { [string]: string },
	DefaultCategory = "game",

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
		PostRace = "Results",
	},

	-- Phases whose RoundPhase payload carries data.mapName and should use map-specific
	-- race music when MapSets has an entry for that map (else they fall back to PhaseSets).
	RacePhases = {
		Countdown = true,
		Racing = true,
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
	},

	-- Set name -> track entries. Entries are a SoundLibrary Sound name OR a raw
	-- "rbxassetid://<id>" (played at DefaultTrackVolume). Multiple entries shuffle.
	Sets = {
		Lobby = {
			"rbxassetid://70585660195571", -- Lobby theme
			"rbxassetid://109104310033261", -- Race Lobby loop
		},
		-- Fallback race set for maps without a MapSets entry (e.g. Default):
		-- a generic mix of the available race tracks instead of silence.
		Race = {
			"rbxassetid://113532570663121", -- Water Race
			"rbxassetid://121446233265216", -- Desert Race
		},
		RaceOcean = {
			"rbxassetid://113532570663121", -- Water Race
			"rbxassetid://138329871916448", -- Water Race (Underwater)
		},
		RaceDesert = {
			"rbxassetid://121446233265216", -- Desert Race
		},
		RaceForest = {
			"Music Race Forest",
		},
		RaceStuds = {
			"Music Race Studs",
		},
		RaceFinale = {
			"Music Race Forest",
		},
		Results = {
			"Music Results",
		},
	} :: { [string]: { string } },
}
