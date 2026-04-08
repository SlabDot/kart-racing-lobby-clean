local LuckService_Client = {}

--------------------------------------------------------------------------------------------------------------
-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local TOTAL_LUCK_STATS_INSTANCE_NAME = "TotalLuck"
local TOTAL_LUCK_FRIEND_STATS_INSTANCE_NAME = "TotalLuck_Friend"
local TOTAL_LUCK_GROUP_STATS_INSTANCE_NAME = "TotalLuck_Group"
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

function LuckService_Client.GetStatsInstance_TotalLuck(player)
	return GetStatsInstance(player, TOTAL_LUCK_STATS_INSTANCE_NAME)
end

function LuckService_Client.GetStatsInstance_TotalLuck_Friend(player)
	return GetStatsInstance(player, TOTAL_LUCK_FRIEND_STATS_INSTANCE_NAME)
end

function LuckService_Client.GetStatsInstance_TotalLuck_Group(player)
	return GetStatsInstance(player, TOTAL_LUCK_GROUP_STATS_INSTANCE_NAME)
end
--------------------------------------------------------------------------------------------------------------


return LuckService_Client
