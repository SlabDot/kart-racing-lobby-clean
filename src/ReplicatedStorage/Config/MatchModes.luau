--!strict
--@title: MatchModes
--[[@description:
	Single source of truth for the Play-menu matchmaking modes. Both the client Play menu
	(mode row) and the server MatchmakingService (queue sizes + team forming) read from here.
	A mode is NvN: `teamSize` players per team, `teamCount` teams; a match needs
	teamSize * teamCount players. Add a mode = add a row.

	The Play menu finds each mode's authored tile by name — `id` capitalised plus "Button"
	("1v1" -> 1v1Button, "ffa" -> FfaButton) — and binds only the tiles that exist. A row with no tile
	in StarterGui.ModalUI.GamemodeHolder is config-only and quietly never shows; several are.
]]

export type Mode = {
	id: string,
	label: string,
	teamSize: number,
	teamCount: number,
	duration: number?, -- race seconds; falls back to the map's own, then RoundConfig.RaceDuration
	-- Never offered in the Play menu, even if a tile named after it exists. A hidden mode is still a
	-- perfectly real mode -- it just has to be launched by something other than a player pressing a tile
	-- (the tutorial launches `beginners`).
	hidden: boolean?,
	-- Rounds on one arena, the match to the first side with a majority of them (3 = best of three).
	-- nil/1 is the ordinary one-race match. See docs/series-mode.md.
	bestOf: number?,
	lapGoal: number?, -- laps that END a round; `duration` stays the cap under it
	tile: string?, -- authored tile name when it isn't the id's own ("1v1" -> 1v1Button)
}

local MatchModes = {}

-- `duration` is the race clock for this mode -- bigger matches get longer, so a 5v5 is not decided
-- before half the grid has found the racing line. Rewards for the same modes live in Config/Rewards
-- (Rewards.Modes, keyed by these ids); a new mode needs a row in BOTH, plus an authored tile.
MatchModes.List = {
	{ id = "1v1", label = "1v1", teamSize = 1, teamCount = 2, duration = 120 },
	{ id = "1v1v1", label = "1v1v1", teamSize = 1, teamCount = 3, duration = 150 },
	{ id = "2v2", label = "2v2", teamSize = 2, teamCount = 2, duration = 150 },
	-- The tutorial. A 2v2 whose AI is held tightest to the player (Config/BotConfig.Profiles.beginners):
	-- a teammate runs just ahead as a line to follow, opponents sit just behind as answerable pressure.
	-- SHORTER than the 2v2 it copies: a first race has three ability lessons to land and then wants to
	-- be over, not to keep going once it has taught what it came to teach.
	-- 105, well under the 2v2's 150. The lesson sequence is budgeted against this clock
	-- (TutorialService.validateConfig sums it and warns) and now needs ~60s of it, plus the bomb's lap
	-- gate (TutorialConfig.afterLap + LapWaitCeiling). What is left over is the race being a race --
	-- shorten this before shortening a beat, and never below what validateConfig will take.
	{ id = "beginners", label = "Beginners", teamSize = 2, teamCount = 2, duration = 105, hidden = true },
	{ id = "3v3", label = "3v3", teamSize = 3, teamCount = 2, duration = 180 },
	{ id = "4v4", label = "4v4", teamSize = 4, teamCount = 2, duration = 210 },
	{ id = "2v2v2", label = "2v2v2", teamSize = 2, teamCount = 3, duration = 210 },
	{ id = "5v5", label = "5v5", teamSize = 5, teamCount = 2, duration = 240 },
	-- TWELVE SIDES of one. It was four, which is why a Free For All that a dozen people could join
	-- launched the moment the fourth pressed Play and left the rest queueing for the next one.
	-- MatchmakingConfig.EarlyLaunchHumans decides how many of the twelve have to be human.
	{ id = "ffa", label = "Free For All", teamSize = 1, teamCount = 12, duration = 240 },

	-- SERIES. `duration` is one ROUND: 2:00 to take three laps, and a level round buys another 30s of
	-- sudden death (RoundConfig.SeriesOvertimeDuration). Unlike the modes above, this clock is a real
	-- deadline rather than a backstop -- three laps is not a certainty inside it, and a round that runs
	-- out is scored on laps and progress like any other.
	-- HIDDEN, i.e. OFF: nothing routes a player into one, and the Play menu will not offer them even
	-- once a tile is drawn. Drop the `hidden` flag to put the mode back in front of players; it is still
	-- fully playable meanwhile with /matchmaking series1v1.
	{ id = "series1v1", label = "1v1 Best of 3", teamSize = 1, teamCount = 2, duration = 120, bestOf = 3, lapGoal = 3, hidden = true },
	{ id = "series2v2", label = "2v2 Best of 3", teamSize = 2, teamCount = 2, duration = 120, bestOf = 3, lapGoal = 3, hidden = true },
	{ id = "series3v3", label = "3v3 Best of 3", teamSize = 3, teamCount = 2, duration = 120, bestOf = 3, lapGoal = 3, hidden = true },

	-- RANKED. Their own ids rather than a flag on the rows above, so a ranked queue is a queue of its
	-- own (the queue key IS channel|modeId) and Match.payout's RankConfig.isRanked stays a lookup. The
	-- ranked queue modal owns these tiles, not the Play menu -- see RankConfig.Queue.
	{ id = "ranked1v1", label = "Ranked 1v1", teamSize = 1, teamCount = 2, duration = 120 },
	{ id = "ranked2v2", label = "Ranked 2v2", teamSize = 2, teamCount = 2, duration = 150 },
	{ id = "ranked3v3", label = "Ranked 3v3", teamSize = 3, teamCount = 2, duration = 180 },
} :: { Mode }

function MatchModes.byId(id: string): Mode?
	for _, m in MatchModes.List do
		if m.id == id then
			return m
		end
	end
	return nil
end

function MatchModes.needed(mode: Mode): number
	return mode.teamSize * mode.teamCount
end

function MatchModes.rounds(mode: Mode?): number
	return math.max(1, math.floor((mode and mode.bestOf) or 1))
end

-- Rounds a side has to take to end the series: 2 of 3, 3 of 5.
function MatchModes.winsNeeded(mode: Mode?): number
	return math.floor(MatchModes.rounds(mode) / 2) + 1
end

-- The authored tile this mode binds to: its own name unless the row points somewhere else.
function MatchModes.tileName(mode: Mode): string
	return mode.tile or (mode.id:sub(1, 1):upper() .. mode.id:sub(2) .. "Button")
end

return MatchModes
