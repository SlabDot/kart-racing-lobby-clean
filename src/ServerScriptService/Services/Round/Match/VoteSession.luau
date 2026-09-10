--@title: VoteSession
--[[@description:
	Per-match map vote — the multi-match form of VotingService. One VoteSession runs the ballot for
	ONE match's members only (Network:FireClient, never FireAllClients), so concurrent matches each
	vote on their own candidate list without stepping on each other. Reuses the existing OpenVote /
	VoteUpdated / VoteResolved / CastVote remotes; the payload shape matches VotingService so the
	client vote UI works unchanged. VoteHurry is the one addition: once every member has voted the
	ballot clock is cut short, and the clients are told so their countdown drops with it.

	AI RACERS VOTE TOO. A bot-filled match reserves its field before the ballot opens (BotDriver
	reserveGrid) and hands the personas here, so each kart that is about to be on the grid puts its own
	name and face on a map a second or two in. They are counted in the tally like anybody else — on a
	solo player's bot match that is the difference between a ballot they are filling in alone and a
	lobby of racers picking a track. The vote can still only be HURRIED once the bots are in, or the
	ballot would close before the thing it is showing had happened.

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
-- When an AI racer casts, seconds after it joins the ballot. Never instant (a vote that is already
-- there when the screen opens is scenery) and never late enough to be the thing everyone is waiting
-- on — the window is halved again on a ballot shorter than this.
local BOT_VOTE_BY = NumberRange.new(1.5, 6)

local VoteSession = {}

local sessionByPlayer: { [Player]: any } = {}
local voteRateLimit: any = nil
local handlerConnected = false

local function buildCandidatePayload(ballot: { string })
	local list = {}
	for _, mapName in ballot do
		if mapName == MapConfig.ShuffleId then
			table.insert(list, {
				name = mapName,
				displayName = MapConfig.ShuffleDisplay,
				imageId = "",
				shuffle = true, -- the client draws this one on its authored Shuffle tile
			})
			continue
		end
		local config = MapConfig.Get(mapName)
		table.insert(list, {
			name = mapName,
			displayName = MapConfig.VoteName(mapName),
			imageId = config and config.ImageId or "",
			hard = MapConfig.HasObstacles(mapName), -- the client draws this one in its tile's hard state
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

-- members: this match's roster; candidates: the ballot; duration: vote length (drives OpenVote + syncTo);
-- botCount: AI racers still being rolled, who will arrive by addBots. Declared UP FRONT so a human who
-- votes in the first second can't hurry the ballot shut before they get here.
function VoteSession.new(members: { Player }, candidates: { string }, duration: number, botCount: number?)
	ensureHandler()

	local self = {}
	-- `candidates` stays the real maps (what a shuffle resolves INTO); `ballot` is what can be voted
	-- for, which is those plus Random. Everything that counts, broadcasts or picks walks the ballot.
	local ballot = table.clone(candidates)
	if #candidates > 1 then
		table.insert(ballot, MapConfig.ShuffleId) -- a one-map ballot has nothing to randomise
	end
	local candidateSet: { [string]: boolean } = {}
	for _, name in ballot do
		candidateSet[name] = true
	end
	local payload = buildCandidatePayload(ballot)
	local votes: { [Player]: string } = {}
	-- AI voters, id -> the map they picked, or false while their pick is still pending. Kept apart from
	-- `votes` because that one is keyed by Player and a bot has none: its id is the real account its
	-- name came from (so the tile draws a headshot), or its own negative one when the name is generated.
	local botVotes: { [number]: string | false } = {}
	local pendingBots = botCount or 0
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
		for _, name in ballot do
			t[name] = 0
		end
		for _, name in votes do
			t[name] = (t[name] or 0) + 1
		end
		for _, name in botVotes do
			if name then
				t[name] = (t[name] or 0) + 1
			end
		end
		return t
	end

	-- Who voted for each map (userIds), so the client can show each voter's avatar on their pick.
	-- The client derives the count from the list length too, so VoteUpdated carries this instead of
	-- bare tallies.
	local function votersByMap(): { [string]: { number } }
		local byMap: { [string]: { number } } = {}
		for _, name in ballot do
			byMap[name] = {}
		end
		for p, name in votes do
			if byMap[name] then
				table.insert(byMap[name], p.UserId)
			end
		end
		for uid, name in botVotes do
			if name and byMap[name] then
				table.insert(byMap[name], uid)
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
		if pendingBots > 0 then
			return false -- the field is still being rolled; it has not had its say yet
		end
		for _, name in botVotes do
			if not name then
				return false -- a bot still about to vote; cutting the clock now hides it happening
			end
		end
		return true
	end

	-- Put this match's AI racers on the ballot. Called once the field has been reserved, which is a
	-- moment AFTER the ballot opens — the identity pool is warmed at the same time and a bot with a
	-- generated name is a worse voter than one that waited a second for a real account.
	--
	-- Each picks on its own delay rather than all at once: a block of votes landing on one frame is the
	-- one thing a player would read as the server filling the screen in for them.
	function self.addBots(voters: { { userId: number, name: string? } })
		pendingBots = 0
		if closed then
			return
		end
		local window = math.max(math.min(duration * 0.5, BOT_VOTE_BY.Max) - BOT_VOTE_BY.Min, 0)
		for _, voter in voters do
			local uid = voter.userId
			if botVotes[uid] == nil and #ballot > 0 then
				botVotes[uid] = false
				task.delay(BOT_VOTE_BY.Min + math.random() * window, function()
					if closed or botVotes[uid] ~= false then
						return
					end
					botVotes[uid] = ballot[math.random(1, #ballot)]
					broadcastTallies()
				end)
			end
		end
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

	-- Top candidate; a tie goes to a map a HUMAN voted for, then random; random of all if nobody voted.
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
		-- A BOT NEVER BREAKS A TIE AGAINST A PLAYER. The AI votes so a solo player's ballot reads as a
		-- lobby rather than a form they fill in alone -- it is there to make the field feel populated,
		-- not to outvote the person who is actually here. So a tie drops every map only bots wanted.
		if #top > 1 then
			local humanFor: { [string]: boolean } = {}
			for _, name in votes do
				humanFor[name] = true
			end
			local wanted: { string } = {}
			for _, name in top do
				if humanFor[name] then
					table.insert(wanted, name)
				end
			end
			if #wanted > 0 then
				top = wanted
			end
		end
		local winner = top[math.random(1, #top)]
		-- Random winning is not a map, so it is rolled here rather than announced. The clients are told
		-- the MAP: the winner tile lights on whatever came up, which is the whole point of voting for it.
		if winner == MapConfig.ShuffleId then
			winner = candidates[math.random(1, #candidates)]
		end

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
