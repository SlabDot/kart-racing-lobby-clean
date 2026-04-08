local module = {}

--------------------------------------------------------------------------------------------------------------
-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local HAS_PLAYED_AT_GOLD_TABLE_STATS_INSTANCE_NAME = "HasPlayedAtGoldTable"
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

function module.GetStatsInstance_HasPlayedAtGoldTable(player)
	return GetStatsInstance(player, HAS_PLAYED_AT_GOLD_TABLE_STATS_INSTANCE_NAME)
end

function module.Get_HasPlayedAtGoldTable(player)
	local statsInstance = module.GetStatsInstance_HasPlayedAtGoldTable(player)
	if not statsInstance then return end
	return statsInstance.Value
end
--------------------------------------------------------------------------------------------------------------


return module
