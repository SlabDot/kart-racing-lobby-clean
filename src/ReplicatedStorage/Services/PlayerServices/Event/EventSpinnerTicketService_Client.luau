local module = {}

--------------------------------------------------------------------------------------------------------------
-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local EVENT_SPINNER_TICKETS_STATS_INSTANCE_NAME = "EventSpinnerTickets"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function GetStatsInstance(player, StatsInstanceName)
	if not player then return end                                -- No player

	local playerstats = player:WaitForChild(PLAYERSTATS_FOLDER_NAME)
	if not playerstats then return end                           -- No playerstats

	local statsInstance = playerstats:WaitForChild(StatsInstanceName)
	return statsInstance 
end

function module.GetStatsInstance_EventSpinnerTickets(player)
	return GetStatsInstance(player, EVENT_SPINNER_TICKETS_STATS_INSTANCE_NAME)
end

function module.Get_EventSpinnerTickets(player)
	local statsInstance = module.GetStatsInstance_EventSpinnerTickets(player)
	if not statsInstance then return 0 end
	return statsInstance.Value
end

--------------------------------------------------------------------------------------------------------------


return module