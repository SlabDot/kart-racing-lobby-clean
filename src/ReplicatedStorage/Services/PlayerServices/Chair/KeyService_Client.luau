local module = {}

--------------------------------------------------------------------------------------------------------------
-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local KEYS_STATS_INSTANCE_NAME = "Keys"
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

function module.GetStatsInstance_Keys(player)
	return GetStatsInstance(player, KEYS_STATS_INSTANCE_NAME)
end

function module.Get_Keys(player)
	local statsInstance = module.GetStatsInstance_Keys(player)
	if not statsInstance then return 0 end                      -- No statsInstance
	
	local keysValue = tonumber(statsInstance.Value)
	return keysValue or 0
end
--------------------------------------------------------------------------------------------------------------


return module
