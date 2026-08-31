--!strict
--@title: LeaderboardConfig
--[[@description:
	The world leaderboard board under Workspace."Spawn Area".Leaderboards. One board cycles through
	stat tabs (Win Streaks / Time Played / Most Wins / Highest Level), each ranked via its own
	OrderedDataStore. LeaderboardService pushes each present player's stat to the stores, fetches the
	global top N, and renders the current tab server-side (auto-rotating, replicates to everyone). A
	"Loading…" state shows until the first fetch lands. The Duels board is live, not an ordered store.
]]

local LeaderboardConfig = {
	-- Rows fetched per tab. Past ~5 the list is taller than the board's window, which is the point:
	-- the authored holder is a ScrollingFrame (AutomaticCanvasSize Y), so the overflow scrolls under
	-- the cursor rather than being clipped away. 100 is the ceiling — GetSortedAsync's page size.
	TopN = 100,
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
	--
	-- `iconImage` is uploaded art; `icon` is the emoji it replaces. A tab keeps its emoji until art
	-- lands, so the two coexist: the service paints whichever the authored Icon element can show
	-- (ImageLabel -> iconImage, TextLabel -> icon), and swapping a tab to art is this one field plus
	-- retyping that element in Studio.
	--
	-- `format = "duration"` reads the value as SECONDS and writes it as "3h 24m" instead of a comma'd
	-- count; it also drops `unit`, since the text already carries its own.
	--
	-- `monotonic` marks a stat that can only ever climb (lifetime totals, a level). Those are written
	-- with UpdateAsync(max) instead of SetAsync, so the stored rank cannot be knocked DOWN -- not by a
	-- read that came back empty, and not by a server holding a staler copy. WinStreak is the one board
	-- that has to be able to fall, so it is the one board still written with a plain SetAsync.
	--
	-- `min` is what it takes to be RANKED at all. Every present player's stat is pushed whatever it is
	-- (a broken streak has to overwrite the old one, or it would stand forever), so the stores fill up
	-- with the value everyone starts on — and a Time Played board reading "0s" down eight of its ten
	-- rows, or a Highest Level board of Level 1s, reads as broken rather than as empty. Anything under
	-- `min` is dropped when the top N is read, so a board shows real ranks or says it has none yet.
	Boards = {
		{ stat = "WinStreak", title = "Win Streaks", icon = "🔥", iconImage = "rbxassetid://133944058361242", unit = "Streak", min = 1, store = "LB_WinStreak_v1", accent = { 255, 140, 50 } },
		{ stat = "Playtime", title = "Time Played", icon = "⏳", iconImage = "rbxassetid://133775724317614", format = "duration", monotonic = true, min = 60, store = "LB_Playtime_v1", accent = { 90, 170, 255 } },
		{ stat = "Wins", title = "Most Wins", icon = "🏆", iconImage = "rbxassetid://97432506055931", unit = "Wins", monotonic = true, min = 1, store = "LB_Wins_v1", accent = { 240, 200, 70 } },
		{ stat = "Level", title = "Highest Level", icon = "⭐", iconImage = "rbxassetid://71693857949848", unit = "Lvl", monotonic = true, min = 2, store = "LB_Level_v1", accent = { 80, 150, 240 } },
	},
}

-- ONE SPELLER for the world-rank tag, shared by the overhead plate (NameTagController) and the chat
-- prefix (ChatTagController): the two showed the same standing and had no reason to agree on how it
-- reads. `stat` + `place` are the BoardStat / BoardPlace attributes LeaderboardService stamps.
function LeaderboardConfig.boardOf(stat: string?): any
	if type(stat) ~= "string" then
		return nil
	end
	for _, board in LeaderboardConfig.Boards do
		if board.stat == stat then
			return board
		end
	end
	return nil
end

function LeaderboardConfig.tagText(stat: string?, place: number?): string?
	local board = LeaderboardConfig.boardOf(stat)
	if not board or not place then
		return nil
	end
	return string.format("%s #%d", board.icon, place)
end

-- Same shape as RoleConfig.chatPrefix, so a line reads the same whether the tag came from a rank or a
-- role. NOTHING is darkened: a role's brackets are its second gradient stop, a full-strength colour,
-- and halving the accent to fake one turned every bracket muddy against the chat's dark ground. The
-- accent IS the bracket; the tag inside is the same hue lifted toward white so the place still leads.
local function lift(channel: number, amount: number): number
	return math.floor(channel + (255 - channel) * amount + 0.5)
end

function LeaderboardConfig.chatPrefix(stat: string?, place: number?): string?
	local text = LeaderboardConfig.tagText(stat, place)
	local board = LeaderboardConfig.boardOf(stat)
	if not text or not board then
		return nil
	end
	local a = board.accent
	local bracket = string.format("#%02X%02X%02X", a[1], a[2], a[3])
	local inner = string.format("#%02X%02X%02X", lift(a[1], 0.25), lift(a[2], 0.25), lift(a[3], 0.25))
	return string.format(
		'<font color="%s"><b>[</b></font><font color="%s"><b>%s</b></font><font color="%s"><b>]</b></font>',
		bracket, inner, text, bracket)
end

return LeaderboardConfig
