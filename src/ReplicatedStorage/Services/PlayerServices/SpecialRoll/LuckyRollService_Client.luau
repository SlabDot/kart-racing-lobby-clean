local module = {}

--------------------------------------------------------------------------------------------------------------
-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local LUCKY_ROLLS_STATS_INSTANCE_NAME = "LuckyRolls"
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

function module.GetStatsInstance_LuckyRolls(player)
	return GetStatsInstance(player, LUCKY_ROLLS_STATS_INSTANCE_NAME)
end
--------------------------------------------------------------------------------------------------------------


return module
