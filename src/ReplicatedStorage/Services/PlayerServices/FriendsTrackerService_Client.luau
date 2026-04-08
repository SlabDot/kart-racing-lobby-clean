local FriendsTrackerService_Client = {}

--------------------------------------------------------------------------------------------------------------
-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local STATS_INSTANCE_NAME = "FriendCount"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS
local function GetStatsInstance(player, StatsInstanceName)
	if not player then return end                                -- No player

	local playerstats = player:WaitForChild(PLAYERSTATS_FOLDER_NAME)
	if not playerstats then return end                           -- No playerstats

	local statsInstance = playerstats:WaitForChild(StatsInstanceName)
	return statsInstance 
end

function FriendsTrackerService_Client.GetStatsInstance_FriendCount(player)
	return GetStatsInstance(player, STATS_INSTANCE_NAME)
end
--------------------------------------------------------------------------------------------------------------


return FriendsTrackerService_Client
