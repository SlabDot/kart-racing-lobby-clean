--!strict
--@title: PollTally
--[[@description:
	The cross-server half of the admin poll: one MemoryStoreSortedMap every server writes its own
	subtotal into and reads the whole of. PULL, not push -- which is the point.

	It used to be MessagingService both ways: the question went out as one publish, and every server
	republished its running subtotal once a second. The receive quota is per SERVER and scales with
	that one server's player count (~50), so at fifty live servers each one was being sent ~49
	subtotals a second against a cap around 43 -- most were dropped, and the closing burst (every
	server publishing its final count in the same instant) was the most likely to be dropped of all.
	The number the admin read out was whatever survived. A 2.5k-player poll reported about two
	hundred votes.

	Nothing is lost here instead of merely re-sent: a write that fails is corrected by the next one,
	and a reader that misses a tick reads the same rows a moment later. MemoryStore's budget is per
	server too, but this spends two requests every couple of seconds rather than one per server per
	second.

	THE QUESTION LIVES HERE TOO, under `ask`. The Broadcast nudge is still what starts a poll within
	the same second, but a server that missed it -- throttled, subscribed late, or simply started
	after the poll did -- finds it on its next scan instead of showing its players nothing at all.

	Rows expire on their own, so a server that dies mid-poll stops contributing and nothing has to
	clean up after it. Pure helper: no Init/Start.
]]

local MemoryStoreService = game:GetService("MemoryStoreService")
local RunService = game:GetService("RunService")

local PollTally = {}

-- Bump on a shape change: an old server writing the old shape into a new key would be read as votes.
local SCHEMA = "AdminPoll_v1"
local ASK_KEY = "ask"
local SUB_PREFIX = "t:"
-- Room for every server's row plus the ask. A place that outgrows this reads the first N and
-- under-counts again, so it is deliberately far past any plausible server count.
local SCAN = 400
-- Rows outlive the poll by this much: the closing read has to still see the last writes, and the ask
-- has to stay findable through the settle. Everything is keyed by poll id, so a straggler from a
-- finished poll is ignored rather than counted.
local GRACE = 20

export type Ask = {
	id: string,
	text: string,
	optionA: string,
	optionB: string,
	endsAt: number,
	askedBy: number?,
}

local map: MemoryStoreSortedMap? = nil

local function store(): MemoryStoreSortedMap?
	-- Studio has no other servers and a poll there is local by definition (see AdminActions.pollOp),
	-- so this is never the path that matters there -- and MemoryStore in Studio is a live API call.
	if RunService:IsStudio() then
		return nil
	end
	if not map then
		local ok, m = pcall(function()
			return MemoryStoreService:GetSortedMap(SCHEMA)
		end)
		if not ok then
			return nil
		end
		map = m
	end
	return map
end

local warned: { [string]: boolean } = {}

local function attempt(what: string, fn: (MemoryStoreSortedMap) -> any): any
	local m = store()
	if not m then
		return nil
	end
	local ok, res = pcall(fn, m)
	if ok then
		return res
	end
	-- Once per operation: a poll runs for up to five minutes and a MemoryStore outage would otherwise
	-- print this every couple of seconds on every server.
	if not warned[what] then
		warned[what] = true
		warn(`[PollTally] MemoryStore unavailable ({what}): {res}. Counts fall back to this server's own votes.`)
	end
	return nil
end

local function ttlFor(endsAt: number): number
	return math.max(1, endsAt - os.time() + GRACE)
end

-- Publish the question. Called by the server the admin asked on, alongside the Broadcast nudge.
function PollTally.publishAsk(ask: Ask)
	attempt("publish the question", function(m)
		return m:SetAsync(ASK_KEY, ask, ttlFor(ask.endsAt), ASK_KEY)
	end)
end

-- The poll running right now, or nil. Read on a timer by every server, which is what lets one that
-- missed the nudge -- or started after it -- still show the card.
function PollTally.liveAsk(): Ask?
	local row = attempt("read the question", function(m)
		return m:GetAsync(ASK_KEY)
	end)
	if type(row) ~= "table" then
		return nil
	end
	local ask = row :: any
	if type(ask.id) ~= "string" or type(ask.text) ~= "string" then
		return nil
	end
	if type(ask.optionA) ~= "string" or type(ask.optionB) ~= "string" then
		return nil
	end
	local endsAt = tonumber(ask.endsAt)
	if not endsAt or os.time() >= endsAt then
		return nil
	end
	return {
		id = ask.id,
		text = ask.text,
		optionA = ask.optionA,
		optionB = ask.optionB,
		endsAt = math.floor(endsAt),
		askedBy = tonumber(ask.askedBy),
	}
end

-- What THIS server holds. Replaced wholesale, so a write that fails costs one refresh rather than a
-- wrong total, and the id travels with it so a straggler from the last poll is never counted into this
-- one.
function PollTally.report(id: string, endsAt: number, a: number, b: number)
	local key = SUB_PREFIX .. game.JobId
	attempt("write our subtotal", function(m)
		return m:SetAsync(key, { id = id, a = a, b = b }, ttlFor(endsAt), key)
	end)
end

-- Every OTHER server's subtotal, summed. Ours is deliberately left out: the caller counts its own
-- votes directly, so a vote cast here lands on screen at once instead of waiting for the round trip
-- that publishes it.
function PollTally.sum(id: string): (number, number)
	local rows = attempt("read the subtotals", function(m)
		return m:GetRangeAsync(Enum.SortDirection.Ascending, SCAN)
	end)
	if type(rows) ~= "table" then
		return 0, 0
	end
	local mine = SUB_PREFIX .. game.JobId
	local a, b = 0, 0
	for _, row in rows :: { any } do
		local value = row.value
		-- The prefix test is not decoration: the question row sits in this same map and carries the same
		-- `id`, so without it the ask itself would be read as a subtotal.
		local isSubtotal = type(row.key) == "string" and string.sub(row.key, 1, #SUB_PREFIX) == SUB_PREFIX
		if isSubtotal and row.key ~= mine and type(value) == "table" and value.id == id then
			a += math.max(0, math.floor(tonumber(value.a) or 0))
			b += math.max(0, math.floor(tonumber(value.b) or 0))
		end
	end
	return a, b
end

-- Take the question down early (the poll was answered, or the asking server is closing it). The
-- subtotal rows are left to expire: a server still counting reads them for its own closing total.
function PollTally.clearAsk()
	attempt("clear the question", function(m)
		return m:RemoveAsync(ASK_KEY)
	end)
end

return PollTally
