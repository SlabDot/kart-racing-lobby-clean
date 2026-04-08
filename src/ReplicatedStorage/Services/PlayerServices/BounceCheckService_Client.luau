local module = {}

--------------------------------------------------------------------------------------------------------------
-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local STATS_INSTANCE_NAME = "RecievedBounceCheckReward"
local SAVED_DATA_PATH = "RecievedBounceCheckReward"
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

function module.GetStatsInstance_RecievedBounceCheckReward(player)
	return GetStatsInstance(player, STATS_INSTANCE_NAME)
end

function module.RecievedBounceCheckReward(player)
	local statsInstance = module.GetStatsInstance_RecievedBounceCheckReward(player)
	if not statsInstance then return false end
	return statsInstance.Value
end
--------------------------------------------------------------------------------------------------------------


return module
