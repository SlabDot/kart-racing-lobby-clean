--!strict
--@title: LeaderboardConfig
--[[@description:
	The world leaderboard board under Workspace."Spawn Area".Leaderboards. One board cycles through
	stat tabs (Win Streaks / Most Laps / Most Wins / Highest Level), each ranked via its own
	OrderedDataStore. LeaderboardService pushes each present player's stat to the stores, fetches the
	global top N, and renders the current tab server-side (auto-rotating, replicates to everyone). A
	"Loading…" state shows until the first fetch lands. The Duels board is live, not an ordered store.
]]

return {
	TopN = 5, -- rows shown per tab; more than this overflows the authored slot list on the board
	RefreshSeconds = 60, -- re-fetch the global top N this often
	PushSeconds = 120, -- push present players' stats to the stores this often
	DisplaySeconds = 6, -- auto-rotate to the next tab this often

	-- Model name under the Leaderboards folder that holds the stat board.
	StatBoardModel = "Leaderboards",
	-- Model name that holds the live duels board.
	DuelsBoardModel = "Duels",
	-- Model name that holds the live "current matches" board (the instanced matchmaking races).
	MatchesBoardModel = "Matches",

	-- Tabs in display/rotation order. `stat` is the DataTemplate field; `path` overrides it when the
	-- value is nested (Streak.Count). `store` is the OrderedDataStore name (bump the suffix to reset).
	-- `accent` tints the value pill + active tab. `unit` follows the number on the slot badge.
	Boards = {
		{ stat = "WinStreak", title = "Win Streaks", icon = "🔥", unit = "Streak", store = "LB_WinStreak_v1", accent = { 255, 140, 50 } },
		{ stat = "Laps", title = "Most Laps", icon = "🌀", unit = "Laps", store = "LB_Laps_v1", accent = { 90, 170, 255 } },
		{ stat = "Wins", title = "Most Wins", icon = "🏆", unit = "Wins", store = "LB_Wins_v1", accent = { 240, 200, 70 } },
		{ stat = "Level", title = "Highest Level", icon = "⭐", unit = "Lvl", store = "LB_Level_v1", accent = { 80, 150, 240 } },
	},
}
