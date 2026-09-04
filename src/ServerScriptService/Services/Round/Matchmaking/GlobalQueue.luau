--@title: GlobalQueue
--[[@description:
	The cross-server half of matchmaking. MatchmakingService's queue is a table in ONE server's
	memory, so until this existed the "global" channel only ever meant "reserve a server for my own
	party" — two people who pressed Play in different lobby servers could never meet. This is the
	shared queue they both stand in: a MemoryStoreSortedMap per mode, ordered by join time, that every
	lobby server of this place reads and writes.

	FORMING A MATCH IS A CLAIM, NOT A READ. Several servers see the same full queue at the same
	instant, so a plain read-then-write would launch the same players twice. A server may only act on
	a match whose OLDEST entry it published — one deterministic claimer per match, no election — and
	even then each entry is taken with a conditional UpdateAsync that refuses one another server
	already stamped. A claimer that loses a race puts back what it took and waits a tick.

	The claim carries the whole plan (access code, teams, mode), because the launch is split across
	servers: whoever forms the match reserves the server, and every server teleports ITS OWN members
	into that code. Nobody teleports anyone else's players.

	NOT EVERYONE IN THE QUEUE IS A MATCH. Rows are ordered by join time but seated within a skill band
	(SkillBand): the oldest unclaimed row anchors it, and only rows inside its band -- which widens with
	its wait and opens before the bot fill -- may be picked into the match. The rating travels on the
	row because the server reading it has no profile for anyone else's players.

	OFF WHEN THERE IS NOWHERE TO GO. A cross-server match has to meet on a reserved server, so this
	arms only where MatchLaunch would already teleport (MatchmakingConfig.MatchPlaceId, ranked's own
	place, never Studio). Otherwise every call here is a no-op and the local queue behaves exactly as
	it did.

	Entries expire on their own (ENTRY_TTL, re-upped by the tick), so a server that crashes mid-queue
	strands nobody: its rows fall out and the queue closes over them.
]]

local MemoryStoreService = game:GetService("MemoryStoreService")
local TeleportService = game:GetService("TeleportService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchModes = require(ReplicatedStorage.Config.MatchModes)
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local Log = require(ReplicatedStorage.Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchLaunch = Import("MatchLaunch")
local BotFill = require(script.Parent.BotFill)
local SkillBand = require(script.Parent.SkillBand)

local GlobalQueue = {}

-- Bumped when the entry shape changes: the map name is the only thing keeping an old server's rows
-- out of a new server's matches, and both are live at once through every deploy.
local SCHEMA = "gq1"
-- Long enough that a late tick (a MemoryStore hiccup, a busy server) doesn't drop someone out of a
-- queue they are still standing in; short enough that a dead server's rows go quickly.
local ENTRY_TTL = 90
local TICK = 2
-- One page is plenty: the biggest mode needs a dozen entries and reading further only spends budget.
local SCAN = 50
local CLAIM_ATTEMPTS = 2

type Claim = {
	code: string,
	teams: { { number } },
	expectedUserIds: { number },
	teamSize: number,
	modeId: string,
	by: string,
	-- The AI fill, when the match formed short of a full grid. MatchHost reads these off the plan the
	-- publishers carry over, exactly as it does for a match one server formed on its own.
	bots: number?,
	botTeamIds: { string }?,
}

type Entry = {
	jobId: string,
	members: { number },
	size: number,
	since: number,
	-- The skill band's rating for this group (SkillBand). Carried on the row rather than looked up,
	-- because the server reading it holds nothing but userIds it has no profile for. nil is unrated and
	-- races anybody -- which is also what an older server's rows look like through a deploy, so the
	-- schema does not need bumping for it.
	rating: number?,
	-- The group's OWN bot-fill deadline, in seconds from `since`. Carried for the same reason `rating`
	-- is: ranked's wait is a ladder read off the publisher's profile (RankConfig.BotFill) and no other
	-- server can look it up. Without it this queue timed every ranked row out on the casual
	-- MenuWaitFor -- half the wait the publisher was counting down to, so the cross-server fill beat
	-- the local one to players who had not finished waiting.
	fillAfter: number?,
	claim: Claim?,
	-- Taken back by its own server (see `release`). Skipped by every reader rather than deleted, so a
	-- withdrawal can be made atomic against a claim.
	withdrawn: boolean?,
}

-- `onClaimed` belongs to the ENTRY, not to the module: the Play menu and the queue pads both publish
-- here and each has to launch its own claim its own way (tickets and a status remote for one, a latched
-- station and `committed` for the other).
type Mine = { modeId: string, key: string, entry: Entry, onClaimed: Claimed }

local jobId = game.JobId
local mine: { [string]: Mine } = {}
local maps: { [string]: MemoryStoreSortedMap } = {}
local ticking = false
local warnedUnavailable = false

-- Fired with (members, claim) when a match this server has players in has been formed, by us or by
-- any other server. The publisher owns the teleport; this module only says that it may happen now.
export type Claimed = (members: { number }, claim: Claim) -> ()

local function mapFor(modeId: string): MemoryStoreSortedMap
	local m = maps[modeId]
	if not m then
		m = MemoryStoreService:GetSortedMap(SCHEMA .. ":" .. modeId)
		maps[modeId] = m
	end
	return m
end

-- A queue only has somewhere to send a formed match if a launch of this mode would teleport. Asked of
-- MatchLaunch rather than re-read off the config, so the two can never disagree about Studio, ranked's
-- own place or the tutorial's.
function GlobalQueue.available(modeId: string): boolean
	return MatchLaunch.destination(false, modeId) == MatchLaunch.Teleport
end

local function call(what: string, fn: () -> any): (boolean, any)
	local ok, res = pcall(fn)
	if not ok then
		if not warnedUnavailable then
			warnedUnavailable = true
			warn(`[GlobalQueue] MemoryStore unavailable ({what}): {res}. Falling back to this server's own`
				.. ` queue — check that API services are enabled for this place.`)
		end
		return false, nil
	end
	return true, res
end

-- Sort keys order the queue and must be comparable ACROSS servers, so this is shared server time
-- (GetServerTimeNow) in milliseconds rather than anything derived from a local clock.
local function sortKeyOf(since: number): number
	return math.floor(since * 1000)
end

-- Put a group on the shared queue. Yields. Returns the entry id to hand back to `release`, or nil
-- when the queue is unavailable — in which case the caller keeps its local-only behaviour and nothing
-- here has happened.
function GlobalQueue.publish(modeId: string, members: { number }, since: number, rating: number?,
	fillAfter: number?, onClaimed: Claimed): string?
	if not GlobalQueue.available(modeId) or #members == 0 then
		return nil
	end
	local key = `{jobId}:{sortKeyOf(since)}:{members[1]}`
	local entry: Entry = {
		jobId = jobId,
		members = table.clone(members),
		size = #members,
		since = since,
		rating = rating,
		fillAfter = fillAfter,
	}
	local ok = call("publish", function()
		mapFor(modeId):SetAsync(key, entry, ENTRY_TTL, sortKeyOf(since))
	end)
	if not ok then
		return nil
	end
	mine[key] = { modeId = modeId, key = key, entry = entry, onClaimed = onClaimed }
	GlobalQueue.start()
	return key
end

-- Take a group back off the shared queue: they left, or their own server matched or bot-filled them
-- first. Yields. Returns false when the entry was already CLAIMED — the match is formed and other
-- servers are teleporting into it, so this group is in it whether or not the local queue still thinks
-- so. The caller is told rather than silently overruled, since it holds the ticket it just cancelled.
function GlobalQueue.release(entryId: string?): boolean
	if not entryId then
		return true
	end
	local rec = mine[entryId]
	mine[entryId] = nil
	if not rec then
		return true
	end
	-- WITHDRAWN IS A WRITE, NOT A DELETE, because only a write is conditional: reading the row and then
	-- removing it leaves a gap where another server claims it in between, and those players would walk
	-- away from a match the rest of the grid is already travelling to. Marking it inside the transform
	-- is atomic against a claim — after this nobody can take the row, so the tidy-up remove below is
	-- safe, and a remove that fails only leaves a row every reader already skips.
	local claimed = false
	local marked = false
	call("release", function()
		mapFor(rec.modeId):UpdateAsync(rec.key, function(old: Entry?)
			if not old then
				return nil -- expired under us; nothing to take back
			end
			if old.claim then
				claimed = true
				return nil
			end
			old.withdrawn = true
			marked = true
			return old, sortKeyOf(old.since)
		end, ENTRY_TTL)
		if marked then
			mapFor(rec.modeId):RemoveAsync(rec.key)
		end
	end)
	return not claimed
end

-- Re-up the TTL on one of our entries and read back whatever another server wrote onto it. One call
-- does both: the transform sees the current value, which is the only place a claim can appear.
local function refresh(rec: Mine): Entry?
	local seen: Entry? = nil
	local ok = call("refresh", function()
		mapFor(rec.modeId):UpdateAsync(rec.key, function(old: Entry?)
			seen = old
			if old and old.claim then
				return nil -- never overwrite a claim; deliver() acts on it
			end
			-- A missing `old` is an entry that expired under us (a long MemoryStore stall). Writing ours
			-- back heals it in place rather than dropping a player who is still waiting.
			return old or rec.entry, sortKeyOf(rec.entry.since)
		end, ENTRY_TTL)
	end)
	if not ok then
		return nil
	end
	return seen
end

-- The oldest set of unclaimed entries that PACKS into this mode's teams exactly, and the teams it
-- packs into. Picking and dealing are ONE pass on purpose: counting to `needed` first and dealing
-- afterwards can select a set that cannot be seated — {4,3,3} adds up to a 5v5 and does not fit in one
-- — and the group with nowhere to sit then arrives on no side at all, which the far side reads as a
-- short grid it can do nothing about.
--
-- A group that will not fit anywhere is stepped over, never split: a party split across a launch
-- boundary is bad enough inside one server, and here the halves would be on different ones. It stays
-- at the head of the queue for the next match, which is where its wait deserves it to be.
local function pick(rows: { any }, teamCount: number, teamSize: number, head: Entry, now: number,
	openAfter: number): ({ Entry }?, { string }?, { { number } }?)
	local needed = teamCount * teamSize
	local picked: { Entry } = {}
	local keys: { string } = {}
	local teams: { { number } } = {}
	for _ = 1, teamCount do
		table.insert(teams, {})
	end

	local count = 0
	for _, row in rows do
		local e = row.value
		if type(e) ~= "table" or e.claim or e.withdrawn or type(e.size) ~= "number" then
			continue
		end
		if not SkillBand.compatible(head, e, now, openAfter) then
			continue
		end
		for _, team in teams do
			if #team + e.size <= teamSize then
				for _, uid in e.members do
					table.insert(team, uid)
				end
				table.insert(picked, e)
				table.insert(keys, row.key)
				count += e.size
				break
			end
		end
		if count == needed then
			return picked, keys, teams
		end
	end
	return nil, nil, nil
end

-- Stamp the plan onto one entry, refusing one that has gone or that another server got first.
local function claimOne(modeId: string, key: string, claim: Claim): boolean
	local won = false
	for attempt = 1, CLAIM_ATTEMPTS do
		won = false
		local ok = call("claim", function()
			mapFor(modeId):UpdateAsync(key, function(old: Entry?)
				if not old or old.claim or old.withdrawn then
					return nil
				end
				old.claim = claim
				won = true
				return old, sortKeyOf(old.since)
			end, ENTRY_TTL)
		end)
		if ok then
			break
		end
		if attempt < CLAIM_ATTEMPTS then
			task.wait(0.5)
		end
	end
	return won
end

-- Undo our own claims after losing the race for one of the entries. Only ever clears a claim WE
-- wrote: the server that beat us is already teleporting on the strength of its own.
local function unclaim(modeId: string, keys: { string })
	for _, key in keys do
		call("unclaim", function()
			mapFor(modeId):UpdateAsync(key, function(old: Entry?)
				if not old or not old.claim or old.claim.by ~= jobId then
					return nil
				end
				old.claim = nil
				return old, sortKeyOf(old.since)
			end, ENTRY_TTL)
		end)
	end
end

-- THE SHARED QUEUE'S OWN BOT FILL. `pick` above forms a full grid or nothing, which is the right
-- answer while a mode can gather one -- but a twelve-seat free-for-all spread over four servers has
-- eight people in it and no way to become twelve, and each server timing out into its own three-human
-- race is the worst of both halves. This forms the match those eight are already in, with AI in the
-- seats nobody is coming for.
--
-- SHAPED LIKE THE LOCAL FILL (BotFill.shape), so the same cap decides how thin a grid may get and a
-- cross-server fill can never be a format the single-server one would have refused. Teams are dealt
-- into the SHAPE, not the mode, because the shape is what may have fewer sides.
local function pickShort(rows: { any }, teamCount: number, teamSize: number, minHumans: number,
	head: Entry, now: number, openAfter: number)
	: ({ Entry }?, { string }?, { { number } }?, BotFill.Shape?)
	local needed = teamCount * teamSize
	local picked: { Entry } = {}
	local keys: { string } = {}
	local sizes: { number } = {}
	local humans = 0
	for _, row in rows do
		local e = row.value
		if type(e) ~= "table" or e.claim or e.withdrawn or type(e.size) ~= "number" then
			continue
		end
		if e.size > teamSize or humans + e.size > needed then
			continue -- a group that cannot sit on one side is stepped over, never split
		end
		if not SkillBand.compatible(head, e, now, openAfter) then
			continue
		end
		table.insert(picked, e)
		table.insert(keys, row.key)
		table.insert(sizes, e.size)
		humans += e.size
	end
	if humans < minHumans or humans == 0 then
		return nil, nil, nil, nil
	end
	local shape = BotFill.shape(sizes, teamCount, teamSize)
	if not shape then
		return nil, nil, nil, nil
	end
	local teams: { { number } } = {}
	for _ = 1, shape.teamCount do
		table.insert(teams, {})
	end
	for _, e in picked do
		for _, team in teams do
			if #team + e.size <= shape.teamSize then
				for _, uid in e.members do
					table.insert(team, uid)
				end
				break
			end
		end
	end
	return picked, keys, teams, shape
end

-- How long the shared queue may hold this mode before it fills with bots. Deliberately EARLIER than
-- the local fill each publisher is counting down to (MenuWaitFor): both fire on the same wait, and
-- whichever gets there first takes the players -- so the shared queue gets first refusal and the
-- local one is the fallback for when it produced nothing. Without the lead the local fill always won
-- and the cross-server path would only ever form a full grid.
local GLOBAL_LEAD = 5
local function fillAgeFor(modeId: string): number
	local wait = MatchmakingConfig.MenuWaitFor(modeId)
	return if wait > 0 then math.max(wait - GLOBAL_LEAD, 1) else math.huge
end

-- The same, for the entry anchoring this match: its publisher's own wait, which is the only one that
-- knows where on the ranked ladder the group sits. A row with none is an older server's, and falls
-- back to the mode's number.
local function fillAgeOf(head: Entry, modeId: string): number
	local wait = head.fillAfter
	if wait == nil then
		return fillAgeFor(modeId)
	end
	return if wait > 0 then math.max(wait - GLOBAL_LEAD, 1) else math.huge
end

-- Do these entries come from more than one server?
local function spansServers(entries: { Entry }): boolean
	local first: string? = nil
	for _, e in entries do
		if first == nil then
			first = e.jobId
		elseif e.jobId ~= first then
			return true
		end
	end
	return false
end

-- Try to form one match on this mode. Yields throughout (a range read, a reservation, a claim per
-- entry), which is why the tick runs on its own thread.
local function tryForm(modeId: string)
	local mode = MatchModes.byId(modeId)
	if not mode then
		return
	end
	local ok, rows = call("range", function()
		return mapFor(modeId):GetRangeAsync(Enum.SortDirection.Ascending, SCAN)
	end)
	if not ok or type(rows) ~= "table" or #rows == 0 then
		return
	end
	-- ONE CLAIMER PER MATCH, chosen by the queue itself: the server that published the oldest entry
	-- still waiting. Every server reads the same order, so exactly one gets past this line and the rest
	-- never reserve a server they would have to throw away. The conditional claims below cover the
	-- window where two servers disagree about the head because one of them read a moment earlier.
	--
	-- CLAIMED ROWS ARE SKIPPED rather than ending the search: a row whose owner claimed it and then
	-- died sits at the head until its TTL runs out, and treating that as "not our turn" would stop
	-- every server forming anything for a minute and a half over one crash.
	local head: Entry? = nil
	for _, row in rows do
		local e = row.value
		if type(e) == "table" and not e.claim and not e.withdrawn then
			head = e
			break
		end
	end
	if not head or head.jobId ~= jobId then
		return
	end
	-- ANCHORED ON THE HEAD, which is also the widest band in the queue: it has waited longest, so a
	-- group it refuses every younger row refuses too. The band opens at its own ceiling or at this
	-- mode's bot fill, whichever lands first -- past that the head races whoever is here.
	local now = workspace:GetServerTimeNow()
	local fillAge = fillAgeOf(head, modeId)
	local openAfter = SkillBand.openFor(fillAge)
	local picked, keys, teams = pick(rows, mode.teamCount, mode.teamSize, head, now, openAfter)
	local shape: BotFill.Shape? = nil
	if not picked then
		-- No full grid. Two reasons to form one anyway, both the cross-server twin of what the local
		-- queue already does: enough humans to be a race (EarlyLaunchHumans), or a head entry that has
		-- waited out the mode's search. Either way the empty seats become AI rather than the same people
		-- timing out into one short race per server.
		local seats = MatchModes.needed(mode)
		local early = MatchmakingConfig.EarlyLaunchFor(modeId, seats)
		local aged = now - head.since >= fillAge
		local minHumans = if aged then 1 elseif early > 0 then early else 0
		if minHumans > 0 then
			picked, keys, teams, shape = pickShort(rows, mode.teamCount, mode.teamSize, minHumans,
				head, now, openAfter)
		end
		-- ONLY WHEN IT SPANS SERVERS. A short grid drawn entirely from one server is that server's own
		-- bot fill with a teleport bolted on: the same people, the same AI, and a loading screen each way
		-- for a match that could have run on the arena they are standing next to. Left for the local fill,
		-- which is seconds behind this by GLOBAL_LEAD and races them where they are.
		if picked and not spansServers(picked) then
			return
		end
	end
	if not picked or not keys or not teams then
		return
	end

	local codeOk, code = call("reserve", function()
		return TeleportService:ReserveServer(MatchLaunch.targetPlaceFor(modeId))
	end)
	if not codeOk or type(code) ~= "string" then
		return
	end

	local roster: { number } = {}
	for _, e in picked do
		for _, uid in e.members do
			table.insert(roster, uid)
		end
	end
	local seated = teams :: { { number } }
	local botTeamIds = if shape
		then BotFill.teamIds(shape, function(i)
			return if seated[i] then #seated[i] else 0
		end)
		else nil
	local claim: Claim = {
		code = code,
		teams = teams,
		expectedUserIds = roster,
		teamSize = if shape then shape.teamSize else mode.teamSize,
		modeId = modeId,
		by = jobId,
		bots = if botTeamIds and #botTeamIds > 0 then #botTeamIds else nil,
		botTeamIds = if botTeamIds and #botTeamIds > 0 then botTeamIds else nil,
	}

	local taken: { string } = {}
	for _, key in keys do
		if not claimOne(modeId, key, claim) then
			-- Another server formed a match out of one of these while we were reserving. Put back only
			-- what we took and let the next tick read the queue as it now is.
			unclaim(modeId, taken)
			Log.printf("[GlobalQueue] %s claim lost on entry %d/%d — retrying next tick",
				modeId, #taken + 1, #keys)
			return
		end
		table.insert(taken, key)
	end

	local servers: { [string]: boolean } = {}
	local spread = 0
	for _, e in picked do
		if not servers[e.jobId] then
			servers[e.jobId] = true
			spread += 1
		end
	end
	Log.printf("[GlobalQueue] %s formed: %d player(s) from %d server(s)%s", modeId, #roster, spread,
		if claim.bots then string.format(" + %d bot(s) as %s", claim.bots, BotFill.label(shape :: BotFill.Shape))
		else "")
end

-- Hand a claim to whoever owns the launch, then drop the entry: the plan is in flight and the row has
-- no more work to do. Removed rather than left to expire, so a player who lands, races and comes back
-- inside the TTL is not standing in a queue they already left.
local function deliver(rec: Mine, claim: Claim)
	mine[rec.key] = nil
	call("consume", function()
		mapFor(rec.modeId):RemoveAsync(rec.key)
	end)
	local ok, err = pcall(rec.onClaimed, rec.entry.members, claim)
	if not ok then
		warn(`[GlobalQueue] claim handler errored for {rec.modeId}: {err}`)
	end
end

-- One ticker for every queue we hold entries in, started on the first publish and left running: it
-- costs a table scan while `mine` is empty, and stopping it is a race against the next player pressing
-- Play. Each pass refreshes our own rows (which is also how a claim reaches us), then tries to form on
-- the modes where we might own the head.
function GlobalQueue.start()
	if ticking then
		return
	end
	ticking = true
	task.spawn(function()
		while true do
			task.wait(TICK)
			-- A snapshot, because everything below yields and both halves rewrite `mine`: a delivered
			-- claim removes its own row, and the launch it triggers can pull other groups out of the
			-- queue underneath us.
			local rows: { Mine } = {}
			local modes: { [string]: boolean } = {}
			for _, rec in mine do
				table.insert(rows, rec)
				modes[rec.modeId] = true
			end
			for _, rec in rows do
				if mine[rec.key] then
					local seen = refresh(rec)
					if seen and seen.claim and mine[rec.key] then
						deliver(rec, seen.claim)
					end
				end
			end
			for modeId in modes do
				local formed, err = pcall(tryForm, modeId)
				if not formed then
					warn(`[GlobalQueue] form failed for {modeId}: {err}`)
				end
			end
		end
	end)
end

return GlobalQueue
