--@title: VotingService
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Map voting. Opens a vote with a fixed list of candidate maps;
	every player gets one transferable vote. Clicking a different
	map transfers the vote instead of duplicating it. Closing the
	vote returns the candidate with the most votes; ties are broken
	randomly between the top ranks, and if nobody voted the winner
	is a random candidate.

	Candidate selection happens up in RoundService; this service
	only handles the vote itself.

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

local Shared = ReplicatedStorage.Shared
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

local function broadcastTallies()
	Network:FireAllClients("VoteUpdated", buildTallies())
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

	Network:FireAllClients("OpenVote", {
		candidates = buildCandidatePayload(),
		duration = duration,
	})
	broadcastTallies()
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
