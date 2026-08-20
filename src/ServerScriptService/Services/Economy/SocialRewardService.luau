--!strict
--@title: SocialRewardService
--[[@description:
	The lobby TV's one-time reward for joining the group. Three presses, decided here and nowhere else:
	the first one that finds a non-member sends them to the group page, the first one from a member asks
	whether they really liked the game, and the one after that pays.

	The like step is a PROMPT, not a check. Roblox exposes no way to read whether a player liked or
	favourited a place, so a server that insisted on it would be refusing everyone forever; asking once
	and recording that it was asked is the honest version of that beat. Group membership IS verifiable
	(Player:IsInGroup) and is verified on every press -- leaving the group between presses stops the
	payout.
]]

local GroupService = game:GetService("GroupService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local Config = require(ReplicatedStorage.Config.SocialRewardConfig)
local Network = require(ReplicatedStorage.Scripts.Network)
local Import = require(script:FindFirstAncestor("Services").Import)

local SocialRewardService = {}

local SKU = "social:group"

local lastAttempt: { [number]: number } = {}
local lastLookup: { [number]: number } = {}

-- Spacing on the web lookup below, not on the press.
local LOOKUP_SECONDS = 2

export type Result = {
	ok: boolean,
	state: string,
	reason: string,
	volts: number?,
	given: number?,
}

-- IsInGroup yields on a cache miss and can throw when the group service is unreachable. A failure is
-- read as "not a member": the reward is a giveaway, and the recoverable answer is the one that leaves
-- the player able to press again.
local function inGroup(player: Player): boolean
	if Config.GroupId <= 0 then
		return false
	end
	local ok, member = pcall(function()
		return player:IsInGroup(Config.GroupId)
	end)
	return ok and member == true
end

-- IsInGroup is answered from a per-server cache that outlives a join by up to a minute, and that
-- minute is exactly when the client presses again after the join sheet. GetGroupsAsync goes to the
-- web, so it is the only one that can see a membership made seconds ago; it costs an HTTP round trip,
-- so it runs only once the cheap check has already said no.
local function joinedSince(player: Player): boolean
	local now = os.clock()
	if now - (lastLookup[player.UserId] or -math.huge) < LOOKUP_SECONDS then
		return false
	end
	lastLookup[player.UserId] = now

	local ok, groups = pcall(function()
		return GroupService:GetGroupsAsync(player.UserId)
	end)
	if not ok or type(groups) ~= "table" then
		return false
	end
	for _, group in groups do
		if group.Id == Config.GroupId then
			return true
		end
	end
	return false
end

function SocialRewardService.claim(player: Player): Result
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return { ok = false, state = Config.State.Error, reason = "Your data is still loading." }
	end

	-- Ahead of the rate limit, which costs nothing to skip here (a table read, no group call): a press
	-- inside the window is the same player's second click, and answering it with an error stacks a
	-- "couldn't claim" card under the "already claimed" one that press had just earned.
	if DataService:Get(player, Config.ClaimedField) == true then
		return { ok = false, state = Config.State.Claimed, reason = "You have already claimed this." }
	end

	local now = os.clock()
	if now - (lastAttempt[player.UserId] or -math.huge) < Config.RateSeconds then
		return { ok = false, state = Config.State.Error, reason = "Slow down a second." }
	end
	lastAttempt[player.UserId] = now

	if not inGroup(player) and not joinedSince(player) then
		return { ok = false, state = Config.State.Group, reason = "Join the group, then press Claim again." }
	end

	if DataService:Get(player, Config.LikeAskedField) ~= true then
		DataService:Set(player, Config.LikeAskedField, true)
		return { ok = false, state = Config.State.Like, reason = "Are you sure you liked the game?" }
	end

	-- Marked BEFORE the grant: Grants.apply yields on the inventory write, and a second press inside
	-- that window would pass every check above and pay twice.
	DataService:Set(player, Config.ClaimedField, true)

	local Grants = Import("Grants")
	local report = Grants.apply(player, Config.Grant, SKU, AnalyticsConfig.Transaction.SocialReward)
	local given = #report.given
	if report.volts <= 0 and given == 0 then
		DataService:Set(player, Config.ClaimedField, false)
		return { ok = false, state = Config.State.Error, reason = "Nothing could be given to you." }
	end

	return { ok = true, state = "", reason = "Reward claimed", volts = report.volts, given = given }
end

function SocialRewardService:Init()
	Network.getRemoteFunction(Config.Remote)
end

function SocialRewardService:Start()
	if not RunService:IsServer() then
		return
	end
	if Config.GroupId <= 0 then
		warn("[SocialRewardService] SocialRewardConfig.GroupId is unset; the TV reward can never be claimed")
	end

	-- The client sends nothing but the press; claim() makes every decision including the rate limit.
	Network.getRemoteFunction(Config.Remote).OnServerInvoke = function(player: Player)
		return SocialRewardService.claim(player)
	end

	Players.PlayerRemoving:Connect(function(player)
		lastAttempt[player.UserId] = nil
		lastLookup[player.UserId] = nil
	end)
end

return SocialRewardService
