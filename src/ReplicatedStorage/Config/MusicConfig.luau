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

	-- Master music level (SoundService "Music" SoundGroup). Per-track authored
	-- volume is preserved; this scales everything at once (also the mute target).
	Volume = 0.4,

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

	-- Set name -> track entries. Fill these with SoundLibrary names or asset ids.
	Sets = {
		Lobby = {
			"Music Lobby",
		},
		Race = {
			"Music Race",
		},
		Results = {
			"Music Results",
		},
	} :: { [string]: { string } },
}
