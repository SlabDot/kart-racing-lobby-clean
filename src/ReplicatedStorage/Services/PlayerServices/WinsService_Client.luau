local module = {}

--------------------------------------------------------------------------------------------------------------
-- Constants
local LEADERSTATS_FOLDER_NAME = "leaderstats"
local WINS_STATS_INSTANCE_NAME = "Wins"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

local function GetStatsInstance(player, StatsInstanceName)
	if not player then return end                                -- No player

	local playerstats = player:WaitForChild(LEADERSTATS_FOLDER_NAME)
	if not playerstats then return end                           -- No playerstats

	local statsInstance = playerstats:WaitForChild(StatsInstanceName)
	return statsInstance 
end

function module.GetStatsInstance_Wins(player)
	return GetStatsInstance(player, WINS_STATS_INSTANCE_NAME)
end

function module.GetWins(player)
	local statsInstance = module.GetStatsInstance_Wins(player)
	if not statsInstance then return 0 end
	return statsInstance.Value
end
--------------------------------------------------------------------------------------------------------------

return module
