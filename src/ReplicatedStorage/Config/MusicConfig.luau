--!strict
--@title: MusicConfig
--[[@description:
	Phase-driven music for MusicController. PhaseSets maps each round phase
	(Shared.Enums.Phase) to a track-set name in Sets; phases that share a set keep
	the current song playing across the transition (no restart, no refade).

	A track entry is either:
	  * the NAME of a Sound under ReplicatedStorage.Shared.SoundLibrary
	    (preferred — author the Sound there with its mix volume baked in), or
	  * a raw "rbxassetid://<id>" string (played at DefaultTrackVolume).
	A set that is missing, empty, or resolves no playable track = silence for
	that phase (the controller fades out and warns once).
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
