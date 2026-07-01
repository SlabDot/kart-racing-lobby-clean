--@title: MatchLog
--[[@description:
	Tagged, per-match logging for the multi-match flow (MatchManager / Match / VoteSession). Every line
	is prefixed `[Match <id>]` so concurrent matches are easy to follow.

	Two streams:
	  • event/warn — ALWAYS on. The milestones you want even in a quiet console: begin, each phase, the
	    vote winner, teardown, errors. ~6 lines per match.
	  • trace      — GATED behind workspace attribute "MatchVerbose" (off by default). The noisy detail:
	    arena slot, vote casts, per-tick oddities. Flip it with MatchLog.setVerbose(true) or the
	    /matchverbose chat command when you're chasing something.
]]

local MatchLog = {}

local VERBOSE_FLAG = "MatchVerbose"

function MatchLog.isVerbose(): boolean
	return workspace:GetAttribute(VERBOSE_FLAG) == true
end

function MatchLog.setVerbose(on: boolean): boolean
	workspace:SetAttribute(VERBOSE_FLAG, on == true)
	return on == true
end

-- Always-on milestone.
function MatchLog.event(id: string, fmt: string, ...)
	print(("[Match " .. id .. "] " .. fmt):format(...))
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
