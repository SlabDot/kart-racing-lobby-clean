--@title: VotingService
--@author: Catalinz9
--@date: 04/23/26
--[[@description:
	Map voting over a fixed candidate list. Every player gets one transferable vote
	(re-clicking moves it). Close returns the top candidate, breaking ties randomly;
	a no-vote close picks a random candidate. Candidate selection lives in
	RoundService.

	Remotes:
		OpenVote (S->C)      { candidates: { { name, displayName, imageId } }, duration: number }
		VoteUpdated (S->C)   tallies: { [mapName] = count }
		VoteResolved (S->C)  winner: string
		CastVote (C->S)      mapName: string

	API:
		VotingService:OpenVote(candidates: { string }, duration: number)
		VotingService:Close(): (winner, tallies)
		VotingService:IsOpen(): boolean
		VotingService:GetCandidates(): { string }
		VotingService:GetVotes(): { [string]: number }
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local MapConfig = require(Config.MapConfig)

local CAST_VOTE_RATE = 4

local VotingService = {}

local isOpen = false
local candidates: { string } = {}
local candidateSet: { [string]: boolean } = {}
local playerVotes: { [Player]: string } = {}
local voteEndsAt = 0
local voteRateLimit

local function buildTallies(): { [string]: number }
	local tallies = {}
	for _, mapName in candidates do
		tallies[mapName] = 0
	end
	for _, mapName in playerVotes do
		tallies[mapName] = (tallies[mapName] or 0) + 1
	end
	return tallies
end

-- Who voted for each map (userIds) — the VoteUpdated payload, so the client can show each voter's
-- avatar on their pick (count is derived from the list length client-side). buildTallies stays for
-- Close()'s winner tie-break.
local function votersByMap(): { [string]: { number } }
	local byMap: { [string]: { number } } = {}
	for _, mapName in candidates do
		byMap[mapName] = {}
	end
	for player, mapName in playerVotes do
		if byMap[mapName] then
			table.insert(byMap[mapName], player.UserId)
		end
	end
	return byMap
end

local function broadcastTallies()
	Network:FireAllClients("VoteUpdated", votersByMap())
end

local function buildCandidatePayload()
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

function VotingService:Init()
	Network.getRemoteEvent("OpenVote")
	Network.getRemoteEvent("VoteUpdated")
	Network.getRemoteEvent("VoteResolved")
	Network.getRemoteEvent("CastVote")

	voteRateLimit = RateLimit.New(CAST_VOTE_RATE)
end

function VotingService:Start()
	Network.OnServerEvent("CastVote"):Connect(function(player, mapName)
		if typeof(mapName) ~= "string" then
			return
		end
		if not voteRateLimit:CheckRate(player) then
			return
		end
		if not isOpen or not candidateSet[mapName] then
			return
		end
		if playerVotes[player] == mapName then
			return
		end

		playerVotes[player] = mapName
		broadcastTallies()
	end)

	Players.PlayerRemoving:Connect(function(player)
		if playerVotes[player] then
			playerVotes[player] = nil
			if isOpen then
				broadcastTallies()
			end
		end
	end)
end

function VotingService:OpenVote(candidateMaps: { string }, duration: number)
	candidates = table.clone(candidateMaps)
	candidateSet = {}
	for _, name in candidates do
		candidateSet[name] = true
	end
	playerVotes = {}
	isOpen = true
	voteEndsAt = os.clock() + duration

	Network:FireAllClients("OpenVote", {
		candidates = buildCandidatePayload(),
		duration = duration,
	})
	broadcastTallies()
end

-- Replay the open ballot to ONE player (late join mid-vote). Remaining duration
-- so their vote timer lines up with everyone else's.
function VotingService:SyncTo(player: Player)
	if not isOpen then
		return
	end
	Network:FireClient("OpenVote", player, {
		candidates = buildCandidatePayload(),
		duration = math.max(0, voteEndsAt - os.clock()),
	})
	Network:FireClient("VoteUpdated", player, buildTallies())
end

function VotingService:Close(): (string?, { [string]: number })
	if not isOpen then
		return nil, {}
	end
	isOpen = false

	local tallies = buildTallies()

	local maxVotes = 0
	for _, count in tallies do
		if count > maxVotes then
			maxVotes = count
		end
	end

	local top: { string } = {}
	if maxVotes == 0 then
		top = table.clone(candidates)
	else
		for mapName, count in tallies do
			if count == maxVotes then
				table.insert(top, mapName)
			end
		end
	end

	local winner = top[math.random(1, #top)]
	Network:FireAllClients("VoteResolved", winner)
	return winner, tallies
end

function VotingService:IsOpen(): boolean
	return isOpen
end

function VotingService:GetCandidates(): { string }
	return table.clone(candidates)
end

function VotingService:GetVotes(): { [string]: number }
	return buildTallies()
end

return VotingService
