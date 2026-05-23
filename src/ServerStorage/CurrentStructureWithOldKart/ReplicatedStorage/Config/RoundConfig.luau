--@title: round_config
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Tunables for the round/game loop. RoundService reads these when
	driving the state machine: how long each phase lasts, the min
	player count needed to start a round, how many maps appear on
	the vote ballot, and when the race HUD's countdown starts
	flickering to warn "time is nearly out".

	Changing any of these at runtime does not hot-apply; an already
	running round keeps using whatever value was live when it
	started.
]]

return {
	MinPlayers = 1,
	IntermissionTime = 5,
	VoteTime = 10,
	LoadingTime = 1,
	CountdownTime = 3,
	MaxRaceTime = 1 * 60, -- 3 * 60, changed to 1 * 60 for testing purposes
	PostRaceTime = 8,
	VoteCandidateCount = 3,
	WarningEffectStartingTime = 10,
}
