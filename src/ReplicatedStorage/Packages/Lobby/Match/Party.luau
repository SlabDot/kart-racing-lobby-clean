--!nonstrict
-- Lobby/Party: invite/accept/leader-teleport-everyone party flow. Server-only.
-- Uses a single RemoteEvent for client→server invite/accept actions.
--
-- Party.start()
-- Party.invite(leader, invitee)
-- Party.acceptInvite(invitee)
-- Party.kick(leader, member)
-- Party.teleport(leader, placeId)  -> TeleportPartyAsync
-- Party.PartyChanged:Connect(function(player, partyId, members) end)

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService   = game:GetService("TeleportService")

local Packages = ReplicatedStorage:WaitForChild("Packages")
local Net      = require(Packages.Net)
local Signal   = require(Packages.Signal)

local Party = {}
Party.PartyChanged = Signal.new()
Party.InviteReceived = Signal.new()  -- (invitee, leader)

local parties = {}     -- [partyId] = { leader = player, members = { player, ... } }
local memberOf = {}    -- [player] = partyId
local invites = {}     -- [invitee] = leader

local nextId = 0
local function newPartyId() nextId += 1; return "p" .. nextId end

local function newParty(leader)
	local id = newPartyId()
	parties[id] = { leader = leader, members = { leader } }
	memberOf[leader] = id
	return id
end

function Party.invite(leader: Player, invitee: Player)
	local id = memberOf[leader] or newParty(leader)
	invites[invitee] = leader
	Party.InviteReceived:Fire(invitee, leader)
end

function Party.acceptInvite(invitee: Player)
	local leader = invites[invitee]; if not leader then return end
	invites[invitee] = nil
	local id = memberOf[leader] or newParty(leader)
	local party = parties[id]
	-- Remove invitee from any existing party
	local prev = memberOf[invitee]
	if prev and parties[prev] then
		local p = parties[prev]
		for i, m in ipairs(p.members) do if m == invitee then table.remove(p.members, i); break end end
		if #p.members == 0 then parties[prev] = nil end
	end
	table.insert(party.members, invitee)
	memberOf[invitee] = id
	Party.PartyChanged:Fire(invitee, id, party.members)
	for _, m in ipairs(party.members) do Party.PartyChanged:Fire(m, id, party.members) end
end

function Party.leave(player: Player)
	local id = memberOf[player]; if not id then return end
	local party = parties[id]
	for i, m in ipairs(party.members) do if m == player then table.remove(party.members, i); break end end
	memberOf[player] = nil
	Party.PartyChanged:Fire(player, nil, {})
	if #party.members == 0 then parties[id] = nil
	else for _, m in ipairs(party.members) do Party.PartyChanged:Fire(m, id, party.members) end end
end

function Party.kick(leader: Player, member: Player)
	local id = memberOf[leader]; if not id or parties[id].leader ~= leader then return end
	Party.leave(member)
end

function Party.teleport(leader: Player, placeId: number)
	local id = memberOf[leader]
	if not id or parties[id].leader ~= leader then return false end
	local players = parties[id].members
	local ok = pcall(function() TeleportService:TeleportPartyAsync(placeId, players) end)
	return ok
end

function Party.start()
	-- Optional remote wiring; consumer can do this themselves.
	local Remotes = Net.Define("Party", { Action = "RE" })
	Remotes.Action.OnServerEvent:Connect(function(player, verb, target)
		if verb == "invite" and typeof(target) == "Instance" then Party.invite(player, target)
		elseif verb == "accept" then Party.acceptInvite(player)
		elseif verb == "leave" then Party.leave(player)
		end
	end)
	Players.PlayerRemoving:Connect(Party.leave)
end

return Party
