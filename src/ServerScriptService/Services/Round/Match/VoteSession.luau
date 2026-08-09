--@title: VoteSession
--[[@description:
	Per-match map vote — the multi-match form of VotingService. One VoteSession runs the ballot for
	ONE match's members only (Network:FireClient, never FireAllClients), so concurrent matches each
	vote on their own candidate list without stepping on each other. Reuses the existing OpenVote /
	VoteUpdated / VoteResolved / CastVote remotes; the payload shape matches VotingService so the
	client vote UI works unchanged. VoteHurry is the one addition: once every member has voted the
	ballot clock is cut short, and the clients are told so their countdown drops with it.

	A module-level player→session registry + a single CastVote handler routes each member's cast to
	their own session. Casts from a player with no active session are ignored, so this coexists with
	VotingService's own CastVote handler (idle on the lobby place, live on the match place).

	Closure-table handle (no metatables), driven by Match.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local MapConfig = require(Config.MapConfig)

local CAST_VOTE_RATE = 4

local VoteSession = {}

local sessionByPlayer: { [Player]: any } = {}
local voteRateLimit: any = nil
local handlerConnected = false

local function buildCandidatePayload(candidates: { string })
	local list = {}
	for _, mapName in candidates do
		local config = MapConfig.Get(mapName)
		table.insert(list, {
			name = mapName,
			displayName = config and config.DisplayName or mapName,
			imageId = config and config.ImageId or "",
		})
	end
	return list
end

-- Wire the shared CastVote route + cleanup once. VoteSession votes are fired into the same remote
-- VotingService owns; the registry guard means each handler only acts on casts meant for it.
local function ensureHandler()
	if handlerConnected then
		return
	end
	handlerConnected = true
	voteRateLimit = RateLimit.New(CAST_VOTE_RATE)

	Network.getRemoteEvent("OpenVote")
	Network.getRemoteEvent("VoteUpdated")
	Network.getRemoteEvent("VoteResolved")
	Network.getRemoteEvent("VoteHurry")
	Network.getRemoteEvent("CastVote")

	Network.OnServerEvent("CastVote"):Connect(function(player, mapName)
		local session = sessionByPlayer[player]
		if not session then
			return
		end
		if typeof(mapName) ~= "string" then
			return
		end
		if not voteRateLimit:CheckRate(player) then
			return
		end
		session.cast(player, mapName)
	end)

	Players.PlayerRemoving:Connect(function(player)
		local session = sessionByPlayer[player]
		if session then
			session.remove(player)
		end
	end)
end

-- members: this match's roster; candidates: the ballot; duration: vote length (drives OpenVote + syncTo).
function VoteSession.new(members: { Player }, candidates: { string }, duration: number)
	ensureHandler()

	local self = {}
	local candidateSet: { [string]: boolean } = {}
	for _, name in candidates do
		candidateSet[name] = true
	end
	local payload = buildCandidatePayload(candidates)
	local votes: { [Player]: string } = {}
	local voteEndsAt = os.clock() + duration
	local closed = false

	local function connected(): { Player }
		local out = {}
		for _, p in members do
			if p.Parent == Players then
				table.insert(out, p)
			end
		end
		return out
	end

	local function tallies(): { [string]: number }
		local t = {}
		for _, name in candidates do
			t[name] = 0
		end
		for _, name in votes do
			t[name] = (t[name] or 0) + 1
		end
		return t
	end

	-- Who voted for each map (userIds), so the client can show each voter's avatar on their pick.
	-- The client derives the count from the list length too, so VoteUpdated carries this instead of
	-- bare tallies.
	local function votersByMap(): { [string]: { number } }
		local byMap: { [string]: { number } } = {}
		for _, name in candidates do
			byMap[name] = {}
		end
		for p, name in votes do
			if byMap[name] then
				table.insert(byMap[name], p.UserId)
			end
		end
		return byMap
	end

	local function broadcastTallies()
		local v = votersByMap()
		for _, p in connected() do
			Network:FireClient("VoteUpdated", p, v)
		end
	end

	for _, p in members do
		sessionByPlayer[p] = self
	end

	function self.cast(player: Player, mapName: string)
		if closed or not candidateSet[mapName] then
			return
		end
		if votes[player] == mapName then
			return
		end
		votes[player] = mapName
		broadcastTallies()
	end

	-- Everyone still here has picked something. False for an empty session: a match whose last member
	-- left is abandoned, not decided.
	function self.allVoted(): boolean
		local live = connected()
		if #live == 0 then
			return false
		end
		for _, p in live do
			if not votes[p] then
				return false
			end
		end
		return true
	end

	-- Bring the deadline forward and say so, so each client's ballot clock drops with it instead of
	-- counting down to a vote that has already closed. Never extends: the ballot can only get shorter.
	function self.hurry(seconds: number): number
		local remaining = math.max(0, voteEndsAt - os.clock())
		if closed or seconds >= remaining then
			return remaining
		end
		voteEndsAt = os.clock() + seconds
		for _, p in connected() do
			Network:FireClient("VoteHurry", p, { duration = seconds })
		end
		return seconds
	end

	function self.remove(player: Player)
		if sessionByPlayer[player] == self then
			sessionByPlayer[player] = nil
		end
		if votes[player] then
			votes[player] = nil
			if not closed then
				broadcastTallies()
			end
		end
	end

	-- Late-join replay (a member who reconnects mid-vote): remaining duration so their timer lines up.
	function self.syncTo(player: Player)
		if closed then
			return
		end
		Network:FireClient("OpenVote", player, {
			candidates = payload,
			duration = math.max(0, voteEndsAt - os.clock()),
		})
		Network:FireClient("VoteUpdated", player, votersByMap())
	end

	-- Top candidate; random among ties; random of all if nobody voted.
	function self.close(): string
		if closed then
			return candidates[1]
		end
		closed = true

		local t = tallies()
		local maxVotes = 0
		for _, count in t do
			if count > maxVotes then
				maxVotes = count
			end
		end
		local top: { string } = {}
		if maxVotes == 0 then
			top = table.clone(candidates)
		else
			for name, count in t do
				if count == maxVotes then
					table.insert(top, name)
				end
			end
		end
		local winner = top[math.random(1, #top)]

		for _, p in connected() do
			Network:FireClient("VoteResolved", p, winner)
		end
		for _, p in members do
			if sessionByPlayer[p] == self then
				sessionByPlayer[p] = nil
			end
		end
		return winner
	end

	for _, p in connected() do
		Network:FireClient("OpenVote", p, { candidates = payload, duration = duration })
	end
	broadcastTallies()

	return self
end

return VoteSession
