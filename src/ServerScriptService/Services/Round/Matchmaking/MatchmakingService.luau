--@title: MatchmakingService
--[[@description:
	Menu-driven matchmaking (the Play menu's queues), parallel to the pad-based LobbyQueueService.
	A player picks a mode (1v1/2v2/…) and a channel and the client fires MatchmakeRequest:

		Lobby  — play right here: when enough players gather, MatchManager:Begin runs the match
		         as a layer on the shared lobby map (no teleport).
		Global — cross-server: reserve a server of MatchmakingConfig.MatchPlaceId and teleport the
		         party with TeleportData (mode/teamSize/expectedUserIds/teams). Falls back to a
		         Lobby start when the match place isn't configured (or in Studio) so it's testable.

	Parties (PartyService) queue as ONE group: when any member queues, the whole roster is enqueued
	together and kept on the same team where the mode's team size allows. Each player holds at most
	one ticket. Status flows back per player over MatchmakeStatus.

	Remotes:
		MatchmakeRequest (C->S)  { action = "join"|"leave", modeId, channel = "lobby"|"global" }
		MatchmakeStatus  (S->C)  { inQueue, modeId, channel, count, needed, state }
		                         -- state: "searching" | "starting" | "left" | "error"
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TeleportService = game:GetService("TeleportService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local MatchModes = require(Config.MatchModes)
local MatchmakingConfig = require(Config.MatchmakingConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchService = Import("MatchService")
local MatchManager = Import("MatchManager")
local PartyService = Import("PartyService")
local Analytics = Import("Analytics")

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

local function canQueue(player: Player): boolean
	if player:GetAttribute("InTraining") == true then
		return false
	end
	local matchId = player:GetAttribute("MatchId")
	if typeof(matchId) == "string" and matchId ~= "" then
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

local function startLobby(party: { number }, teams: { { number } }, mode: MatchModes.Mode)
	local id = MatchManager:Begin({ players = playersFrom(party), teams = teams })
	if not id then
		for _, uid in party do
			fireStatus(uid, { inQueue = false, modeId = mode.id, channel = "lobby", state = "error" })
		end
		return
	end
	for _, p in playersFrom(party) do
		Analytics.funnel(p, "Match", "TeleportIssued", { teamSize = mode.teamSize })
		Analytics.funnel(p, "Match", "MatchArrived", { teamSize = mode.teamSize })
	end
	notifyStarting(party, mode, "lobby")
end

local function startGlobal(party: { number }, teams: { { number } }, mode: MatchModes.Mode)
	local placeId = MatchmakingConfig.MatchPlaceId
	if placeId == nil or placeId == 0 or RunService:IsStudio() then
		if placeId == nil or placeId == 0 then
			warn("[MatchmakingService] global requested but MatchmakingConfig.MatchPlaceId is unset — starting in lobby")
		end
		startLobby(party, teams, mode)
		return
	end

	-- String keys: TeleportData is JSON-serialised across the teleport. Read back by
	-- MatchService.ingestTeleportData so the funnel spans both places.
	local funnelSessions: { [string]: string } = {}
	for _, p in playersFrom(party) do
		funnelSessions[tostring(p.UserId)] = Analytics.sessionId(p, "Match") or Analytics.beginSession(p, "Match")
		Analytics.funnel(p, "Match", "TeleportIssued", { teamSize = mode.teamSize })
	end

	local data = {
		mode = mode.id,
		teamSize = mode.teamSize,
		expectedUserIds = party,
		teams = teams,
		funnelSessions = funnelSessions,
	}
	notifyStarting(party, mode, "global")
	task.spawn(function()
		local ok, code = pcall(function()
			return TeleportService:ReserveServer(placeId)
		end)
		if not ok or type(code) ~= "string" then
			warn("[MatchmakingService] ReserveServer failed: " .. tostring(code))
			for _, uid in party do
				fireStatus(uid, { inQueue = false, modeId = mode.id, channel = "global", state = "error" })
			end
			return
		end
		local opts = Instance.new("TeleportOptions")
		opts.ReservedServerAccessCode = code
		opts:SetTeleportData(data)
		local tpOk, err = pcall(function()
			TeleportService:TeleportAsync(placeId, playersFrom(party), opts)
		end)
		if not tpOk then
			warn("[MatchmakingService] Teleport failed: " .. tostring(err))
			for _, uid in party do
				fireStatus(uid, { inQueue = false, modeId = mode.id, channel = "global", state = "error" })
			end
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
		local teams = assignTeams(picked, mode)
		if channel == "global" then
			startGlobal(party, teams, mode)
		else
			startLobby(party, teams, mode)
		end
	end
	broadcastQueue(channel, modeId)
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

function MatchmakingService:Init()
	Network.getRemoteEvent("MatchmakeRequest")
	Network.getRemoteEvent("MatchmakeStatus")
end

function MatchmakingService:Start()
	if not MatchService:IsHubServer() then
		return
	end
	Network.OnServerEvent("MatchmakeRequest"):Connect(onRequest)
	Players.PlayerRemoving:Connect(function(player)
		local _, t = removeGroupOf(player.UserId)
		if t then
			broadcastQueue(t.channel, t.modeId)
		end
	end)
end

return MatchmakingService
