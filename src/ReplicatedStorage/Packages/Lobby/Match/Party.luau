--!nonstrict
-- Lobby/Match/Party: invite/accept/leader-teleport-everyone party flow.
-- Server-only. Uses a single RemoteEvent for client→server actions.
--
-- Party.start()                                       -- wire remote + cleanup
-- Party.invite(leader, invitee)                       -- expires after INVITE_TTL
-- Party.acceptInvite(invitee)
-- Party.declineInvite(invitee)
-- Party.leave(player)
-- Party.kick(leader, member)
-- Party.teleport(leader, placeId)
-- Party.of(player) -> { id, leader, members }
-- Party.PartyChanged:Connect(function(player, partyId, members) end)
-- Party.InviteReceived:Connect(function(invitee, leader) end)
-- Party.InviteExpired:Connect(function(invitee, leader) end)

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")
local TeleportService   = game:GetService("TeleportService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Net      = require(Packages.Net)
local Signal   = require(Packages.Signal)

assert(RunService:IsServer(), "Lobby.Match.Party is server-only")

local INVITE_TTL = 30  -- seconds

local Party = {}
Party.PartyChanged    = Signal.new()
Party.InviteReceived  = Signal.new()
Party.InviteExpired   = Signal.new()

local parties  = {}  -- [partyId] = { leader, members }
local memberOf = {}  -- [player] = partyId
local invites  = {}  -- [invitee] = { leader, expiresAt }

local _started = false
local _conns   = {}

local nextId = 0
local function newPartyId() nextId += 1; return "p" .. nextId end

local function newParty(leader): string
	local id = newPartyId()
	parties[id] = { leader = leader, members = { leader } }
	memberOf[leader] = id
	return id
end

local function removeFromParty(party, player): boolean
	for i, m in ipairs(party.members) do
		if m == player then table.remove(party.members, i); return true end
	end
	return false
end

local function fireMembers(party, partyId)
	for _, m in ipairs(party.members) do
		Party.PartyChanged:Fire(m, partyId, party.members)
	end
end

function Party.invite(leader: Player, invitee: Player)
	if leader == invitee then return end
	if leader.Parent ~= Players or invitee.Parent ~= Players then return end
	if not memberOf[leader] then newParty(leader) end
	invites[invitee] = { leader = leader, expiresAt = os.clock() + INVITE_TTL }
	Party.InviteReceived:Fire(invitee, leader)
end

function Party.acceptInvite(invitee: Player)
	local inv = invites[invitee]
	if not inv or os.clock() > inv.expiresAt then
		invites[invitee] = nil
		return
	end
	local leader = inv.leader
	invites[invitee] = nil
	if leader.Parent ~= Players then return end

	local id = memberOf[leader] or newParty(leader)
	local party = parties[id]

	-- Detach from any existing party first so signals fire in order.
	local prevId = memberOf[invitee]
	if prevId and parties[prevId] and prevId ~= id then
		local prev = parties[prevId]
		removeFromParty(prev, invitee)
		if #prev.members == 0 then parties[prevId] = nil
		else fireMembers(prev, prevId) end
	end

	table.insert(party.members, invitee)
	memberOf[invitee] = id
	fireMembers(party, id)
end

function Party.declineInvite(invitee: Player)
	local inv = invites[invitee]; if not inv then return end
	invites[invitee] = nil
	Party.InviteExpired:Fire(invitee, inv.leader)
end

function Party.leave(player: Player)
	-- Drop any pending invite for this player as well as their party seat.
	if invites[player] then invites[player] = nil end

	local id = memberOf[player]; if not id then return end
	local party = parties[id]
	removeFromParty(party, player)
	memberOf[player] = nil
	Party.PartyChanged:Fire(player, nil, {})

	if #party.members == 0 then
		parties[id] = nil
		return
	end
	-- If the leader left, hand off to the next member.
	if party.leader == player then
		party.leader = party.members[1]
	end
	fireMembers(party, id)
end

function Party.kick(leader: Player, member: Player)
	local id = memberOf[leader]
	if not id or parties[id].leader ~= leader then return end
	if leader == member then return end
	Party.leave(member)
end

function Party.teleport(leader: Player, placeId: number): boolean
	local id = memberOf[leader]
	if not id or parties[id].leader ~= leader then return false end
	local players = parties[id].members
	local ok, err = pcall(function() TeleportService:TeleportPartyAsync(placeId, players) end)
	if not ok then warn("[Party] teleport failed: " .. tostring(err)) end
	return ok
end

function Party.of(player: Player)
	local id = memberOf[player]; if not id then return nil end
	local p = parties[id]
	return { id = id, leader = p.leader, members = p.members }
end

local function expireInvitesLoop()
	while _started do
		local now = os.clock()
		for invitee, inv in pairs(invites) do
			if now > inv.expiresAt then
				invites[invitee] = nil
				Party.InviteExpired:Fire(invitee, inv.leader)
			end
		end
		task.wait(2)
	end
end

function Party.start()
	if _started then return end
	_started = true

	local Remotes = Net.Define("Party", { Action = "RE" })
	table.insert(_conns, Remotes.Action.OnServerEvent:Connect(function(player, verb, target)
		if verb == "invite" and typeof(target) == "Instance" and target:IsA("Player") then
			Party.invite(player, target)
		elseif verb == "accept" then Party.acceptInvite(player)
		elseif verb == "decline" then Party.declineInvite(player)
		elseif verb == "leave" then Party.leave(player)
		end
	end))
	table.insert(_conns, Players.PlayerRemoving:Connect(Party.leave))

	task.spawn(expireInvitesLoop)
end

function Party.stop()
	for _, c in ipairs(_conns) do c:Disconnect() end
	table.clear(_conns)
	_started = false
end

return Party
