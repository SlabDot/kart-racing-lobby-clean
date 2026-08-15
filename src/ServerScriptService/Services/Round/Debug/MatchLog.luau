--@title: MatchLog
--[[@description:
	Tagged, per-match logging for the multi-match flow (MatchManager / Match / VoteSession). Every line
	is prefixed `[Match <id>]` so concurrent matches are easy to follow.

	Two streams:
	  • event/warn — the milestones you want even in a quiet console: begin, each phase, the vote
	    winner, teardown, errors. ~6 lines per match. `warn` is always on; `event` rides the global
	    "LogVerbose" mute switch (Scripts/Log), so it is silent for live players.
	  • trace      — GATED behind workspace attribute "MatchVerbose" (off by default). The noisy detail:
	    arena slot, vote casts, per-tick oddities. Flip it with MatchLog.setVerbose(true) or the
	    /matchverbose chat command when you're chasing something.
]]

local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)

local MatchLog = {}

local VERBOSE_FLAG = "MatchVerbose"

function MatchLog.isVerbose(): boolean
	return workspace:GetAttribute(VERBOSE_FLAG) == true
end

function MatchLog.setVerbose(on: boolean): boolean
	workspace:SetAttribute(VERBOSE_FLAG, on == true)
	return on == true
end

-- Milestone.
function MatchLog.event(id: string, fmt: string, ...)
	Log.print(("[Match " .. id .. "] " .. fmt):format(...))
end

-- Always-on problem.
function MatchLog.warn(id: string, fmt: string, ...)
	warn(("[Match " .. id .. "] " .. fmt):format(...))
end

-- Verbose detail (only when MatchVerbose is on).
function MatchLog.trace(id: string, fmt: string, ...)
	if MatchLog.isVerbose() then
		print(("[Match " .. id .. "] " .. fmt):format(...))
	end
end

return MatchLog
