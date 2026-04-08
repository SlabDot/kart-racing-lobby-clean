local module = {}

--------------------------------------------------------------------------------------------------------------
-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local STATS_INSTANCES_FOLDER_NAME = "DailyQuest"
local LAST_RESET_SIN = "LastReset"
local FRIEND_DUELS_SIN = "FriendDuels"
local PLAY_TIME_START_SIN = "PlayTimeStart"
local MATCHES_PLAYED_SIN = "MatchesPlayed"
local RECEIVED_REWARD_SIN = "ReceivedReward"
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

local function GetStatsInstance(player, StatsInstanceName)
	if not player then return end                                -- No player

	local playerstats = player:WaitForChild(PLAYERSTATS_FOLDER_NAME)
	if not playerstats then return end                           -- No playerstats

	local Folder = playerstats:WaitForChild(STATS_INSTANCES_FOLDER_NAME)
	if not Folder then return end                                -- No Folder

	local statsInstance = Folder:WaitForChild(StatsInstanceName)
	return statsInstance 
end

function module.GetStatsInstance_LastReset(player)
	return GetStatsInstance(player, LAST_RESET_SIN)
end

function module.GetStatsInstance_FriendDuels(player)
	return GetStatsInstance(player, FRIEND_DUELS_SIN)
end

function module.GetStatsInstance_PlayTimeStart(player)
	return GetStatsInstance(player, PLAY_TIME_START_SIN)
end

function module.GetStatsInstance_MatchesPlayed(player)
	return GetStatsInstance(player, MATCHES_PLAYED_SIN)
end

function module.GetStatsInstance_ReceivedReward(player)
	return GetStatsInstance(player, RECEIVED_REWARD_SIN)
end

function module.Get_ReceivedReward(player)
	local statsInstance = module.GetStatsInstance_ReceivedReward(player)
	if not statsInstance then return end
	return statsInstance.Value
end
--------------------------------------------------------------------------------------------------------------


return module
