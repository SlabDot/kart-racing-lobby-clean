--@title: round_config
--@author: wharkk
--@date: 04/23/26
--[[@description: Round/game-loop tunables read by the match loop (Round/Match). Not hot-applied; a running match keeps the values live at its start. ]]

return {
	-- Time-limited races: a race runs for RaceDuration seconds and whoever has completed the most laps
	-- (and is furthest along the current lap) when the clock hits 0 wins. A map can override with its
	-- own MapConfig.RaceDuration (longer tracks → more time). This replaces the old "first to N laps".
	RaceDuration = 120,

	-- Fallback clock for an UNTIMED map (MapConfig.Untimed) that sets no RaceDuration of its own. The
	-- race ends at the far end, so this is only the backstop for a field that never arrives.
	UntimedRaceCap = 600,

	-- Sudden death. Leaders tied on LAP COUNT when the clock hits 0 keep racing for this long, and the
	-- first of them to complete another lap wins outright. Nobody laps in time → the normal
	-- progress ranking decides it. 0 disables overtime.
	OvertimeDuration = 30,

	-- Legacy: kept only so old lap-goal code paths (LapTracker.lapGoal) still resolve. Unused by the
	-- time-limited Match loop.
	DefaultLapGoal = 3,

	-- SERIES (MatchModes.bestOf). Laps that end a round when the mode names no goal of its own.
	SeriesLapGoal = 2,
	-- The beat BETWEEN rounds: the point lands on the plate, the karts are put back on the grid, and
	-- the next countdown starts. No phase change and no screen of its own -- the players are sitting in
	-- their karts looking at the track they just raced, and every second here is one they are waiting.
	SeriesRoundEndTime = 3,
	-- Does a later round re-open the ability picker? This is the point of the mode: you answer the
	-- loadout that just beat you (docs/series-mode.md). Off, the series carries the rack it started with.
	SeriesReselect = true,
	-- ...on its own clock, well under SelectionTime. A later round is a RE-pick over a rack the player
	-- already chose and a grid they are already sitting on, so most of them change nothing and the rest
	-- know what they came to swap -- and every second here is one nobody is racing in.
	SeriesReselectTime = 8,
	-- Sudden death inside a round, on top of its own clock: a level round is not a result, and 30s is
	-- one more lap to settle it in.
	SeriesOvertimeDuration = 30,

	MinPlayers = 1,
	-- Where the pre-round "players needed" count (the loading-screen wait target) comes
	-- from. When true AND the server was reached by teleport, it's read from the lobby's
	-- TeleportData (expectedPlayers, else #expectedUserIds) — matchmaking decides how many
	-- to wait for. When false (default; Studio + standalone) the server ignores TeleportData
	-- and just uses MinPlayers, so a solo test starts the moment MinPlayers are present.
	UseTeleportPlayerCount = true,
	-- Effective racer cap is min(MaxPlayers, #SpawnLocations); excess players sit out in the lobby.
	MaxPlayers = 12,
	IntermissionTime = 5,
	-- Generous on purpose. The server's clock starts when OpenVote is FIRED, so a client on a bad
	-- connection loses its whole head start to the trip: the ballot is already several seconds old by
	-- the time the tiles draw. Costs nothing when the lobby is quick -- VoteHurryTime below cuts the
	-- tail the moment every member has picked.
	VoteTime = 25,
	-- What's left on the ballot clock once EVERY member has voted. Nobody is being waited for at that
	-- point, so the rest of the vote is dead time — most visible in a 1v1, where both votes are usually
	-- in within a second or two. Kept above zero so the last tally still lands on screen.
	VoteHurryTime = 3,
	-- The winner's own beat. The ballot closes, the winning tile lights, and NOTHING else moves for
	-- this long -- Selection covers the screen the moment its packet lands, so without a hold here the
	-- result the players just voted on is drawn underneath an opaque cover and never seen. Overlaps the
	-- arena load, so on a slow map it costs nothing.
	VoteRevealTime = 3,
	-- Post-vote kart + ability loadout pick. Clients open the selection UI for this
	-- long; equips persist as players choose, so anyone who doesn't pick just keeps
	-- their current loadout (or the Default backup).
	SelectionTime = 15,
	-- Minimum the loading screen stays up. The phase itself ends when every racer has reported the
	-- track streamed in on their own machine (MapLoaded), not on this clock.
	LoadingTime = 1,
	-- Ceiling on that wait. Past it the race starts without the stragglers rather than holding a full
	-- grid on a loading screen for one client that will never answer.
	MapLoadTimeout = 20,
	CountdownTime = 3,
	-- Start-line grace after GO: kart-vs-kart contact still SEPARATES (nobody drives through
	-- anyone) but takes no rebound impulse, stun, or thud — a packed grid all reaching the first
	-- corner together would otherwise detonate into the walls. 0 disables the grace.
	StartNoBumpTime = 7,
	-- Hard cap, not the expected length — races normally end at the lap goal.
	-- Must comfortably exceed LapGoal * worst real lap time (Ocean: 3 laps at
	-- 25s+ MinLapTime alone is 75s+), or finishing becomes impossible.
	MaxRaceTime = 4 * 60,
	-- Once the FIRST racer hits the map's LapGoal, everyone else has this long to
	-- finish before the race is called (MaxRaceTime stays the hard cap).
	FinishGraceTime = 20,
	-- Post-race window. Must fit the VICTORY/DEFEAT banner (~2.95s), the winner cinematic
	-- (ShowcaseTime) and the scoreboard card that follows them, with MAP_UNLOAD_LEAD_TIME headroom.
	PostRaceTime = 16,
	-- Length of the CS:GO-style victory cinematic (orbit around the winning karts
	-- + winner banner) that plays at the very start of PostRace, before the
	-- scoreboard card. Set to 0 to skip the cinematic and go straight to the card.
	ShowcaseTime = 6,
	VoteCandidateCount = 3,
	WarningEffectStartingTime = 10,

	-- DEV FAST-PATH. When set to a map name, the round loop SKIPS voting and loads
	-- this map every round (single-player auto-play / iteration). Set to nil to
	-- restore the normal pick-candidates → vote → load flow. The name must be a
	-- MapConfig key with a matching Folder in the map library (ServerStorage.Maps).
	ForcedMap = nil,

	-- Default team size when unoverridden. 0/1 = free-for-all; 2 = 2v2, etc. Production reads teamSize from lobby TeleportData; this is the standalone fallback.
	TeamSize = 0,
	ValidTeamSizes = { 0, 1, 2, 3, 4 },
}
