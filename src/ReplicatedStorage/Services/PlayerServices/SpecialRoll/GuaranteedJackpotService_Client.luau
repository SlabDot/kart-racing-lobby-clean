local module = {}

--------------------------------------------------------------------------------------------------------------
-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local GUARANTEED_JACKPOT_STATS_INSTANCE_NAME = "GuaranteedJackpots"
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

function module.GetStatsInstance_GuaranteedJackpots(player)
	return GetStatsInstance(player, GUARANTEED_JACKPOT_STATS_INSTANCE_NAME)
end
--------------------------------------------------------------------------------------------------------------


return module
