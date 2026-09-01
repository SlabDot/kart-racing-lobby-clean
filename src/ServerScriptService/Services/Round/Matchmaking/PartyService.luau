--@title: PartyService
--[[@description:
	Lobby parties of up to MAX_PARTY players. A player invites a friend; on accept they join the
	inviter's party. Parties matchmake together (MatchmakingService queues the whole roster as one
	group). The party id IS the leader's userId; partyOf maps every member back to it. A solo
	player has no entry (an implicit party of one) until they form a group.

	Every rejection answers over PartyInviteResult rather than returning silently — a party invite is
	otherwise unacked in both directions, so "nothing happened" was the only failure mode the player
	ever saw. The caps behind those answers (MAX_OUTSTANDING, INVITE_COOLDOWN, DECLINE_LIMIT) exist
	because an invite draws a popup on someone else's screen; the rate limit alone only slows that down.

	Only a player standing free in the hub can be invited or invite — a queue pad, a Play-menu ticket
	or a match all mean the next thing that happens to them is already decided. Re-checked on ACCEPT
	too: an invite lives for INVITE_TTL seconds and either side can commit in that time.

	A friend invited via the client's SocialService prompt carries LaunchData "party=<leaderId>";
	on join, if that leader is still in THIS server with room, they're auto-added (best-effort —
	cross-server joins land wherever Roblox routes them).

	members[1] IS the leader, always — the client indexes the roster as party seats off that.

	Remotes:
		PartyInviteRequest  (C->S) { targetUserId }
		PartyInvited        (S->C) { fromUserId, fromName }
		PartyInviteResponse (C->S) { fromUserId, accept, ignored }
		PartyInviteResult   (S->C) { state, name, why, max }
		    state: sent | joined | declined | ignored | full | lost | already | theirs | busy |
		           youBusy | pending | cooldown | blocked | toomany | gone
		    why:   match | spectate | training | pad | queue  -- only on busy / youBusy
		PartyState          (S->C) { leaderId, members = { { userId, name } }, max }
		PartyStateRequest   (C->S) -- the client's hello; see below
		PartyLeaveRequest   (C->S)
		PartyKickRequest    (C->S) { targetUserId }   leader only
		PartyPromoteRequest (C->S) { targetUserId }   leader only
		PartyKicked         (S->C) { byName }

	API: GetMembers(userId) / GetLeader(userId) / IsInParty(userId)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local MatchLayer = require(Shared.MatchLayer)
local Zones = require(Shared.Zones)
-- Called, never bound at the top: MatchmakingService and LobbyQueueService both Import US, so
-- resolving either while this file is still loading is a cycle. Import caches, so the call is cheap.
local Import = require(script:FindFirstAncestor("Services").Import)

local MAX_PARTY = 5
local INVITE_TTL = 60 -- seconds an invite stays acceptable
-- Per (sender, target) pair rather than per party: leaving a party must not reset who you have
-- already pestered.
local INVITE_COOLDOWN = 25 -- before the same person can be asked again after a decline or a lapse
local MAX_OUTSTANDING = 4 -- live invites one party can have in flight at once
local DECLINE_LIMIT = 3 -- declines from one target before that sender is cut off for the session

local PartyService = {}

type Party = { leaderId: number, members: { number } }
type Invite = { expires: number, fromId: number }

local parties: { [number]: Party } = {} -- keyed by leaderId
local partyOf: { [number]: number } = {} -- userId -> leaderId
-- pending[targetId][leaderId] — keyed by the PARTY, since that is what an accept joins, but each
-- entry remembers the member who actually pressed: the anti-spam tallies below are about a person.
local pending: { [number]: { [number]: Invite } } = {}
local cooldown: { [number]: { [number]: number } } = {} -- cooldown[fromId][targetId] = readyAt
local declines: { [number]: { [number]: number } } = {} -- declines[targetId][fromId] = count
-- A result owed to a player whose client was not listening yet. A LaunchData join is decided during
-- PlayerAdded, long before their LocalScripts run, so firing at them then is firing into the void.
local greeting: { [number]: any } = {}
-- A party crossing a teleport. The roster only ever lived in this server's memory, so a match on a
-- reserved server disbanded one: every member left, PlayerRemoving ran leave(), and they came home
-- strangers. Each traveller carries the same roster out in their TeleportData and the far side
-- rebuilds it from the copies that AGREE, so one player's data can never invent a party around
-- someone whose own copy says otherwise. Kept past the rebuild for the member who lands late.
local TRAVEL_FIELD = "parties"
local TRAVEL_TTL = 120
type Claim = { members: { number }, expires: number }
local claims: { [number]: Claim } = {}

local function nameOf(userId: number): string
	local p = Players:GetPlayerByUserId(userId)
	if p then
		return p.DisplayName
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

local function result(userId: number, state: string, name: string?, why: string?)
	fire(userId, "PartyInviteResult", { state = state, name = name, why = why, max = MAX_PARTY })
end

-- Zone.Queue is deliberately NOT free even though it is lobby-side: a pad that is already counting
-- down owns what happens to that player next.
local ZONE_WHY: { [string]: string } = {
	[Zones.Zone.Match] = "match",
	[Zones.Zone.Spectate] = "spectate",
	[Zones.Zone.Training] = "training",
	[Zones.Zone.Queue] = "pad",
}

-- Why this player can't be pulled into a party, or nil if they can. A REASON rather than a boolean so
-- the toast can say "Denis is in a match" instead of "Denis is busy"; the codes are the vocabulary
-- PartyController turns into words.
local function busyWhy(player: Player): string?
	local zone = player:GetAttribute(Zones.ATTR)
	local why = if type(zone) == "string" then ZONE_WHY[zone] else nil
	if why then
		return why
	end
	-- Below the zone: a match layer stamped before the zone recomputes, and the two commitments that
	-- are not zones at all — a Play-menu ticket and a pad the player has already been handed to.
	if MatchLayer.isMatch(player:GetAttribute(MatchLayer.KART_ATTR)) then
		return "match"
	end
	if Import("MatchmakingService").HasTicket(player.UserId) then
		return "queue"
	end
	if Import("LobbyQueueService").IsCommitted(player.UserId) then
		return "pad"
	end
	return nil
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

-- Move the crown. The party id IS the leader's userId, so this re-keys `parties`, repoints every
-- member's `partyOf`, and pulls the new leader to seat 1 to keep the members[1]-is-leader invariant.
-- Does NOT broadcast — the caller decides when the roster is settled enough to send.
local function rekey(party: Party, newLeaderId: number)
	local oldId = party.leaderId
	if newLeaderId == oldId then
		return
	end
	local i = table.find(party.members, newLeaderId)
	if not i then
		return
	end
	table.remove(party.members, i)
	table.insert(party.members, 1, newLeaderId)
	party.leaderId = newLeaderId
	parties[newLeaderId] = party
	parties[oldId] = nil
	for _, uid in party.members do
		partyOf[uid] = newLeaderId
	end
end

-- Drop a member; promote a new leader if needed, disband when only one remains.
local function leave(userId: number)
	local leaderId = partyOf[userId]
	if not leaderId then
		return
	end
	-- The queue holds the roster as it was when Play was pressed, so a departure has to take that
	-- snapshot down with it.
	Import("MatchmakingService").DropQueuedGroup(userId)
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
		-- Succession is by seat order, so the longest-standing member inherits.
		rekey(party, party.members[1])
	end
	broadcast(party)
end

-- Every traveller carries the same table, leader first, so an exact compare is the strictest form of
-- "both of you say the same thing".
local function sameRoster(a: { number }, b: { number }): boolean
	if #a ~= #b then
		return false
	end
	for i, uid in a do
		if b[i] ~= uid then
			return false
		end
	end
	return true
end

local function claimOf(userId: number): Claim?
	local claim = claims[userId]
	if claim and os.clock() > claim.expires then
		claims[userId] = nil
		return nil
	end
	return claim
end

-- Rebuild an arriving player's travelling party. Runs on every arrival, so whoever lands last is the
-- one that completes it, and a straggler joins the party the others already formed.
local function restoreTravelled(player: Player)
	local claim = claimOf(player.UserId)
	if not claim or partyOf[player.UserId] then
		return
	end
	local landed: { number } = {}
	local rejoin: number? = nil
	for _, uid in claim.members do
		local other = claimOf(uid)
		if other and sameRoster(other.members, claim.members) and Players:GetPlayerByUserId(uid) then
			local leaderId = partyOf[uid]
			if leaderId then
				rejoin = rejoin or leaderId
			else
				table.insert(landed, uid)
			end
		end
	end
	local joined = if rejoin then parties[rejoin] else nil
	if joined then
		if #joined.members < MAX_PARTY then
			table.insert(joined.members, player.UserId)
			partyOf[player.UserId] = joined.leaderId
			broadcast(joined)
		end
		return
	end
	-- Alone so far: a later arrival re-runs this and finds them.
	if #landed <= 1 then
		return
	end
	-- landed[1] is the roster's own seat order, so the leader keeps the crown and, if they didn't make
	-- the trip, the longest-standing member inherits it exactly as leave() would have.
	local leaderId = landed[1]
	local rebuilt: Party = { leaderId = leaderId, members = landed }
	parties[leaderId] = rebuilt
	for _, uid in landed do
		partyOf[uid] = leaderId
	end
	broadcast(rebuilt)
end

local function readTravelled(player: Player, joinData: { [string]: any })
	local data = joinData.TeleportData
	local list = if typeof(data) == "table" then data[TRAVEL_FIELD] else nil
	if typeof(list) ~= "table" then
		return
	end
	for _, entry in list :: { any } do
		local members = if typeof(entry) == "table" then entry.members else nil
		if typeof(members) == "table" and table.find(members, player.UserId) then
			claims[player.UserId] = { members = members, expires = os.clock() + TRAVEL_TTL }
			return
		end
	end
end

-- The parties among `players`, for the TeleportData they are about to ride. Only members actually
-- making the trip are listed: someone left behind is not in the party that lands.
function PartyService.TravelSnapshot(players: { Player }): { { members: { number } } }?
	local going: { [number]: boolean } = {}
	for _, p in players do
		going[p.UserId] = true
	end
	local out: { { members: { number } } } = {}
	local seen: { [number]: boolean } = {}
	for _, p in players do
		local leaderId = partyOf[p.UserId]
		local party = if leaderId then parties[leaderId] else nil
		if party and leaderId and not seen[leaderId] then
			seen[leaderId] = true
			local members: { number } = {}
			for _, uid in party.members do
				if going[uid] then
					table.insert(members, uid)
				end
			end
			if #members > 1 then
				table.insert(out, { members = members })
			end
		end
	end
	return if #out > 0 then out else nil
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
	-- They are spoken for, so every other invite still waiting on them is dead. Left alive it is a
	-- trapdoor: nobody can invite someone already in a party, but an invite sent BEFORE they joined
	-- stays acceptable for its full TTL, and accepting it runs leave() and rips them out of the party
	-- they are standing in — silently, from a popup they never dismissed.
	pending[targetId] = nil
	broadcast(party)
	return true
end

local function tally(store: { [number]: { [number]: number } }, a: number): { [number]: number }
	local bucket = store[a]
	if not bucket then
		bucket = {}
		store[a] = bucket
	end
	return bucket
end

-- Every reason an invite can be refused, in the order the player would want to hear them: what is
-- wrong with the party first, then with either person, then with how often they've asked. Returns the
-- state and, where one applies, the `why` behind it.
local function refusal(player: Player, target: Player, leaderId: number): (string?, string?)
	local targetId = target.UserId
	local party = parties[leaderId]
	if party and #party.members >= MAX_PARTY then
		return "full"
	end
	if partyOf[targetId] == leaderId then
		return "already"
	end
	if partyOf[targetId] then
		return "theirs"
	end
	local mine = busyWhy(player)
	if mine then
		return "youBusy", mine
	end
	local theirs = busyWhy(target)
	if theirs then
		return "busy", theirs
	end
	if (declines[targetId] and declines[targetId][player.UserId] or 0) >= DECLINE_LIMIT then
		return "blocked"
	end
	local ready = cooldown[player.UserId] and cooldown[player.UserId][targetId]
	if ready and os.clock() < ready then
		local live = pending[targetId] and pending[targetId][leaderId]
		return if live and os.clock() < live.expires then "pending" else "cooldown"
	end
	local outstanding = 0
	for _, bucket in pending do
		local invite = bucket[leaderId]
		if invite and os.clock() < invite.expires then
			outstanding += 1
		end
	end
	if outstanding >= MAX_OUTSTANDING then
		return "toomany"
	end
	return nil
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
		result(player.UserId, "gone")
		return
	end
	-- The invite belongs to the party, not to whoever pressed: accepting it joins the roster, and any
	-- member may extend it.
	local leaderId = partyOf[player.UserId] or player.UserId
	local no, why = refusal(player, target, leaderId)
	if no then
		result(player.UserId, no, target.DisplayName, why)
		return
	end

	pending[targetId] = pending[targetId] or {}
	pending[targetId][leaderId] = { expires = os.clock() + INVITE_TTL, fromId = player.UserId }
	-- Armed at SEND, covering the whole life of the invite plus the cooldown, because an invite that
	-- is simply ignored produces no event to arm it from.
	tally(cooldown, player.UserId)[targetId] = os.clock() + INVITE_TTL + INVITE_COOLDOWN
	fire(targetId, "PartyInvited", { fromUserId = leaderId, fromName = player.DisplayName })
	result(player.UserId, "sent", target.DisplayName)
end

local function onInviteResponse(player: Player, payload: any)
	if type(payload) ~= "table" or typeof(payload.fromUserId) ~= "number" then
		return
	end
	local fromId = math.floor(payload.fromUserId)
	local bucket = pending[player.UserId]
	local invite = bucket and bucket[fromId]
	if bucket then
		bucket[fromId] = nil
	end
	if not invite or os.clock() > invite.expires then
		return -- no live invite
	end
	local senderId = invite.fromId

	if payload.accept ~= true then
		-- `ignored` separates a real Decline from the popup answering for them (a lapsed TTL, a newer
		-- request taking the frame). Two things ride on the difference: only a press counts toward the
		-- cut-off — being unable to reach someone must not be what bans a sender from ever inviting them
		-- again — and only a press is reported as a decline, because the sender is owed the truth about
		-- which of the two happened. Both still arm the cooldown; the invite is dead either way.
		local pressed = payload.ignored ~= true
		if pressed then
			local counts = tally(declines, player.UserId)
			counts[senderId] = (counts[senderId] or 0) + 1
		end
		tally(cooldown, senderId)[player.UserId] = os.clock() + INVITE_COOLDOWN
		result(senderId, if pressed then "declined" else "ignored", player.DisplayName)
		return
	end

	-- The inviter has to still be here. Accepting an invite from someone who left built them a party
	-- around a ghost leader: ensureParty below would create the entry, nothing can ever remove it (their
	-- PlayerRemoving has already run), and the accepter sits in a two-member party with a name that
	-- isn't in the server.
	local inviter = Players:GetPlayerByUserId(fromId)
	if not inviter then
		result(player.UserId, "gone")
		return
	end
	-- Re-checked, not trusted from send time: an invite lives a minute, and either side can walk onto
	-- a queue pad or into a match in that minute.
	local mine = busyWhy(player)
	if mine then
		result(player.UserId, "youBusy", nil, mine)
		return
	end
	local theirs = busyWhy(inviter)
	if theirs then
		result(player.UserId, "busy", inviter.DisplayName, theirs)
		return
	end
	-- You accepted a PERSON, not a party id. If the crown moved while the invite sat open, the id it
	-- carries names a party that no longer exists — join whichever party the inviter is in NOW.
	local leaderId = partyOf[fromId] or fromId
	ensureParty(leaderId)
	if not tryAdd(leaderId, player.UserId) then
		result(player.UserId, "lost")
		result(senderId, "full", player.DisplayName)
		return
	end
	-- They said yes, so nothing they did before it is held against the sender any more.
	local cd = cooldown[senderId]
	if cd then
		cd[player.UserId] = nil
	end
	local counts = declines[player.UserId]
	if counts then
		counts[senderId] = nil
	end
	result(senderId, "joined", player.DisplayName)
end

-- The client's hello, fired once its listeners are up. Without it the first PartyState a player ever
-- needs is the one sent while their LocalScripts were still loading — the LaunchData join path fires
-- it during PlayerAdded — and a joiner sat in a party the server knew about and their screen didn't.
local function onStateRequest(player: Player)
	local leaderId = partyOf[player.UserId]
	fire(player.UserId, "PartyState", statePayload(leaderId and parties[leaderId]))
	local owed = greeting[player.UserId]
	if owed then
		greeting[player.UserId] = nil
		fire(player.UserId, "PartyInviteResult", owed)
	end
end

-- The party the caller LEADS, or nil. Every leader-only action goes through this rather than trusting
-- a leaderId off the wire.
local function ledBy(player: Player): Party?
	local party = parties[player.UserId]
	if party and party.leaderId == player.UserId then
		return party
	end
	return nil
end

local function targetOf(player: Player, payload: any): number?
	if type(payload) ~= "table" or typeof(payload.targetUserId) ~= "number" then
		return nil
	end
	local targetId = math.floor(payload.targetUserId)
	if targetId == player.UserId then
		return nil
	end
	return targetId
end

local function onKickRequest(player: Player, payload: any)
	local party = ledBy(player)
	local targetId = targetOf(player, payload)
	if not (party and targetId and table.find(party.members, targetId)) then
		return
	end
	leave(targetId)
	fire(targetId, "PartyKicked", { byName = nameOf(player.UserId) })
end

local function onPromoteRequest(player: Player, payload: any)
	local party = ledBy(player)
	local targetId = targetOf(player, payload)
	if not (party and targetId and table.find(party.members, targetId)) then
		return
	end
	rekey(party, targetId)
	broadcast(party)
end

local function onJoin(player: Player)
	local ok, joinData = pcall(function()
		return player:GetJoinData()
	end)
	if not ok or typeof(joinData) ~= "table" then
		return
	end
	readTravelled(player, joinData)
	restoreTravelled(player)
	local launch = joinData.LaunchData
	if typeof(launch) ~= "string" then
		return
	end
	local leaderStr = launch:match("^party=(%d+)$")
	local leaderId = leaderStr and tonumber(leaderStr)
	if not leaderId then
		return
	end
	-- Answers are queued rather than fired: this runs during PlayerAdded, and nothing on their client
	-- is listening for another few seconds. onStateRequest flushes it.
	local leader = Players:GetPlayerByUserId(leaderId)
	if not leader then
		greeting[player.UserId] = { state = "gone" } -- Roblox routed them to a different server
		return
	end
	local why = busyWhy(leader)
	if why then
		greeting[player.UserId] = { state = "busy", name = leader.DisplayName, why = why }
		return
	end
	ensureParty(leaderId)
	if tryAdd(leaderId, player.UserId) then
		result(leaderId, "joined", player.DisplayName)
	else
		greeting[player.UserId] = { state = "lost", max = MAX_PARTY }
	end
end

local function forget(userId: number)
	claims[userId] = nil
	pending[userId] = nil
	cooldown[userId] = nil
	declines[userId] = nil
	greeting[userId] = nil
	-- ...and everything they left in everyone else's buckets.
	for _, bucket in pending do
		bucket[userId] = nil
	end
	for _, bucket in cooldown do
		bucket[userId] = nil
	end
	for _, bucket in declines do
		bucket[userId] = nil
	end
end

function PartyService:Init()
	Network.getRemoteEvent("PartyInviteRequest")
	Network.getRemoteEvent("PartyInvited")
	Network.getRemoteEvent("PartyInviteResponse")
	Network.getRemoteEvent("PartyInviteResult")
	Network.getRemoteEvent("PartyState")
	Network.getRemoteEvent("PartyStateRequest")
	Network.getRemoteEvent("PartyLeaveRequest")
	Network.getRemoteEvent("PartyKickRequest")
	Network.getRemoteEvent("PartyPromoteRequest")
	Network.getRemoteEvent("PartyKicked")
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
	-- Roster edits are cheap and land only on the caller's own party, so these are throttled against
	-- churn rather than abuse: a held-down button must not re-broadcast the roster every frame.
	local rosterLimit = RateLimit.New(4)
	Network.OnServerEvent("PartyStateRequest"):Connect(function(player)
		if rosterLimit:CheckRate(player) then
			onStateRequest(player)
		end
	end)
	Network.OnServerEvent("PartyLeaveRequest"):Connect(function(player)
		if rosterLimit:CheckRate(player) then
			leave(player.UserId)
		end
	end)
	Network.OnServerEvent("PartyKickRequest"):Connect(function(player, payload)
		if rosterLimit:CheckRate(player) then
			onKickRequest(player, payload)
		end
	end)
	Network.OnServerEvent("PartyPromoteRequest"):Connect(function(player, payload)
		if rosterLimit:CheckRate(player) then
			onPromoteRequest(player, payload)
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		forget(player.UserId)
		leave(player.UserId)
	end)
	Players.PlayerAdded:Connect(onJoin)
	for _, p in Players:GetPlayers() do
		onJoin(p)
	end
end

return PartyService
