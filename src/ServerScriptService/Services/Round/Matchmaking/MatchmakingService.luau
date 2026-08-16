--@title: MatchmakingService
--[[@description:
	Menu-driven matchmaking (the Play menu's queues), parallel to the pad-based LobbyQueueService.
	A player picks a mode (1v1/2v2/…) and a channel and the client fires MatchmakeRequest:

		Lobby  — play right here, as a layer on the shared lobby map (no teleport).
		Global — cross-server: a reserved server of MatchmakingConfig.MatchPlaceId, falling back to
		         a Lobby start when none is configured (or in Studio) so it's testable.

	The channel is the only difference between them here: both hand the formed party to MatchLaunch,
	which owns the destination decision, the TeleportData and the reserve/teleport itself.

	Parties (PartyService) queue as ONE group, and the ticket belongs to the party rather than to
	whoever pressed: only the LEADER can join or leave a queue, the whole roster has to be free to come
	along, and the party only fits a mode whose teamSize can seat all of it (an oversized group would be
	dealt across both sides of its own match). Each player holds at most one ticket. Status flows back
	per player over MatchmakeStatus.

	BOT FILL: a queue that can't find humans doesn't wait forever. Once the longest-waiting group
	passes MatchmakingConfig.BotFillSeconds, everyone still queued starts NOW with AI racers in the
	empty seats (see docs/bots.md) — a 2v2 on a quiet server is a race, not a spinner.

	Remotes:
		MatchmakeRequest (C->S)  { action = "join"|"leave", modeId, channel = "lobby"|"global" }
		MatchmakeStatus  (S->C)  { inQueue, modeId, channel, count, needed, state, botFillAt }
		                         -- state: "searching" | "starting" | "left" | "error"
		                         --   | "leader" (+name)               not yours to join/leave
		                         --   | "member" (+name, why)          a member can't come along
		                         --   | "party"  (+partySize,teamSize) too many of you for this mode
		                         -- botFillAt: server time the bot fill fires, so the client can run
		                         --   the countdown off one number instead of a status per second.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local MatchLayer = require(Shared.MatchLayer)
local MatchModes = require(Config.MatchModes)
local MatchmakingConfig = require(Config.MatchmakingConfig)
local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchService = Import("MatchService")
local MatchLaunch = Import("MatchLaunch")
local PartyService = Import("PartyService")

local MatchmakingService = {}

-- `since` is when this group joined (workspace:GetServerTimeNow), which is what the bot-fill deadline
-- is measured from — the wait a player actually feels, not the wait since the queue last changed.
type Group = { members: { number }, since: number }
type Ticket = { channel: string, modeId: string }

-- queues[channel.."|"..modeId] = ordered groups (parties or solos); ticket[userId] = one ticket.
local queues: { [string]: { Group } } = {}
local ticket: { [number]: Ticket } = {}

local function keyOf(channel: string, modeId: string): string
	return channel .. "|" .. modeId
end

local function queueFor(channel: string, modeId: string): { Group }
	local k = keyOf(channel, modeId)
	local q = queues[k]
	if not q then
		q = {}
		queues[k] = q
	end
	return q
end

local function playerCount(groups: { Group }): number
	local n = 0
	for _, g in groups do
		n += #g.members
	end
	return n
end

local function fireStatus(userId: number, payload: { [string]: any })
	local p = Players:GetPlayerByUserId(userId)
	if p then
		Network:FireClient("MatchmakeStatus", p, payload)
	end
end

-- When this queue gives up on finding humans and fills with bots, as an absolute server time. nil =
-- never (bot fill switched off, or nobody is waiting). Sent to the client so it can run the countdown
-- itself off one number instead of us pushing a status every second.
local function botFillAt(q: { Group }): number?
	if MatchmakingConfig.BotFillSeconds <= 0 or #q == 0 then
		return nil
	end
	local oldest = math.huge
	for _, g in q do
		oldest = math.min(oldest, g.since)
	end
	return oldest + MatchmakingConfig.BotFillSeconds
end

local function broadcastQueue(channel: string, modeId: string)
	local mode = MatchModes.byId(modeId)
	if not mode then
		return
	end
	local q = queueFor(channel, modeId)
	local count = playerCount(q)
	local needed = MatchModes.needed(mode)
	local fillAt = botFillAt(q)
	for _, g in q do
		for _, uid in g.members do
			fireStatus(uid, {
				inQueue = true,
				modeId = modeId,
				channel = channel,
				count = count,
				needed = needed,
				state = "searching",
				botFillAt = fillAt,
			})
		end
	end
end

-- Remove the group that holds `userId` from its queue. Returns the displaced member ids (all of
-- them have their ticket cleared) so the caller can re-handle / notify them.
local function removeGroupOf(userId: number): ({ number }, Ticket?)
	local t = ticket[userId]
	if not t then
		return {}, nil
	end
	local q = queues[keyOf(t.channel, t.modeId)]
	if not q then
		ticket[userId] = nil
		return { userId }, t
	end
	for i, g in q do
		if table.find(g.members, userId) then
			table.remove(q, i)
			for _, uid in g.members do
				ticket[uid] = nil
			end
			return table.clone(g.members), t
		end
	end
	ticket[userId] = nil
	return { userId }, t
end

-- Read by LobbyQueueService: a menu ticket takes the player off the physical pads, so nobody can be
-- committed to two matchmaking flows at once (they'd be launched into two matches).
function MatchmakingService.HasTicket(userId: number): boolean
	return ticket[userId] ~= nil
end

-- Why this player can't be put in a queue, or nil if they can. A REASON rather than a boolean because
-- a party member blocking the whole group has to be named to the person who pressed Play.
local function queueBlock(player: Player): string?
	if player:GetAttribute("InTraining") == true then
		return "training"
	end
	-- ONBOARDING OWNS THEM UNTIL THE LAST BEAT. Lazy Import, like the ones below: this is a service
	-- that loads well after us. holdingRace, not holding -- the guide's final beat is standing on a
	-- queue pad, so the gate has to be open by the time it points at one, or it would refuse the very
	-- thing it is asking for.
	if Import("LobbyGuideService").holdingRace(player) then
		return "tutorial"
	end
	local matchId = player:GetAttribute("MatchId")
	if MatchLayer.isMatch(matchId) then
		return "match"
	end
	-- Lazy: LobbyQueueService requires us for HasTicket, so a top-level require is a cycle.
	-- A pad party is handed to MatchLaunch before the match stamps MatchId, and in that window
	-- MatchId alone says they're free — which is how one player ends up in two launches.
	if Import("LobbyQueueService").IsCommitted(player.UserId) then
		return "pad"
	end
	return nil
end

local function canQueue(player: Player): boolean
	return queueBlock(player) == nil
end

-- A solo player leads their own implicit party of one, so both of these are no-ops until the player
-- is actually in a group.
local function isLeaderOf(player: Player): boolean
	local leaderId = PartyService.GetLeader(player.UserId)
	return leaderId == nil or leaderId == player.UserId
end

local function leaderNameFor(player: Player): string?
	local leaderId = PartyService.GetLeader(player.UserId)
	local leader = if leaderId then Players:GetPlayerByUserId(leaderId) else nil
	return if leader then leader.DisplayName else nil
end

local function playersFrom(userIds: { number }): { Player }
	local out: { Player } = {}
	for _, uid in userIds do
		local p = Players:GetPlayerByUserId(uid)
		if p then
			table.insert(out, p)
		end
	end
	return out
end

local function notifyStarting(party: { number }, mode: MatchModes.Mode, channel: string)
	for _, uid in party do
		fireStatus(uid, { inQueue = false, modeId = mode.id, channel = channel, state = "starting" })
	end
end

-- `channel` is the player's CHOICE of where to play, not a capability: "lobby" always runs here,
-- "global" reserves a server when one is configured (MatchLaunch falls back to here when it isn't).
local function startMatch(party: { number }, teams: { { number } }, mode: MatchModes.Mode, channel: string, botTeamIds: { string }?)
	notifyStarting(party, mode, channel)
	local bots = if botTeamIds then #botTeamIds else 0
	MatchLaunch.start({
		players = playersFrom(party),
		teams = teams,
		modeId = mode.id,
		teamSize = mode.teamSize,
		-- The AI fill travels either way now (MatchHost rebuilds it on a reserved server), so this is a
		-- POLICY not a limitation: reserving a whole server for one human and three bots costs an
		-- instance and a teleport to gain nothing. Flip BotFillRunsHere to push them out too.
		runHere = channel == "lobby" or (bots > 0 and MatchmakingConfig.BotFillRunsHere),
		bots = if bots > 0 then bots else nil,
		botTeamIds = botTeamIds,
	}, function(ok, reason)
		if ok then
			return
		end
		warn(string.format("[MatchmakingService] %s %s launch failed for %d player(s): %s",
			channel, mode.id, #party, tostring(reason)))
		for _, uid in party do
			fireStatus(uid, { inQueue = false, modeId = mode.id, channel = channel, state = "error" })
		end
	end)
end

-- Lay `groups` out across teamCount teams of teamSize, keeping each group on one team when it
-- fits, splitting only an oversized group across teams.
local function assignTeams(groups: { Group }, mode: MatchModes.Mode): { { number } }
	local teams: { { number } } = {}
	for _ = 1, mode.teamCount do
		table.insert(teams, {})
	end
	local function placeLoose(uid: number)
		for _, team in teams do
			if #team < mode.teamSize then
				table.insert(team, uid)
				return
			end
		end
	end
	for _, g in groups do
		local placed = false
		for _, team in teams do
			if #team + #g.members <= mode.teamSize then
				for _, uid in g.members do
					table.insert(team, uid)
				end
				placed = true
				break
			end
		end
		if not placed then
			for _, uid in g.members do
				placeLoose(uid)
			end
		end
	end
	return teams
end

-- Pop full matches off the queue while enough players are waiting. Overshoot from the last group
-- pulled is split back into the queue so a match is always exactly `needed` players.
local function tryLaunch(channel: string, modeId: string)
	local mode = MatchModes.byId(modeId)
	if not mode then
		return
	end
	local q = queueFor(channel, modeId)
	local needed = MatchModes.needed(mode)

	while playerCount(q) >= needed do
		local picked: { Group } = {}
		local count = 0
		while count < needed and #q > 0 do
			local g = table.remove(q, 1) :: Group
			table.insert(picked, g)
			count += #g.members
		end
		-- Split an overshooting final group; push the remainder back to the front.
		if count > needed then
			local last = picked[#picked]
			local keep = #last.members - (count - needed)
			local kept: { number } = {}
			local remainder: { number } = {}
			for i, uid in last.members do
				if i <= keep then
					table.insert(kept, uid)
				else
					table.insert(remainder, uid)
				end
			end
			picked[#picked] = { members = kept, since = last.since }
			if #remainder > 0 then
				-- The remainder keeps the ORIGINAL join time: they have been waiting the whole time and
				-- being split off a launching group is not a reason to restart their bot-fill clock.
				table.insert(q, 1, { members = remainder, since = last.since })
			end
		end

		local party: { number } = {}
		for _, g in picked do
			for _, uid in g.members do
				table.insert(party, uid)
				ticket[uid] = nil
			end
		end
		startMatch(party, assignTeams(picked, mode), mode, channel)
	end
	broadcastQueue(channel, modeId)
end

-- Everyone still waiting on this queue starts NOW, with AI racers in every empty slot. Called when
-- the longest wait passes MatchmakingConfig.BotFillSeconds — a player who queued for a 2v2 on a
-- quiet server gets a race instead of a spinner.
local function fillWithBots(channel: string, modeId: string)
	local mode = MatchModes.byId(modeId)
	if not mode then
		return
	end
	local q = queueFor(channel, modeId)
	if #q == 0 then
		return
	end
	-- Everything waiting, which is fewer than `needed` by definition: tryLaunch already fired if it
	-- wasn't. Cleared from the queue table in place so a group added during the launch isn't dropped.
	local picked: { Group } = {}
	for _, g in q do
		table.insert(picked, g)
	end
	table.clear(q)

	local party: { number } = {}
	for _, g in picked do
		for _, uid in g.members do
			table.insert(party, uid)
			ticket[uid] = nil
		end
	end

	-- Teams first, then a bot for each seat the humans left empty. The tag is the team INDEX, which is
	-- what Match reads sides off (see docs/bots.md) — so a lone player queuing 2v2 gets a partner on
	-- T1 and two opponents on T2, not three loose bots.
	local teams = assignTeams(picked, mode)
	local botTeamIds: { string } = {}
	for ti, team in teams do
		for _ = #team + 1, mode.teamSize do
			table.insert(botTeamIds, "T" .. ti)
		end
	end
	if #botTeamIds == 0 then
		-- Nothing to fill (a full lobby that raced the ticker): let the normal path have it back.
		for _, g in picked do
			table.insert(q, g)
		end
		for _, uid in party do
			ticket[uid] = { channel = channel, modeId = modeId }
		end
		tryLaunch(channel, modeId)
		return
	end

	Log.printf("[MatchmakingService] %s %s waited %ds — starting with %d human(s) + %d bot(s)",
		channel, modeId, MatchmakingConfig.BotFillSeconds, #party, #botTeamIds)
	startMatch(party, teams, mode, channel, botTeamIds)
	broadcastQueue(channel, modeId)
end

-- One ticker for every queue. Started on the first enqueue and left running: it costs a table scan a
-- second, and stopping/restarting it is a race against the next player pressing Play.
local ticking = false
local function ensureTicker()
	if ticking or MatchmakingConfig.BotFillSeconds <= 0 then
		return
	end
	ticking = true
	task.spawn(function()
		while true do
			task.wait(1)
			local now = workspace:GetServerTimeNow()
			for key, q in queues do
				local deadline = botFillAt(q)
				if deadline and now >= deadline then
					local channel, modeId = key:match("^(.-)|(.+)$")
					if channel and modeId then
						local ok, err = pcall(fillWithBots, channel, modeId)
						if not ok then
							warn("[MatchmakingService] bot fill failed for " .. key .. ": " .. tostring(err))
						end
					end
				end
			end
		end
	end)
end

-- Put one group on a queue: pull every member out of whatever queue they were in first (`seen` is
-- who is coming along, so nobody in the group is told they were displaced), then insert, ticket and
-- evaluate. Shared by the join request and the rematch fallback below.
local function enqueue(roster: { number }, seen: { [number]: boolean }, channel: string, mode: MatchModes.Mode)
	local affectedQueues: { [string]: boolean } = {}
	for _, uid in roster do
		if ticket[uid] then
			local displaced, t = removeGroupOf(uid)
			if t then
				affectedQueues[keyOf(t.channel, t.modeId)] = true
			end
			for _, did in displaced do
				if not seen[did] then
					fireStatus(did, { inQueue = false, state = "left" })
				end
			end
		end
	end

	local q = queueFor(channel, mode.id)
	table.insert(q, { members = roster, since = workspace:GetServerTimeNow() })
	for _, uid in roster do
		ticket[uid] = { channel = channel, modeId = mode.id }
	end
	ensureTicker() -- from here the wait is on a clock: bot fill takes over if nobody else shows

	-- Refresh any queues we pulled members out of, then evaluate the one we just joined.
	for ak in affectedQueues do
		local c, m = ak:match("^(.-)|(.+)$")
		if c and m and ak ~= keyOf(channel, mode.id) then
			broadcastQueue(c, m)
		end
	end
	tryLaunch(channel, mode.id)
end

-- A queued group is a SNAPSHOT of the party that pressed the tile, so a roster that changes underneath
-- it would still launch the old lineup — someone who left or was kicked gets pulled into the match
-- anyway. PartyService calls this on every departure: the whole group comes off the queue and re-presses
-- Play, rather than launching a lineup nobody currently agrees on.
function MatchmakingService.DropQueuedGroup(userId: number)
	if not ticket[userId] then
		return
	end
	local displaced, t = removeGroupOf(userId)
	for _, did in displaced do
		fireStatus(did, { inQueue = false, state = "left" })
	end
	if t then
		broadcastQueue(t.channel, t.modeId)
	end
end

-- Queue a group that never pressed a mode tile: the rematch fallback, for the players who accepted a
-- rematch that could not form (a 1v1 where only one of them wants it). An ad-hoc group, NOT a party —
-- they queue together this once and are nothing to each other afterwards. The client raises its own
-- searching banner off the MatchmakeStatus this sends, the same as any party member pulled into a
-- search they didn't start.
function MatchmakingService.EnqueueGroup(players: { Player }, modeId: string, channel: string?): boolean
	if not MatchService:IsHubServer() then
		return false
	end
	-- TUTORIAL ONLY. The dedicated tutorial place hosts first races and nothing else: a queue formed
	-- there would put a player who has just finished the tutorial into an ordinary match on a server
	-- meant for beginners, and keep them off the main lobby where everyone else is. They go home
	-- instead (MatchHost.sendHome) when their race ends.
	if MatchmakingConfig.IsTutorialPlace() then
		Log.printf("[Matchmaking] queue refused: this is the tutorial place (mode %s)", tostring(modeId))
		return false
	end
	local mode = MatchModes.byId(modeId)
	if not mode then
		return false -- not a queueable mode (a pad-only shape, say); the caller just drops it
	end
	local ch = if channel == "global" then "global" else "lobby"
	local roster: { number } = {}
	local seen: { [number]: boolean } = {}
	for _, p in players do
		if p.Parent == Players and canQueue(p) and not seen[p.UserId] then
			seen[p.UserId] = true
			table.insert(roster, p.UserId)
		end
	end
	if #roster == 0 then
		return false
	end
	enqueue(roster, seen, ch, mode)
	return true
end

local function onRequest(player: Player, payload: any)
	if type(payload) ~= "table" then
		return
	end

	if payload.action == "leave" then
		-- The ticket belongs to the party, and the party speaks through its leader. Only refused when
		-- there IS a ticket: plenty of callers fire a speculative leave (the rematch bar does it on the
		-- way out of a match), and answering those with a refusal is a toast about nothing.
		if ticket[player.UserId] and not isLeaderOf(player) then
			fireStatus(player.UserId, { inQueue = true, state = "leader", name = leaderNameFor(player) })
			return
		end
		local displaced, t = removeGroupOf(player.UserId)
		for _, uid in displaced do
			fireStatus(uid, { inQueue = false, state = "left" })
		end
		if t then
			broadcastQueue(t.channel, t.modeId)
		else
			-- Nothing to cancel, but the caller is still owed an answer: the client no longer hides its
			-- banner optimistically, so a silent leave would leave it up over a queue it is not in.
			fireStatus(player.UserId, { inQueue = false, state = "left" })
		end
		return
	end

	if payload.action ~= "join" then
		return
	end

	local mode = type(payload.modeId) == "string" and MatchModes.byId(payload.modeId) or nil
	local channel = if payload.channel == "global" then "global" else "lobby"
	if not mode then
		fireStatus(player.UserId, { inQueue = false, state = "error" })
		return
	end
	if not canQueue(player) then
		fireStatus(player.UserId, { inQueue = false, modeId = mode.id, channel = channel, state = "error" })
		return
	end
	-- Pressing a tile commits the WHOLE roster, so only the leader may press it.
	if not isLeaderOf(player) then
		fireStatus(player.UserId, {
			inQueue = false,
			modeId = mode.id,
			channel = channel,
			state = "leader",
			name = leaderNameFor(player),
		})
		return
	end
	local members = PartyService.GetMembers(player.UserId)
	-- The whole party comes or nobody does. The roster below is FILTERED, so a party of three with one
	-- of them still in a match used to quietly queue the other two and start the race without them.
	for _, uid in members do
		if uid ~= player.UserId then
			local mate = Players:GetPlayerByUserId(uid)
			local why = if mate then queueBlock(mate) else "away"
			if why then
				fireStatus(player.UserId, {
					inQueue = false,
					modeId = mode.id,
					channel = channel,
					state = "member",
					why = why,
					name = mate and mate.DisplayName or nil,
				})
				return
			end
		end
	end

	-- A party queues as ONE group and assignTeams keeps a group on one team only where it FITS — an
	-- oversized one is dealt out by placeLoose, which puts the party on both sides of its own match.
	-- The Play menu refuses these tiles too; this is the authority, since the roster can grow between
	-- the press and the request.
	local partySize = #members
	if partySize > mode.teamSize then
		fireStatus(player.UserId, {
			inQueue = false,
			modeId = mode.id,
			channel = channel,
			state = "party",
			teamSize = mode.teamSize,
			partySize = partySize,
		})
		return
	end

	-- The whole party queues together. Pull every roster member out of any current queue first
	-- (notifying anyone displaced who isn't coming along), then enqueue the fresh group.
	local roster: { number } = {}
	local seen: { [number]: boolean } = {}
	for _, uid in members do
		local p = Players:GetPlayerByUserId(uid)
		if p and canQueue(p) and not seen[uid] then
			seen[uid] = true
			table.insert(roster, uid)
		end
	end
	if #roster == 0 then
		return
	end

	enqueue(roster, seen, channel, mode)
end

function MatchmakingService:Init()
	Network.getRemoteEvent("MatchmakeRequest")
	Network.getRemoteEvent("MatchmakeStatus")
end

function MatchmakingService:Start()
	if not MatchService:IsHubServer() then
		return
	end
	-- Per second. A join/leave rewrites the queue AND broadcasts it to everyone else waiting in it, so
	-- an unthrottled flip-flop is a spam channel into every queued player's client, not just our own
	-- work. Pressing a mode tile is one call; 4 leaves room for a party member being pulled along.
	local requestLimit = RateLimit.New(4)
	Network.OnServerEvent("MatchmakeRequest"):Connect(function(player, payload)
		if requestLimit:CheckRate(player) then
			onRequest(player, payload)
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		local displaced, t = removeGroupOf(player.UserId)
		if t then
			-- The leaver takes their whole party out of the queue with them, so the members still here
			-- have to be told: without this their client sits on "searching" holding no ticket, and
			-- nothing will ever match them again until they leave and re-queue by hand.
			for _, uid in displaced do
				if uid ~= player.UserId then
					fireStatus(uid, { inQueue = false, modeId = t.modeId, channel = t.channel, state = "left" })
				end
			end
			broadcastQueue(t.channel, t.modeId)
		end
	end)
end

return MatchmakingService
