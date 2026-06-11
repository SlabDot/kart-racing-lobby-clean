--@title: round_config
--@author: wharkk
--@date: 04/23/26
--[[@description: Round/game-loop tunables read by RoundService. Not hot-applied; a running round keeps the values live at its start. ]]

return {
	MinPlayers = 1,
	-- Effective racer cap is min(MaxPlayers, #SpawnLocations); excess players sit out in the lobby.
	MaxPlayers = 12,
	IntermissionTime = 5,
	VoteTime = 10,
	LoadingTime = 1,
	CountdownTime = 3,
	-- Hard cap, not the expected length — races normally end at the lap goal.
	-- Must comfortably exceed LapGoal * worst real lap time (Ocean: 3 laps at
	-- 25s+ MinLapTime alone is 75s+), or finishing becomes impossible.
	MaxRaceTime = 4 * 60,
	-- Once the FIRST racer hits the map's LapGoal, everyone else has this long to
	-- finish before the race is called (MaxRaceTime stays the hard cap).
	FinishGraceTime = 20,
	PostRaceTime = 8,
	VoteCandidateCount = 3,
	WarningEffectStartingTime = 10,

	-- DEV FAST-PATH. When set to a map name, the round loop SKIPS voting and loads
	-- this map every round (single-player auto-play / iteration). Set to nil to
	-- restore the normal pick-candidates → vote → load flow. The name must be a
	-- MapConfig key with a matching Folder in ReplicatedStorage.Assets.Maps.
	ForcedMap = "Desert",

	-- Default team size when unoverridden. 0/1 = free-for-all; 2 = 2v2, etc. Production reads teamSize from lobby TeleportData; this is the standalone fallback.
	TeamSize = 0,
	ValidTeamSizes = { 0, 1, 2, 3, 4 },
}
