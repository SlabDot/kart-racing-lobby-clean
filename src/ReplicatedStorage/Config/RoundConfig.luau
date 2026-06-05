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
	MaxRaceTime = 1 * 60,
	PostRaceTime = 8,
	VoteCandidateCount = 3,
	WarningEffectStartingTime = 10,

	-- Default team size when unoverridden. 0/1 = free-for-all; 2 = 2v2, etc. Production reads teamSize from lobby TeleportData; this is the standalone fallback.
	TeamSize = 0,
	ValidTeamSizes = { 0, 1, 2, 3, 4 },
}
