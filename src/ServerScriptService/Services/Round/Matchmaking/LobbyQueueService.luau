--@title: LobbyQueueService
--[[@description:
	Pad-based matchmaking. Each "Queue <mode> <n>" station has N stand pads; a player
	standing on a pad claims a slot (walking off releases it). When every pad in a
	station is occupied, a short countdown runs and the party is handed to MatchLaunch,
	which decides between a reserved match server and running it here. This module owns
	occupancy and the countdown; it does not know how a match starts.

	A station that does NOT fill spends its wait, then gets one more window (PAD_GLOBAL_GRACE) on the
	cross-server queue before its empty seats become bots — an opponent standing on a pad in another
	server beats an AI one. A station that fills is untouched by that: it launches here, on an arena,
	with the people who walked up to it.

	A short-handed station can also be started by hand: ONE press of Start on the queue card runs the
	same countdown early. It needs two occupied pads —
	uneven shapes (3v1, 1v2) are startable, an empty other side is not — and it stays closed
	(`startOpen`) for START_OPEN_AFTER seconds, which the card spends recruiting on its InviteFriends
	banner instead.

	The per-station occupancy snapshot ({ [stationName] = { capacity, count, countdown,
	pads = { [i]=userId } } }) drives QueueDisplay, which renders the station screens +
	teleporters server-side (built once, replicated to every client).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local QueueLayout = require(Shared.QueueLayout)
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local MatchLayer = require(Shared.MatchLayer)
local Zones = require(Shared.Zones)
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchService = Import("MatchService")
local QueueDisplay = Import("QueueDisplay")
local MatchLaunch = Import("MatchLaunch")
local MatchmakingService = Import("MatchmakingService")
local BotFill = require(script.Parent.BotFill)
local GlobalQueue = require(script.Parent.GlobalQueue)
local MatchModes = require(ReplicatedStorage.Config.MatchModes)
local ZoneService = Import("ZoneService")
local Analytics = Import("Analytics")

-- 20Hz. Nothing about a pad is client-predicted, so this poll IS the latency between stepping on one
-- and the beams + VS strip appearing — at 4Hz that was a quarter second of nothing happening before
-- the round trip even started. The tick is a distance test per player and a string compare; see
-- displayKey, which replaced a per-tick JSONEncode of the whole snapshot.
local POLL_INTERVAL = 0.05
local PAD_RADIUS = 7 -- XZ studs from pad center to count as "standing on it"
local PAD_EXIT_SLACK = 1.5 -- extra studs before an already-queued player loses the pad (anti-flicker)
local PAD_Y_BAND = 8 -- vertical tolerance (HRP sits above the pad top)
-- Upward tolerance for a player who already holds a seat. A default jump clears PAD_Y_BAND, and losing
-- the pad mid-air freed the seat, emptied the pad and reset the countdown for everyone stood on it.
local PAD_JUMP_BAND = 24
local COUNTDOWN_SECONDS = 3
-- How long a station that CAN start but isn't full waits for the seats to fill before starting
-- short-handed. Nobody is dropped when it fires: whoever is on the pads is the team they play, and
-- with pad bot fill on (MatchmakingConfig.PadBotFillSeconds) the empty seats become AI racers instead
-- of launching a smaller format. PadBotFillSeconds, NOT BotFillSeconds: a pad you stand on and a queue
-- you cannot see out of are not the same kind of waiting, so the two are tuned separately. The wait
-- is per MODE (MatchmakingConfig.PadWaitSeconds): a 1v1 has one seat to dress and a 5v5 has nine.
local WAIT_FALLBACK = 45
-- Cap on how long a launched station stays latched waiting for its party to leave (see launch).
local LAUNCH_RELEASE_TIMEOUT = 30
-- One more window on the CROSS-SERVER queue after a station's own wait runs out, before its empty
-- seats become bots. Short on purpose: it is spent by someone who has already stood on a pad for
-- PadWaitSeconds, and a real opponent from another server is worth a few more seconds but not another
-- full wait.
local PAD_GLOBAL_GRACE = 15

local LobbyQueueService = {}

local stations: { QueueLayout.Station } = {}
-- Per-station runtime: each pad holds a TEAM (a list of userIds, up to station.teamSize), plus a
-- countdown deadline. One pad = one team.
type Runtime = {
	occupants: { [number]: { number } },
	deadline: number?, -- full house: the short countdown before it launches
	waitUntil: number?, -- short-handed: launch with whoever is standing here when this runs out
	launching: boolean,
	party: { number },
	-- The cross-server window (see padSeekStep). `sought` is spent-once per wait, so a station falls
	-- through to bots on the second expiry rather than looking forever.
	sought: boolean?,
	seekId: string?,
}
local runtime: { [string]: Runtime } = {}
local lastBroadcast: string? = nil

-- Players already handed to MatchLaunch. Their bodies keep standing on the pad for a while — an
-- in-lobby match sets MatchId a frame later (MatchManager:Begin spawns the run), a teleport takes
-- seconds — and every one of those frames used to re-count them as queued: the station read "full"
-- with a spent countdown, so the card they were leaving behind froze on 0 and the panels on "Starting…".
-- Committed means OUT of the queue, whatever their body is still doing.
local committed: { [number]: boolean } = {}

-- Mirrors the live InQueue attribute so the poll only writes on a flip. Tracks the ATTRIBUTE
-- rather than what we last asked for: ZoneService both revokes the flag on its own (entering a match
-- or spectate) and drops a `true` while the player outranks the queue zone, either of which would
-- strand a memo of our intent permanently out of sync.
local queueFlag: { [Player]: boolean } = {}
local queueFlagConns: { [Player]: RBXScriptConnection } = {}

-- Leave, pressed on the queue card, while still physically stood on the pad. Held until they actually
-- step off it (recomputeOccupancy clears it), so the pad doesn't re-claim them a frame later — and so
-- walking back on is what re-queues them, which is the same gesture that queued them the first time.
local optOut: { [Player]: boolean } = {}
-- Who has already been told the pad they are stood on is full. Standing on one is a 20Hz condition and
-- a toast per tick is a wall of red, so it is said once per arrival and re-armed by stepping off.
local fullNotified: { [number]: boolean } = {}
-- Start, pressed on the queue card: a vote to skip the wait timer. Stored as the STATION it was cast
-- on rather than a bare flag, so stepping off a pad (or onto another station) drops it without
-- anything having to notice — see the prune at the end of recomputeOccupancy.
local readyVote: { [number]: string } = {}
local leaveLimit = RateLimit.New(3)
local joinLimit = RateLimit.New(3)
local startLimit = RateLimit.New(4)

local function trackQueueFlag(player: Player)
	if queueFlagConns[player] then
		return
	end
	queueFlag[player] = player:GetAttribute(Zones.QUEUE_ATTR) == true
	queueFlagConns[player] = player:GetAttributeChangedSignal(Zones.QUEUE_ATTR):Connect(function()
		queueFlag[player] = player:GetAttribute(Zones.QUEUE_ATTR) == true
	end)
end

local function untrackQueueFlag(player: Player)
	local conn = queueFlagConns[player]
	if conn then
		conn:Disconnect()
	end
	queueFlagConns[player] = nil
	queueFlag[player] = nil
end

local function rt(name: string): Runtime
	local r = runtime[name]
	if not r then
		r = { occupants = {}, deadline = nil, waitUntil = nil, launching = false, party = {} }
		runtime[name] = r
	end
	return r
end

local function waitSecondsFor(station: QueueLayout.Station): number
	local secs = MatchmakingConfig.PadWaitFor(station.mode)
	return if secs > 0 then secs else WAIT_FALLBACK
end

-- Closest pad (across all stations) a player is currently standing on, or nil.
local function padUnderPlayer(player: Player): (QueueLayout.Station?, number?, number)
	local character = player.Character
	local hrp = character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hrp then
		return nil, nil, math.huge
	end
	if player:GetAttribute(Zones.TRAINING_ATTR) == true then
		return nil, nil, math.huge
	end
	-- Deliberately NOT excluding players with the garage open. InGarage is client-asserted, so letting
	-- it release a pad would hand the client a lever to hold a matchmaking slot indefinitely. Being
	-- matched out of the showroom is handled where it belongs: ZoneService revokes the garage flag on
	-- entering a match, and the client's Garage transition owner tears the room down on that.
	-- In an active match (instancing): not available to matchmake.
	local matchId = player:GetAttribute("MatchId")
	if MatchLayer.isMatch(matchId) then
		return nil, nil, math.huge
	end
	-- Handed to a match already: the pad is free the instant the party is committed, not whenever the
	-- match gets round to stamping them.
	if committed[player.UserId] then
		return nil, nil, math.huge
	end
	-- A Play-menu ticket used to release the pad here. It's the other way round now: stepping onto a
	-- pad ENDS the menu search (dropped at the call site, which is where a side effect belongs), because
	-- the pad is what the player is looking at. Holding both would commit them to two matchmaking flows.
	local pos = hrp.Position
	-- Someone already queued keeps their slot a little past the edge. Without it a player parked on the
	-- boundary flickers in and out at the poll rate, and the poll is 20Hz — that's a strobing beam and a
	-- VS strip rebuilt twenty times a second.
	local slack = if queueFlag[player] then PAD_EXIT_SLACK else 0
	local upBand = if queueFlag[player] then PAD_JUMP_BAND else PAD_Y_BAND
	local bestStation, bestPad, bestDist = nil, nil, math.huge
	for _, station in stations do
		for _, pad in station.pads do
			local dy = pos.Y - pad.center.Y
			if dy <= upBand and -dy <= PAD_Y_BAND then
				local dx, dz = pos.X - pad.center.X, pos.Z - pad.center.Z
				local d2 = dx * dx + dz * dz
				local radius = (pad.radius or PAD_RADIUS) + slack
				if d2 <= radius * radius and d2 < bestDist then
					bestStation, bestPad, bestDist = station, pad.index, d2
				end
			end
		end
	end
	return bestStation, bestPad, bestDist
end

-- Recompute every station's occupancy from current player positions. A SEAT IS KEPT: once a player
-- holds a slot they hold it until they step off, and only free slots are handed out.
--
-- This used to rebuild every pad from scratch each tick and give the slots to the nearest `teamSize`
-- claimants, which meant a 5th player walking onto a full pad silently evicted whoever happened to be
-- a stud further from the centre — someone who never moved, was already queued, and would then watch
-- the match launch without them. It also re-sorted the survivors by live distance, so the avatars
-- shuffled between slots (and re-fired the client's join punch) whenever anyone drifted.
local function recomputeOccupancy()
	type Claim = { uid: number, station: string, pad: number, teamSize: number, dist: number }
	local claims: { Claim } = {}
	local claimedKey: { [number]: string } = {}
	for _, player in Players:GetPlayers() do
		local station, padIndex, dist = padUnderPlayer(player)
		if station and MatchmakingService.HasTicket(player.UserId) then
			MatchmakingService.DropQueuedGroup(player.UserId)
		end
		if optOut[player] then
			if station == nil then
				optOut[player] = nil -- off the pad under their own steam; the next step back on queues them
			else
				station, padIndex = nil, nil
			end
		end
		if station and padIndex then
			claimedKey[player.UserId] = station.name .. "#" .. padIndex
			table.insert(claims, {
				uid = player.UserId, station = station.name, pad = padIndex,
				teamSize = station.teamSize, dist = dist,
			})
		end
	end

	-- Release the seats of anyone no longer stood on the pad holding them — walked off, pressed Leave,
	-- entered a match, left the server. Compacted rather than left as a hole, so `#team` stays the
	-- honest count every caller below reads it as.
	local seated: { [number]: boolean } = {}
	local seatedStation: { [number]: string } = {}
	for name, r in runtime do
		for padIndex, team in r.occupants do
			local key = name .. "#" .. padIndex
			for i = #team, 1, -1 do
				if claimedKey[team[i]] == key then
					seated[team[i]] = true
					seatedStation[team[i]] = name
				else
					table.remove(team, i)
				end
			end
		end
	end

	-- Nearest first, so when two players step on at once the last seat goes to whoever is actually
	-- stood on the thing. Past that the pad is full and hands out nothing.
	table.sort(claims, function(a, b)
		return a.dist < b.dist
	end)
	local blocked: { [number]: string } = {} -- uid -> station that had no room for them
	for _, claim in claims do
		if not seated[claim.uid] then
			local r = rt(claim.station)
			local team = r.occupants[claim.pad]
			if not team then
				team = {}
				r.occupants[claim.pad] = team
			end
			if #team < claim.teamSize then
				table.insert(team, claim.uid)
				seated[claim.uid] = true
				seatedStation[claim.uid] = claim.station
			else
				blocked[claim.uid] = claim.station
			end
		end
	end

	-- Tell them, once. Without this the pad simply ignores you: no slot, no card, no countdown, and
	-- (since the eviction bug was fixed) nothing visibly happening at all.
	for uid in fullNotified do
		if blocked[uid] == nil then
			fullNotified[uid] = nil -- stepped off, or a seat opened up: say it again next time
		end
	end
	for uid, stationName in blocked do
		if not fullNotified[uid] then
			fullNotified[uid] = true
			local p = Players:GetPlayerByUserId(uid)
			if p then
				Network:FireClient("QueuePadFull", p, stationName)
			end
		end
	end

	-- A Start vote belongs to the station it was cast on. Comparing against where they are seated NOW
	-- drops it when they step off, when they walk to another station, and when a match claims them —
	-- all three without a case of their own.
	for uid, stationName in readyVote do
		if seatedStation[uid] ~= stationName then
			readyVote[uid] = nil
		end
	end

	-- Queued means SEATED, not merely stood on a pad. Someone overflowing a full pad is not in the team
	-- that launches, and flagging them InQueue put them on a card, in a countdown and in nothing else.
	for _, player in Players:GetPlayers() do
		local queued = seated[player.UserId] == true
		if queueFlag[player] ~= queued then
			ZoneService.setFlag(player, Zones.QUEUE_ATTR, queued)
			queueFlag[player] = player:GetAttribute(Zones.QUEUE_ATTR) == true
		end
	end
end

local function occupantCount(station: QueueLayout.Station): number
	local n = 0
	for _, team in rt(station.name).occupants do
		n += #team
	end
	return n
end

-- Pads with anyone on them. Two of those is a match: a 3v3 station that never fills starts 1v1 or
-- 2v2 on the wait timer, and a 3v3v3 starts 2v2v1 — the pads carry the teams, so a short-handed
-- launch is the same launch with smaller teams.
local function occupiedPads(station: QueueLayout.Station): number
	local n = 0
	local occ = rt(station.name).occupants
	for _, pad in station.pads do
		local team = occ[pad.index]
		if team and #team > 0 then
			n += 1
		end
	end
	return n
end

-- Full = every pad has its full team (all slots taken).
local function isFull(station: QueueLayout.Station): boolean
	if #station.pads == 0 then
		return false
	end
	local occ = rt(station.name).occupants
	for _, pad in station.pads do
		local team = occ[pad.index]
		if not team or #team < station.teamSize then
			return false
		end
	end
	return true
end

-- Can this station be started by hand? It needs someone to race, which is the same bar the wait timer
-- uses: two occupied pads. Uneven is fine and deliberate — 3v1, 3v2 and 1v2 are all startable. What it
-- rules out is a full team starting against an empty station.
local function canStartEarly(station: QueueLayout.Station): boolean
	return occupiedPads(station) >= 2
end

-- How many of the players seated here have pressed Start, out of how many are seated.
local function startVotes(station: QueueLayout.Station): (number, number)
	local ready, total = 0, 0
	for _, team in rt(station.name).occupants do
		for _, uid in team do
			total += 1
			if readyVote[uid] == station.name then
				ready += 1
			end
		end
	end
	return ready, total
end

-- Start is not offered the moment a rival turns up: the opening seconds belong to filling the seats,
-- and the card spends them recruiting on its InviteFriends banner instead. A fixed count rather than a
-- share of the wait, so retuning the bot-fill timer can't silently move it — and clamped to the wait,
-- because a window that outlasts the timer is a button nobody ever sees.
local START_OPEN_AFTER = 8
local function isStartOpen(station: QueueLayout.Station): boolean
	if not canStartEarly(station) then
		return false
	end
	local r = rt(station.name)
	-- Already counting down. startReady is re-derived every tick, so closing this now would cancel the
	-- very countdown the votes opened.
	if r.deadline then
		return true
	end
	if not r.waitUntil then
		return false
	end
	local total = waitSecondsFor(station)
	local waited = total - ((r.waitUntil :: number) - os.clock())
	return waited >= math.min(START_OPEN_AFTER, total)
end

-- ONE press is enough. It used to need every seated player, which meant the short-handed station the
-- button exists for -- a lone racer facing a full pad -- could never start: their single vote was 1 of
-- 3 and the card sat on "READY 1/3" until the wait timer ran out. Everyone standing here queued to
-- race, so the only thing a press decides is whether they race NOW.
local function startReady(station: QueueLayout.Station): boolean
	if not isStartOpen(station) then
		return false
	end
	local ready = startVotes(station)
	return ready > 0
end

-- Which seated players are ready, for the card (it draws its own button off whether YOU are in here).
local function readyIds(station: QueueLayout.Station): { [number]: boolean }
	local ids: { [number]: boolean } = {}
	for _, team in rt(station.name).occupants do
		for _, uid in team do
			if readyVote[uid] == station.name then
				ids[uid] = true
			end
		end
	end
	return ids
end

-- The station a player currently holds a seat at, or nil. Their vote is scoped to it.
local function stationOf(userId: number): string?
	for name, r in runtime do
		for _, team in r.occupants do
			if table.find(team, userId) then
				return name
			end
		end
	end
	return nil
end

local function stationPlayers(station: QueueLayout.Station): { Player }
	local players: { Player } = {}
	for _, team in rt(station.name).occupants do
		for _, uid in team do
			local p = Players:GetPlayerByUserId(uid)
			if p then
				table.insert(players, p)
			end
		end
	end
	return players
end

-- Where a player pressing Join on the lobby queue board should be put down: the first pad of that
-- station with room left. nil when the station is full or unknown — the board is a snapshot old, so
-- "the seat went" is a normal answer, not an error.
local function freeStand(stationName: string): CFrame?
	for _, station in stations do
		if station.name == stationName then
			local occ = rt(station.name).occupants
			for _, pad in station.pads do
				local team = occ[pad.index]
				if not team or #team < station.teamSize then
					return pad.stand
				end
			end
			return nil
		end
	end
	return nil
end

local function uncommit(r: Runtime)
	for _, uid in r.party do
		committed[uid] = nil
	end
	table.clear(r.party)
end

-- Every member is out of this server's queue for good: gone, or carrying the MatchId an in-lobby
-- match stamps on them.
-- Stop offering this station's party to the other servers (see padSeekStep). Idempotent, and every
-- route out of the window goes through it: a launch here, a full house, an emptied station.
local function releasePadSeek(r: Runtime)
	local id = r.seekId
	r.seekId = nil
	r.sought = false
	if id then
		task.spawn(GlobalQueue.release, id)
	end
end

local function partyGone(r: Runtime): boolean
	for _, uid in r.party do
		local p = Players:GetPlayerByUserId(uid)
		if p then
			local matchId = p:GetAttribute("MatchId")
			if not (MatchLayer.isMatch(matchId)) then
				return false
			end
		end
	end
	return true
end

local function launch(station: QueueLayout.Station)
	local r = rt(station.name)
	if r.launching then
		return
	end
	r.launching = true
	releasePadSeek(r) -- launching here: stop offering this party to the other servers
	-- Spent the moment it fires. Nothing below clears these while the party is still standing here, and
	-- a deadline in the past renders as a countdown pinned at 0 on both the card and the pad panels.
	r.deadline, r.waitUntil = nil, nil

	-- One pad = one team, in pad order. The roster is read back OUT of the teams rather than off the
	-- occupancy table: those are the players this station is actually launching, and anything else the
	-- runtime happens to hold (a pad index this station doesn't own) would ride along teamless.
	local teams: { { number } } = {}
	local players: { Player } = {}
	for _, pad in station.pads do
		local team = r.occupants[pad.index]
		if team and #team > 0 then
			local side: { number } = {}
			for _, uid in team do
				local p = Players:GetPlayerByUserId(uid)
				-- Parent check too: someone can leave between the pad poll and this read, and a Player
				-- already out of the tree would ride into the match as a racer who can never finish.
				if p and p.Parent == Players then
					table.insert(side, uid)
					table.insert(players, p)
				end
			end
			if #side > 0 then
				table.insert(teams, side)
			end
		end
	end

	table.clear(r.party)
	for _, p in players do
		committed[p.UserId] = true
		table.insert(r.party, p.UserId)
	end

	-- AI racers in the seats the humans left empty, so a station that timed out short-handed still
	-- races rather than running a 1v0. The tag is the team INDEX (one pad = one team), which is what
	-- Match reads sides off — see docs/bots.md. A station that filled needs none.
	--
	-- The SHAPE shrinks to what the humans present can hold (MatchmakingConfig.MaxBotsPerHuman): one
	-- player on a 2v2 station races a 1v1, not three bots. Each pad's occupants own their side — you
	-- cannot be moved off the pad you are standing on — so the shape is pinned.
	local botTeamIds: { string } = {}
	local teamSize = station.teamSize
	if MatchmakingConfig.PadBotFillSeconds > 0 then
		local sizes: { number } = {}
		for _, side in teams do
			table.insert(sizes, #side)
		end
		local shape = BotFill.shape(sizes, #station.pads, station.teamSize, true)
		if shape then
			teamSize = shape.teamSize
			botTeamIds = BotFill.teamIds(shape, function(i)
				return if teams[i] then #teams[i] else 0
			end)
		end
	end

	-- Everything the launch latched, handed back. Idempotent, and the ONLY way out of `launching`.
	local function release()
		uncommit(r) -- still standing on their pads: give them the queue back
		r.launching = false
		r.deadline, r.waitUntil = nil, nil
	end

	-- pcall because `committed` is already stamped on this party: a throw out of MatchLaunch (Begin
	-- erroring, a bad map) would leave the station latched and every member permanently committed —
	-- unable to queue, duel or matchmake for the rest of the server's life, with nothing to clear it.
	local started, err = pcall(MatchLaunch.start, {
		players = players,
		teams = teams,
		modeId = station.mode,
		teamSize = teamSize,
		bots = if #botTeamIds > 0 then #botTeamIds else nil,
		botTeamIds = if #botTeamIds > 0 then botTeamIds else nil,
		-- A station that FILLED with humans races on an arena here: the pads are the thing you walk up
		-- to in this server with the people stood next to you. One that timed out and dressed its empty
		-- seats with AI is a different match — nobody in this lobby is waiting to watch it — so it takes
		-- its own reserved server, where the party is alone behind an access code and the arena it would
		-- have eaten stays free (MatchmakingConfig.PadBotMatchesGoPrivate; 1v1 is exempt). Falls back to
		-- an in-lobby arena on its own when no match place is armed or in Studio.
		runHere = #botTeamIds == 0 or MatchmakingConfig.PadBotMatchRunsHere(station.mode),
	}, function(ok, reason)
		if not ok then
			warn(string.format("[LobbyQueueService] station %q could not launch (%d player(s)): %s — the countdown restarts",
				station.name, #players, tostring(reason)))
			release()
			return
		end
		-- Hold the latch until the PARTY is gone, not until the pads are empty. On the old test one
		-- bystander who stepped on after the launch kept the station latched for the whole timeout —
		-- and a latched station still takes players, still lights its beams, and never counts down.
		task.spawn(function()
			local deadline = os.clock() + LAUNCH_RELEASE_TIMEOUT
			repeat
				task.wait(1)
			until partyGone(r) or os.clock() > deadline
			release()
		end)
	end)
	if not started then
		warn(string.format("[LobbyQueueService] station %q threw while launching (%d player(s)): %s — releasing the party",
			station.name, #players, tostring(err)))
		release()
	end
end

-- THE PAD'S LAST RESORT BEFORE BOTS. A station whose wait ran out short-handed used to dress its empty
-- seats with AI there and then. A real opponent standing on a pad in ANOTHER server beats that, and by
-- this point the people-stood-next-to-you the pads exist for have not turned up — so the timer buys one
-- window on the cross-server queue (GlobalQueue) first.
--
-- A station that FILLS is untouched by all of this: it launches here, on an arena, with the people who
-- walked up to it. Nothing is latched while the window is open either — anyone stepping on can still
-- fill the station, and that launch wins.

-- Whoever the claim named who is STILL standing on this station's pads. Someone who stepped off during
-- the window is out: walking off a pad is the whole way to leave a queue, and a match forming somewhere
-- else a second later cannot undo it.
local function onPadClaim(station: QueueLayout.Station, members: { number }, claim: { [string]: any })
	local r = rt(station.name)
	r.seekId, r.sought = nil, false
	if r.launching then
		return
	end

	local players: { Player } = {}
	table.clear(r.party)
	for _, uid in members do
		local p = Players:GetPlayerByUserId(uid)
		if p and p.Parent == Players and not committed[uid] and stationOf(uid) == station.name then
			table.insert(players, p)
			committed[uid] = true
			table.insert(r.party, uid)
		end
	end
	if #players == 0 then
		return -- everyone here walked off; the rest of the grid still races
	end

	r.launching = true
	r.deadline, r.waitUntil = nil, nil
	local function release()
		uncommit(r)
		r.launching = false
		r.deadline, r.waitUntil = nil, nil
	end

	-- pcall for the same reason launch() does it: `committed` is already stamped, so a throw would
	-- leave this party unable to queue anything for the rest of the server's life.
	local started, err = pcall(MatchLaunch.start, {
		players = players,
		teams = claim.teams,
		modeId = station.mode,
		teamSize = claim.teamSize,
		accessCode = claim.code,
		expectedUserIds = claim.expectedUserIds,
	}, function(ok, reason)
		if not ok then
			warn(string.format("[LobbyQueueService] station %q lost its cross-server launch (%d player(s)): %s"
				.. " — the wait restarts", station.name, #players, tostring(reason)))
			release()
			return
		end
		task.spawn(function()
			local deadline = os.clock() + LAUNCH_RELEASE_TIMEOUT
			repeat
				task.wait(1)
			until partyGone(r) or os.clock() > deadline
			release()
		end)
	end)
	if not started then
		warn(string.format("[LobbyQueueService] station %q threw on a cross-server claim: %s", station.name, tostring(err)))
		release()
	end
end

-- True when the station should keep waiting rather than launch: the window has just been opened and
-- the countdown pushed out to match it. False means look no further — launch with whoever is here.
local function padSeekStep(station: QueueLayout.Station, r: Runtime): boolean
	if r.sought then
		releasePadSeek(r) -- the window is spent
		return false
	end
	local mode = MatchModes.byId(station.mode)
	if not mode or not GlobalQueue.available(station.mode) then
		return false
	end
	local roster: { number } = {}
	for _, p in stationPlayers(station) do
		if not committed[p.UserId] then
			table.insert(roster, p.UserId)
		end
	end
	-- A station holding a whole grid on its own has nothing to look for, and one holding nobody is not
	-- waiting for anything.
	if #roster == 0 or #roster >= MatchModes.needed(mode) then
		return false
	end

	r.sought = true
	-- The existing countdown IS the window, pushed out: the card and the pad panels keep rendering a
	-- timer instead of sitting pinned at 0 with no explanation.
	r.waitUntil = os.clock() + PAD_GLOBAL_GRACE
	local since = workspace:GetServerTimeNow()
	task.spawn(function()
		local id = GlobalQueue.publish(station.mode, roster, since, function(members, claim)
			onPadClaim(station, members, claim)
		end)
		if not id then
			return
		end
		-- The window can close (a full house launched, everyone walked off) while that write is in
		-- flight, and a row nobody is watching is a match built around players who have gone.
		if r.sought then
			r.seekId = id
		else
			GlobalQueue.release(id)
		end
	end)
	return true
end

-- Seconds until this station launches, and whether that's the full-house countdown rather than the
-- wait timer. Both are "time until the match starts" to a player, but only the first one earns the
-- starting cue and the "Starting…" wording.
local function timerOf(r: Runtime): (number?, boolean)
	if r.deadline then
		return math.max(0, math.ceil(r.deadline - os.clock())), true
	elseif r.waitUntil then
		return math.max(0, math.ceil(r.waitUntil - os.clock())), false
	end
	return nil, false
end

local function snapshot(): { [string]: any }
	local payload: { [string]: any } = {}
	for _, station in stations do
		local r = rt(station.name)
		local pads: { [number]: { number } } = {}
		for i = 1, #station.pads do
			pads[i] = r.occupants[i] or {}
		end
		local countdown, starting = timerOf(r)
		local ready = startVotes(station)
		payload[station.name] = {
			mode = station.mode, -- "1v1" / "2v2" / … — the lobby queue board labels its cards with it
			capacity = #station.pads * station.teamSize,
			count = occupantCount(station),
			teamCount = #station.pads,
			teamSize = station.teamSize,
			countdown = countdown,
			starting = starting, -- false while it's the wait timer: the seats can still fill
			launching = r.launching, -- the party is on its way out; the pads read empty already

			-- Start-early state, for the card's Start button.
			canStart = canStartEarly(station), -- false = nobody to race yet
			startOpen = isStartOpen(station), -- false = the card offers "invite a friend" instead
			ready = readyIds(station), -- { [userId] = true } — the card checks itself against this
			readyCount = ready,

			pads = pads, -- pads[i] = { userId, ... } (the team standing on pad i)
		}
	end
	return payload
end

-- Fingerprint of everything the pads currently SHOW (teams per pad, each seat's device glyph, and the
-- countdown second), built straight off the runtime tables. The snapshot is only assembled when this
-- changes, so the poll can run at 20Hz without allocating one per tick.
local function displayKey(): string
	local parts = table.create(#stations)
	for _, station in stations do
		local r = rt(station.name)
		local pads = table.create(#station.pads)
		for i = 1, #station.pads do
			-- "!" marks a seat whose player has pressed Start. Pressing it changes nothing else about the
			-- station, so without it here the card would never be told the vote landed.
			local team = r.occupants[i] or {}
			local cells = table.create(#team)
			for j, uid in team do
				-- The device glyph is drawn from a live attribute the CLIENT reports, so it can change
				-- without the occupancy doing anything. Left out of the fingerprint, a player who picked
				-- up a controller kept a keyboard icon on the pad screen until someone joined or left.
				local p = Players:GetPlayerByUserId(uid)
				local device = p and p:GetAttribute("DeviceType")
				cells[j] = string.format("%d%s:%s", uid,
					if readyVote[uid] == station.name then "!" else "",
					if type(device) == "string" then device else "?")
			end
			pads[i] = table.concat(cells, ",")
		end
		local countdown, starting = timerOf(r)
		table.insert(parts, string.format("%s|%d|%s|%s|%s|%s",
			station.name, countdown or -1, tostring(starting), tostring(r.launching),
			tostring(isStartOpen(station)), table.concat(pads, ";")))
	end
	return table.concat(parts, "/")
end

-- Read by MatchmakingService / DuelService before they commit a player to anything: a pad party is
-- handed to MatchLaunch a beat before the match stamps MatchId on it, and during that beat the player
-- looks idle to everyone else. Whoever committed them first owns them.
function LobbyQueueService.IsCommitted(userId: number): boolean
	return committed[userId] == true
end

-- Public read of the current per-station occupancy (the Duels leaderboard renders 1v1 stations).
function LobbyQueueService.GetSnapshot(): { [string]: any }
	return snapshot()
end

local function tick()
	recomputeOccupancy()
	for _, station in stations do
		local r = rt(station.name)
		local full = isFull(station)
		-- Someone here pressed Start (one is enough, see startReady): the same countdown a full house
		-- gets, so the cue, the "Starting…"
		-- wording and the 3-2-1 on both the card and the pad panels all come along for free.
		local early = not full and startReady(station)
		if r.launching then
			-- Latched: the last party is still on its way out (see launch).
		elseif full or early then
			r.waitUntil = nil
			releasePadSeek(r) -- the pads filled after all; this launch is the one that happens
			if not r.deadline then
				r.deadline = os.clock() + COUNTDOWN_SECONDS
				-- BOTH ways in, not just a full house. The step means "the queue committed to starting",
				-- and gating it on `full` meant every party that started early by all pressing Start
				-- skipped it -- reading as a drop-off at QueueFull for players who were about to race.
				for _, p in stationPlayers(station) do
					Analytics.funnel(p, "Match", "QueueFull", { teamSize = station.teamSize })
				end
			elseif os.clock() >= r.deadline then
				launch(station)
			end
		else
			r.deadline = nil
			-- The timer needs a real OPPONENT or it would count down to a match of one -- which is two
			-- occupied pads when the station launches human-only. With pad bot fill armed for this mode
			-- the opponent is the AI, so one occupied pad is enough: a lone player on a 1v1 waits
			-- PadWaitSeconds and races a bot rather than standing there with no timer at all.
			local needPads = if MatchmakingConfig.PadWaitFor(station.mode) > 0 then 1 else math.min(2, #station.pads)
			if occupiedPads(station) >= needPads then
				if not r.waitUntil then
					r.waitUntil = os.clock() + waitSecondsFor(station)
				elseif os.clock() >= r.waitUntil then
					if not padSeekStep(station, r) then
						launch(station)
					end
				end
			else
				r.waitUntil = nil
				releasePadSeek(r)
			end
		end
	end

	-- Re-render (server-authoritative screens + teleporters) only when something changed.
	local key = displayKey()
	if key ~= lastBroadcast then
		lastBroadcast = key
		local snap = snapshot()
		QueueDisplay.apply(snap)
		Network:FireAllClients("QueueSnapshot", snap) -- client VS HUD reads this
	end
end

function LobbyQueueService:Init()
	-- Created on every server, handled only on the hub: the client resolves a remote by WaitForChild,
	-- so a name that exists nowhere would hang the caller instead of doing nothing.
	Network.getRemoteEvent("QueueLeaveRequest")
	Network.getRemoteEvent("QueueJoinRequest")
	Network.getRemoteEvent("QueueStartRequest")
end

function LobbyQueueService:Start()
	-- Only the hub (lobby / Studio) matchmakes; reserved match servers skip the pads.
	if not MatchService:IsHubServer() then
		return
	end

	-- Recursive: the queue rig moved (Workspace.Lobby."QUEUE 1".Queues); find it wherever it lives.
	local queueRoot = workspace:FindFirstChild("QUEUE 1", true)
	local queuesFolder = queueRoot and queueRoot:FindFirstChild("Queues")
	stations = QueueLayout.allStations(queuesFolder)
	-- Everything downstream keys off station.name — the runtime (rt), the snapshot the card reads, the
	-- QueueDisplay panel map. Two folders with the same Name silently share all three, so one station's
	-- pads write into the other's teams. The folder names are art; make them unique here.
	do
		local taken: { [string]: boolean } = {}
		for _, station in stations do
			if taken[station.name] then
				local base, n = station.name, 2
				while taken[base .. " #" .. n] do
					n += 1
				end
				warn(string.format("[LobbyQueueService] duplicate queue station folder %q — tracking it as %q",
					base, base .. " #" .. n))
				station.name = base .. " #" .. n
			end
			taken[station.name] = true
		end
	end
	if #stations == 0 then
		warn("[LobbyQueueService] no queue stations found under \"QUEUE 1\".Queues")
		return
	end

	-- Build the server-authoritative screens + teleporters once; replicates to all clients.
	QueueDisplay.build(stations)

	-- Declared up front so the client's OnClientEvent resolves at boot rather than on the first fire.
	Network.getRemoteEvent("QueueSnapshot")
	Network.getRemoteEvent("QueuePadFull")

	for _, p in Players:GetPlayers() do
		trackQueueFlag(p)
	end
	Players.PlayerAdded:Connect(trackQueueFlag)
	-- Every per-player table this module keeps is emptied here. The seats themselves need no help: the
	-- next recomputeOccupancy only keeps a userId that still claims the pad holding it, and someone who
	-- left claims nothing (RateLimit forgets departing players on its own).
	Players.PlayerRemoving:Connect(function(p)
		untrackQueueFlag(p)
		optOut[p] = nil
		fullNotified[p.UserId] = nil
		readyVote[p.UserId] = nil
		-- A commit outlives the player it was made for by up to LAUNCH_RELEASE_TIMEOUT; without this, a
		-- teleport that bounces someone straight back can't claim a pad until it expires.
		committed[p.UserId] = nil
	end)
	Network.OnServerEvent("QueueLeaveRequest"):Connect(function(p: Player)
		if leaveLimit:CheckRate(p) then
			optOut[p] = true
		end
	end)
	-- Start pressed on the queue card: a vote to go now instead of waiting out the timer. A toggle, so
	-- the same button takes it back. Everything it can be wrong about is re-derived per tick (startReady),
	-- so this only has to record it against a station the player is really seated at.
	Network.OnServerEvent("QueueStartRequest"):Connect(function(p: Player)
		if not startLimit:CheckRate(p) then
			return
		end
		local stationName = stationOf(p.UserId)
		if not stationName then
			return
		end
		readyVote[p.UserId] = if readyVote[p.UserId] == stationName then nil else stationName
	end)
	-- Join pressed on the lobby queue board: stand them on a free pad of that station. Server-owned
	-- because the pad they land on IS their team — the client only names the station.
	Network.OnServerEvent("QueueJoinRequest"):Connect(function(p: Player, stationName: any)
		if not (joinLimit:CheckRate(p) and type(stationName) == "string") then
			return
		end
		local matchId = p:GetAttribute("MatchId")
		if MatchLayer.isMatch(matchId) then
			return
		end
		-- Same gate as padUnderPlayer: training owns that body, and the pivot below would snap it
		-- across the map against the seat weld.
		if p:GetAttribute(Zones.TRAINING_ATTR) == true then
			return
		end
		if committed[p.UserId] then
			return
		end
		-- Same rule as walking onto the pad: taking a station ends the Play-menu search rather than
		-- being refused by it.
		if MatchmakingService.HasTicket(p.UserId) then
			MatchmakingService.DropQueuedGroup(p.UserId)
		end
		local character = p.Character
		if not (character and character:FindFirstChild("HumanoidRootPart")) then
			return
		end
		local stand = freeStand(stationName)
		if not stand then
			return
		end
		optOut[p] = nil -- pressing Join is the opposite of the Leave they may still be holding
		character:PivotTo(stand + Vector3.new(0, 3, 0))
	end)

	local acc = 0
	RunService.Heartbeat:Connect(function(dt)
		acc += dt
		if acc < POLL_INTERVAL then
			return
		end
		acc = 0
		tick()
	end)
end

return LobbyQueueService
