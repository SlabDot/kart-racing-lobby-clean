local LuckService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)

-- Game Services
local FriendsTrackerService = require(game.ServerScriptService.Services.PlayerServices.FriendsTrackerService)
local GroupTrackerService = require(game.ServerScriptService.Services.PlayerServices.GroupTrackerService)
local NameTagService = require(game.ServerScriptService.Services.PlayerServices.NameTagService)

-- Bindable Events
local FriendsTrackerUpdated_BindableEvent = game.ServerScriptService.Services.PlayerServices.FriendsTrackerService.FriendsTrackerUpdated
local GroupTrackerUpdated_BindableEvent = game.ServerScriptService.Services.PlayerServices.GroupTrackerService.GroupTrackerUpdated
local NameTagLevelUpdated_BinableEvent = game.ServerScriptService.Services.PlayerServices.NameTagService.NameTagLevelUpdated

-- Constants
local TOTAL_LUCK_STATS_INSTANCE_NAME = "TotalLuck"
local TOTAL_LUCK_FRIEND_STATS_INSTANCE_NAME = "TotalLuck_Friend"
local TOTAL_LUCK_GROUP_STATS_INSTANCE_NAME = "TotalLuck_Group"

local FRIEND_LUCK_BOOST = 0.75
local FRIEND_LUCK_BOOST_CAP = 9999999999   -- NO CAP
local JOINED_GROUP_LUCK_BOOST = 0.75

-- Data
local TotalLuck = {}     -- [Player] = Luck Value

local function PlayerOwnsGamePass(player, gamePassId)
	local success, ownsGamePass = pcall(function()
		return MarketplaceService:UserOwnsGamePassAsync(player.UserId, gamePassId)
	end)

	if not success then
		warn(string.format("[LuckService] Failed to check gamepass %s for %s (%d): %s", tostring(gamePassId), player.Name, player.UserId, tostring(ownsGamePass)))
		return false
	end

	return ownsGamePass
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function GetTotalFriendLuckBoost(player)
	local friendBoost = FriendsTrackerService.GetFriendCount(player) * FRIEND_LUCK_BOOST
	local cappedFriendBoost = math.min(friendBoost, FRIEND_LUCK_BOOST_CAP)

	return cappedFriendBoost
end

local function GetTotalGroupLuckBoost(player)	
	if not GroupTrackerService.IsInGroup(player) then
		return 0
	end

	return JOINED_GROUP_LUCK_BOOST
end

local function GetTotalNameTagLuckBoost(player)
	return NameTagService.GetLuckBoost(player)
end


local function UpdatePlayerStats(player)
	PlayerStatsService.UpdateStats(player, TOTAL_LUCK_STATS_INSTANCE_NAME, LuckService.GetTotalLuck(player))
	PlayerStatsService.UpdateStats(player, TOTAL_LUCK_FRIEND_STATS_INSTANCE_NAME, GetTotalFriendLuckBoost(player))
	PlayerStatsService.UpdateStats(player, TOTAL_LUCK_GROUP_STATS_INSTANCE_NAME, GetTotalGroupLuckBoost(player))
end

local function UpdateTotalLuck(player)
	TotalLuck[player] = 0

	-- Luck Boost From Friends
	TotalLuck[player] += GetTotalFriendLuckBoost(player)

	-- Luck Boost From Joining Group
	TotalLuck[player] += GetTotalGroupLuckBoost(player)

	-- Luck Boost From Name Tag
	TotalLuck[player] += GetTotalNameTagLuckBoost(player)

	UpdatePlayerStats(player)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoving FUNCTIONS

function LuckService.OnPlayerAdded(player)

	-- Create Data Instance
	PlayerStatsService.CreateStats(player, "NumberValue", TOTAL_LUCK_STATS_INSTANCE_NAME, 0)
	PlayerStatsService.CreateStats(player, "NumberValue", TOTAL_LUCK_FRIEND_STATS_INSTANCE_NAME, 0)
	PlayerStatsService.CreateStats(player, "NumberValue", TOTAL_LUCK_GROUP_STATS_INSTANCE_NAME, 0)

	-- Initialize Data
	UpdateTotalLuck(player)
end

function LuckService.OnPlayerRemoving(player)
	TotalLuck[player] = nil
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

function LuckService.GetTotalLuck(player)
	local luc = TotalLuck[player] or 0

	if PlayerOwnsGamePass(player, game.ReplicatedStorage.IDs.x2Luck.Value) then
		luc *= 2
	end

	if workspace.Configuration.x10Luck.Value then
		luc *= 10
	end

	return luc
end

function LuckService.GetTotalLuck_UserId(player_UserId)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return 0 end

	local luc = TotalLuck[player] or 0

	if PlayerOwnsGamePass(player, game.ReplicatedStorage.IDs.x2Luck.Value) then
		luc *= 2
	end

	if workspace.Configuration.x10Luck.Value then
		luc *= 10
	end

	return luc
end

--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function LuckService.Initalize()

	-- Connect To Friends Tracker Updated Bindable Event
	FriendsTrackerUpdated_BindableEvent.Event:Connect(function(player, newFriendCount, otherPlayer)
		UpdateTotalLuck(player)
	end)

	-- Connect To Group Tracker Updated Bindable Event
	GroupTrackerUpdated_BindableEvent.Event:Connect(function(player, isNowInGroup)
		UpdateTotalLuck(player)
	end)

	-- Connect to Name Tag Level Update Bindable Event
	NameTagLevelUpdated_BinableEvent.Event:Connect(function(player, newLevel)
		UpdateTotalLuck(player)
	end)
end
--------------------------------------------------------------------------------------------------------------

return LuckService
