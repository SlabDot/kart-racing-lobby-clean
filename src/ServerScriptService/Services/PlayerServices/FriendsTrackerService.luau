local FriendsTrackerService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)

-- Bindable Event
local FriendsTrackerUpdated_BindableEvent = script.FriendsTrackerUpdated

-- Constants
local STATS_INSTANCE_NAME = "FriendCount"
local FRIENDSHIP_POLLING_INTERVAL = 5

-- Variables
local Data = {}  -- [player] = {Count = number, Friends = {[otherPlayer] = true}}
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function UpdatePlayerStats(player)
	PlayerStatsService.UpdateStats(player, STATS_INSTANCE_NAME, FriendsTrackerService.GetFriendCount(player))
end

local function IsMutualFriendAsync(p1, p2)
	local success, isMutualFriends = pcall(function()
		return p1:IsFriendsWithAsync(p2.UserId)
	end)

	return success and isMutualFriends
end

local function FireBindableEvent_FriendsTrackerUpdated(player, newFriendCount, otherPlayer)
	FriendsTrackerUpdated_BindableEvent:Fire(player, newFriendCount, otherPlayer)
	UpdatePlayerStats(player)
end

local function UpdateIndividualFriendData(player, checkPlayer, isMutualFriends)

    -- Data Exists
	if not Data[player] or not Data[checkPlayer] then
		return
	end

	-- Already friends
	if isMutualFriends == true and Data[player].Friends[checkPlayer] == true then
		return
	end

	-- Already not friends
	if isMutualFriends == false and Data[player].Friends[checkPlayer] == nil then
		return
	end
	
	-- Became Friends
	if Data[player].Friends[checkPlayer] == nil then
		
		-- Initialization at the start of the game
		-- No decrement for non friends
		Data[player].Count += 1
		Data[player].Friends[checkPlayer] = true
		
	-- Unfriended	
	else
		
		-- Friend data changed mid game
		-- Increment for friends added and decrement for unfriended
		Data[player].Count -= 1
		Data[player].Friends[checkPlayer] = nil
	end

	-- Fire Event
	FireBindableEvent_FriendsTrackerUpdated(player, Data[player].Count, checkPlayer)
end

local function UpdateMutualFriendship(player1, player2)
	
	-- Sanity Checks
	if not player1 then return end
	if not player2 then return end
	if not player1:IsDescendantOf(game) then return end
	if not player2:IsDescendantOf(game) then return end
	if player1 == player2 then return end
	
	task.spawn(function()
		local isMutualFriends = IsMutualFriendAsync(player1, player2)
		UpdateIndividualFriendData(player1, player2, isMutualFriends)
		UpdateIndividualFriendData(player2, player1, isMutualFriends)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoving FUNCTIONS

function FriendsTrackerService.OnPlayerAdded(player)
	
	-- Create Playerstats Instance
	PlayerStatsService.CreateStats(player, "IntValue", STATS_INSTANCE_NAME, 0)	
	
	-- Initalize Data
	Data[player] = { Count = 0, Friends = {} }
	
	-- Check Friends
	for otherPlayer, otherData in pairs(Data) do
		if otherPlayer == player then continue end
		
		UpdateMutualFriendship(player, otherPlayer)
	end
end

function FriendsTrackerService.OnPlayerRemoving(player)
	
	if not Data[player] then return end
	
	-- Clean Up Mutual Links
	for otherPlayer, _ in pairs(Data[player].Friends) do
		
		local otherData = Data[otherPlayer]
		if not otherData then continue end
		
		otherData.Count = math.max(0, otherData.Count - 1)
		otherData.Friends[player] = nil
		FireBindableEvent_FriendsTrackerUpdated(otherPlayer, Data[otherPlayer].Count, player)
	end
	
	Data[player] = nil
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------

-- Get the number of friends a player has
function FriendsTrackerService.GetFriendCount(player)
	if not Data[player] then return 0 end
	if not Data[player].Count then return 0 end
	return Data[player].Count
end

-- Return a mutable table of all the player's friends
function FriendsTrackerService.GetFriends(player)
	if not Data[player] then return {} end
	
	local list = {}
	for friend in pairs(Data[player].Friends) do
		table.insert(list, friend)
	end
	
	return list
end

-- Checks if player1 and player2 are friends using the internal Data table
function FriendsTrackerService.AreFriends(player1, player2)
	-- Ensure data exists for player1
	if not Data[player1] or not Data[player1].Friends then 
		return false 
	end

	-- We index the dictionary directly. If player2 exists in the table, it returns true.
	-- We use player2 (the instance) or player2.UserId depending on how you stored the keys.
	return Data[player1].Friends[player2] ~= nil
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Polling Friendship Updates

local function GetTrackedPlayers()
	local list = {}
	for player in pairs(Data) do
		table.insert(list, player)
	end
	return list
end

local function StartFriendshipPolling()
	task.spawn(function()
		while true do
			local trackedPlayers = GetTrackedPlayers()

			for i = 1, #trackedPlayers do
				local playerA = trackedPlayers[i]

				for j = i + 1, #trackedPlayers do
					local playerB = trackedPlayers[j]

					UpdateMutualFriendship(playerA, playerB)
				end
			end

			task.wait(FRIENDSHIP_POLLING_INTERVAL)
		end
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function FriendsTrackerService.Initialize()
	StartFriendshipPolling()
end
--------------------------------------------------------------------------------------------------------------


return FriendsTrackerService
