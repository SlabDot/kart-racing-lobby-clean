local module = {}

--------------------------------------------------------------------------------------------------------------
-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local STARTED_INSTANCE_NAME = "StarterQuests_Started"
local STEAL_INSTANCE_NAME = "StarterQuest_Steal_Completed"
local SPLIT_INSTANCE_NAME = "StarterQuest_Split_Completed"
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

function module.GetStatsInstance_Started(player)
	return GetStatsInstance(player, STARTED_INSTANCE_NAME)
end

function module.GetStatsInstance_Steal(player)
	return GetStatsInstance(player, STEAL_INSTANCE_NAME)
end

function module.GetStatsInstance_Split(player)
	return GetStatsInstance(player, SPLIT_INSTANCE_NAME)
end
--------------------------------------------------------------------------------------------------------------


return module
