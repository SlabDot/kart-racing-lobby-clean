local module = {}

--------------------------------------------------------------------------------------------------------------
-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local SUPER_ROLLS_STATS_INSTANCE_NAME = "SuperRolls"
local BOUGHT_SUPER_ROLL_BEFORE_STATS_INSTANCE_NAME = "BoughtSuperRollBefore"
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

function module.GetStatsInstance_SuperRolls(player)
	return GetStatsInstance(player, SUPER_ROLLS_STATS_INSTANCE_NAME)
end

function module.GetStatsInstance_BoughtSuperRollBefore(player)
	return GetStatsInstance(player, BOUGHT_SUPER_ROLL_BEFORE_STATS_INSTANCE_NAME)
end

function module.BoughtSuperRollBefore(player)
	local statsInstance = module.GetStatsInstance_BoughtSuperRollBefore(player)
	if not statsInstance then return false end
	return statsInstance.Value
end
--------------------------------------------------------------------------------------------------------------


return module
