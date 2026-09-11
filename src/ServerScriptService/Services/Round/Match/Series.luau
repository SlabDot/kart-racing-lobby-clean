--@title: Series
--[[@description:
	The scoreboard of a best-of-N match (MatchModes.bestOf): which side took which round, who is one
	away, and whether the series is over. Match owns the racing; this owns the count between rounds.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchModes = require(ReplicatedStorage.Config.MatchModes)

local Series = {}

export type Round = { round: number, teamId: number?, walkover: boolean? }

function Series.new(modeId: string?)
	local mode = if modeId then MatchModes.byId(modeId) else nil
	local rounds = MatchModes.rounds(mode)
	local needed = MatchModes.winsNeeded(mode)
	local playAll = mode ~= nil and mode.playAllRounds == true

	local self = {
		rounds = rounds,
		needed = needed,
		round = 1,
		wins = {} :: { [number]: number },
		history = {} :: { Round },
	}

	-- nil teamId is a round nobody won (a whole field that never banked a lap): it still burns a round,
	-- or a series of no-results would run for ever.
	function self.credit(teamId: number?, walkover: boolean?)
		if teamId then
			self.wins[teamId] = (self.wins[teamId] or 0) + 1
		end
		table.insert(self.history, { round = self.round, teamId = teamId, walkover = walkover })
	end

	function self.winsFor(teamId: number?): number
		return if teamId then (self.wins[teamId] or 0) else 0
	end

	-- The side that has already taken the series, or nil while it is still on.
	function self.winner(): number?
		for teamId, won in self.wins do
			if won >= needed then
				return teamId
			end
		end
		return nil
	end

	-- Rounds left is what ends it, not the round number: a 2-0 stops at two, unless the mode plays them all.
	function self.over(): boolean
		return (not playAll and self.winner() ~= nil) or self.round > rounds
	end

	-- The side with the most rounds when the series ran out of them (a 1-0-1 of no-results), or nil
	-- on a level count -- there is no sudden death for a whole series.
	function self.leader(): number?
		local bestId: number?, best, tied = nil, 0, false
		for teamId, won in self.wins do
			if won > best then
				bestId, best, tied = teamId, won, false
			elseif won == best then
				tied = true
			end
		end
		return if tied or best <= 0 then nil else bestId
	end

	-- "2-1" from the winning side's point of view, sides in descending order so it always reads as a
	-- lead. One number per SIDE, including the ones still on zero.
	function self.scoreLine(teamIds: { number }): string
		local counts: { number } = {}
		for _, teamId in teamIds do
			table.insert(counts, self.winsFor(teamId))
		end
		table.sort(counts, function(a, b)
			return a > b
		end)
		local parts: { string } = {}
		for _, n in counts do
			table.insert(parts, tostring(n))
		end
		return table.concat(parts, "-")
	end

	-- What rides the phase packets and the scene attributes, so a HUD (and a spectator) can draw the
	-- count without asking for it. `roundWinner` is filled in by the round-break packet alone.
	function self.payload(): { [string]: any }
		local wins: { { teamId: number, wins: number } } = {}
		for teamId, won in self.wins do
			table.insert(wins, { teamId = teamId, wins = won })
		end
		-- `over` is what separates a round break from the win screen for a client: both are PostRace,
		-- and only one of them keeps the plate up.
		return { round = self.round, rounds = rounds, needed = needed, wins = wins, over = self.over() }
	end

	return self
end

return Series
