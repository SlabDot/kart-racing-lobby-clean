--@title: PartyService
--[[@description:
	Lobby parties of up to MAX_PARTY players. A player invites a friend; on accept they join the
	inviter's party. Parties matchmake together (MatchmakingService queues the whole roster as one
	group). The party id IS the leader's userId; partyOf maps every member back to it. A solo
	player has no entry (an implicit party of one) until they form a group.

	A friend invited via the client's SocialService prompt carries LaunchData "party=<leaderId>";
	on join, if that leader is still in THIS server with room, they're auto-added (best-effort —
	cross-server joins land wherever Roblox routes them).

	Remotes:
		PartyInviteRequest  (C->S) { targetUserId }
		PartyInvited        (S->C) { fromUserId, fromName }
		PartyInviteResponse (C->S) { fromUserId, accept }
		PartyState          (S->C) { leaderId, members = { { userId, name } }, max }
		PartyLeaveRequest   (C->S)

	API: GetMembers(userId) / GetLeader(userId) / IsInParty(userId)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local RateLimit = require(ReplicatedStorage.Scripts.RateLimit)

local MAX_PARTY = 5
local INVITE_TTL = 60 -- seconds an invite stays acceptable

local PartyService = {}

type Party = { leaderId: number, members: { number } }
local parties: { [number]: Party } = {} -- keyed by leaderId
local partyOf: { [number]: number } = {} -- userId -> leaderId
-- pending[targetId] = { [fromLeaderId] = expiresAt }
local pending: { [number]: { [number]: number } } = {}

local function nameOf(userId: number): string
	local p = Players:GetPlayerByUserId(userId)
	if p then
		return p.Name
	end
	return "Player"
end

function PartyService.GetLeader(userId: number): number?
	return partyOf[userId]
end

function PartyService.IsInParty(userId: number): boolean
	return partyOf[userId] ~= nil
end

-- Everyone who'd play together: the explicit party roster, or just the player when solo.
function PartyService.GetMembers(userId: number): { number }
	local leaderId = partyOf[userId]
	local party = leaderId and parties[leaderId]
	if party then
		return table.clone(party.members)
	end
	return { userId }
end

local function fire(userId: number, remote: string, payload: any)
	local p = Players:GetPlayerByUserId(userId)
	if p then
		Network:FireClient(remote, p, payload)
	end
end

local function statePayload(party: Party?): { [string]: any }
	local members = {}
	if party then
		for _, uid in party.members do
			table.insert(members, { userId = uid, name = nameOf(uid) })
		end
	end
	return { leaderId = party and party.leaderId, members = members, max = MAX_PARTY }
end

local function broadcast(party: Party)
	local payload = statePayload(party)
	for _, uid in party.members do
		fire(uid, "PartyState", payload)
	end
end

-- Drop a member; promote a new leader if needed, disband when only one remains.
local function leave(userId: number)
	local leaderId = partyOf[userId]
	if not leaderId then
		return
	end
	local party = parties[leaderId]
	partyOf[userId] = nil
	fire(userId, "PartyState", statePayload(nil)) -- they're solo now
	if not party then
		return
	end

	local i = table.find(party.members, userId)
	if i then
		table.remove(party.members, i)
	end

	if #party.members <= 1 then
		-- Disband: the lone remaining member goes solo.
		for _, uid in party.members do
			partyOf[uid] = nil
			fire(uid, "PartyState", statePayload(nil))
		end
		parties[leaderId] = nil
		return
	end

	if userId == leaderId then
		local newLeader = party.members[1]
		parties[newLeader] = party
		party.leaderId = newLeader
		parties[leaderId] = nil
		for _, uid in party.members do
			partyOf[uid] = newLeader
		end
	end
	broadcast(party)
end

local function ensureParty(leaderId: number): Party
	local party = parties[leaderId]
	if not party then
		party = { leaderId = leaderId, members = { leaderId } }
		parties[leaderId] = party
		partyOf[leaderId] = leaderId
	end
	return party
end

local function tryAdd(leaderId: number, targetId: number): boolean
	local party = parties[leaderId] or ensureParty(leaderId)
	if #party.members >= MAX_PARTY then
		return false
	end
	if table.find(party.members, targetId) then
		return true
	end
	-- Pull the target out of any prior party first.
	if partyOf[targetId] then
		leave(targetId)
	end
	table.insert(party.members, targetId)
	partyOf[targetId] = leaderId
	broadcast(party)
	return true
end

local function onInviteRequest(player: Player, payload: any)
	if type(payload) ~= "table" or typeof(payload.targetUserId) ~= "number" then
		return
	end
	local targetId = math.floor(payload.targetUserId)
	if targetId == player.UserId then
		return
	end
	local target = Players:GetPlayerByUserId(targetId)
	if not target then
		return
	end
	-- The inviter's party (forming one if they're solo) must have room.
	local leaderId = partyOf[player.UserId] or player.UserId
	local party = parties[leaderId]
	if party and #party.members >= MAX_PARTY then
		return
	end

	pending[targetId] = pending[targetId] or {}
	pending[targetId][leaderId] = os.clock() + INVITE_TTL
	fire(targetId, "PartyInvited", { fromUserId = leaderId, fromName = nameOf(leaderId) })
end

local function onInviteResponse(player: Player, payload: any)
	if type(payload) ~= "table" or typeof(payload.fromUserId) ~= "number" then
		return
	end
	local leaderId = math.floor(payload.fromUserId)
	local bucket = pending[player.UserId]
	local expires = bucket and bucket[leaderId]
	if bucket then
		bucket[leaderId] = nil
	end
	if not expires or os.clock() > expires then
		return -- no live invite
	end
	if payload.accept ~= true then
		return
	end
	-- The inviter has to still be here. Accepting an invite from someone who left built them a party
	-- around a ghost leader: ensureParty below would create the entry, nothing can ever remove it (their
	-- PlayerRemoving has already run), and the accepter sits in a two-member party with a name that
	-- isn't in the server.
	if not Players:GetPlayerByUserId(leaderId) then
		return
	end
	-- Make sure the inviter's party exists (they may still be solo).
	ensureParty(leaderId)
	tryAdd(leaderId, player.UserId)
end

local function onJoin(player: Player)
	local ok, joinData = pcall(function()
		return player:GetJoinData()
	end)
	if not ok or typeof(joinData) ~= "table" then
		return
	end
	local launch = joinData.LaunchData
	if typeof(launch) ~= "string" then
		return
	end
	local leaderStr = launch:match("^party=(%d+)$")
	local leaderId = leaderStr and tonumber(leaderStr)
	if not leaderId then
		return
	end
	if Players:GetPlayerByUserId(leaderId) then
		ensureParty(leaderId)
		tryAdd(leaderId, player.UserId)
	end
end

function PartyService:Init()
	Network.getRemoteEvent("PartyInviteRequest")
	Network.getRemoteEvent("PartyInvited")
	Network.getRemoteEvent("PartyInviteResponse")
	Network.getRemoteEvent("PartyState")
	Network.getRemoteEvent("PartyLeaveRequest")
end

function PartyService:Start()
	-- Per second. An invite puts a popup on SOMEONE ELSE's screen, which makes an unthrottled invite
	-- remote a harassment tool rather than merely wasted work — the one remote here where the cost of
	-- spamming it lands on a player who didn't ask for it.
	local inviteLimit = RateLimit.New(2)
	local responseLimit = RateLimit.New(4)
	Network.OnServerEvent("PartyInviteRequest"):Connect(function(player, payload)
		if inviteLimit:CheckRate(player) then
			onInviteRequest(player, payload)
		end
	end)
	Network.OnServerEvent("PartyInviteResponse"):Connect(function(player, payload)
		if responseLimit:CheckRate(player) then
			onInviteResponse(player, payload)
		end
	end)
	Network.OnServerEvent("PartyLeaveRequest"):Connect(function(player)
		leave(player.UserId)
	end)
	Players.PlayerRemoving:Connect(function(player)
		pending[player.UserId] = nil
		-- ...and the invites they SENT, which live in everyone else's bucket.
		for _, bucket in pending do
			bucket[player.UserId] = nil
		end
		leave(player.UserId)
	end)
	Players.PlayerAdded:Connect(onJoin)
	for _, p in Players:GetPlayers() do
		onJoin(p)
	end
end

return PartyService
