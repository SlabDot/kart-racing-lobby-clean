--@title: MatchmakingService
--[[@description:
	Menu-driven matchmaking (the Play menu's queues), parallel to the pad-based LobbyQueueService.
	A player picks a mode (1v1/2v2/…) and a channel and the client fires MatchmakeRequest:

		Lobby  — play right here, as a layer on the shared lobby map (no teleport).
		Global — cross-server: a reserved server of MatchmakingConfig.MatchPlaceId, falling back to
		         a Lobby start when none is configured (or in Studio) so it's testable.

	The channel is the only difference between them here: both hand the formed party to MatchLaunch,
	which owns the destination decision, the TeleportData and the reserve/teleport itself.

	Parties (PartyService) queue as ONE group: when any member queues, the whole roster is enqueued
	together and kept on the same team where the mode's team size allows. Each player holds at most
	one ticket. Status flows back per player over MatchmakeStatus.

	Remotes:
		MatchmakeRequest (C->S)  { action = "join"|"leave", modeId, channel = "lobby"|"global" }
		MatchmakeStatus  (S->C)  { inQueue, modeId, channel, count, needed, state }
		                         -- state: "searching" | "starting" | "left" | "error"
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local MatchLayer = require(Shared.MatchLayer)
local MatchModes = require(Config.MatchModes)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchService = Import("MatchService")
local MatchLaunch = Import("MatchLaunch")
local PartyService = Import("PartyService")

local MatchmakingService = {}

type Group = { members: { number } }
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

local function broadcastQueue(channel: string, modeId: string)
	local mode = MatchModes.byId(modeId)
	if not mode then
		return
	end
	local q = queueFor(channel, modeId)
	local count = playerCount(q)
	local needed = MatchModes.needed(mode)
	for _, g in q do
		for _, uid in g.members do
			fireStatus(uid, {
				inQueue = true,
				modeId = modeId,
				channel = channel,
				count = count,
				needed = needed,
				state = "searching",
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

local function canQueue(player: Player): boolean
	if player:GetAttribute("InTraining") == true then
		return false
	end
	local matchId = player:GetAttribute("MatchId")
	if MatchLayer.isMatch(matchId) then
		return false
	end
	-- Lazy: LobbyQueueService requires us for HasTicket, so a top-level require is a cycle.
	-- A pad party is handed to MatchLaunch before the match stamps MatchId, and in that window
	-- MatchId alone says they're free — which is how one player ends up in two launches.
	if Import("LobbyQueueService").IsCommitted(player.UserId) then
		return false
	end
	return true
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
local function startMatch(party: { number }, teams: { { number } }, mode: MatchModes.Mode, channel: string)
	notifyStarting(party, mode, channel)
	MatchLaunch.start({
		players = playersFrom(party),
		teams = teams,
		modeId = mode.id,
		teamSize = mode.teamSize,
		runHere = channel == "lobby",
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
			picked[#picked] = { members = kept }
			if #remainder > 0 then
				table.insert(q, 1, { members = remainder })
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
	table.insert(q, { members = roster })
	for _, uid in roster do
		ticket[uid] = { channel = channel, modeId = mode.id }
	end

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
		local displaced, t = removeGroupOf(player.UserId)
		for _, uid in displaced do
			fireStatus(uid, { inQueue = false, state = "left" })
		end
		if t then
			broadcastQueue(t.channel, t.modeId)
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

	-- The whole party queues together. Pull every roster member out of any current queue first
	-- (notifying anyone displaced who isn't coming along), then enqueue the fresh group.
	local roster: { number } = {}
	local seen: { [number]: boolean } = {}
	for _, uid in PartyService.GetMembers(player.UserId) do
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
