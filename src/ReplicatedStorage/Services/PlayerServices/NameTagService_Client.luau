local module = {}

--------------------------------------------------------------------------------------------------------------
-- Configs
local NameTagConfig = require(game.ReplicatedStorage.Services.Configs.NameTagConfig)

-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local LEVEL_STATS_INSTANCE_NAME = "NameTag_Level"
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

function module.GetStatsInstance_Level(player)
	return GetStatsInstance(player, LEVEL_STATS_INSTANCE_NAME)
end

function module.GetLevel(player)
	local statsInstance = module.GetStatsInstance_Level(player)
	if not statsInstance then return end
	return statsInstance.Value
end

function module.GetCurrentNameTagConfig(player)
	local statsInstance = module.GetStatsInstance_Level(player)
	if not statsInstance then return end
	return NameTagConfig[statsInstance.Value]
end

function module.ReachedMaxLevel(player)
	local statsInstance = module.GetStatsInstance_Level(player)
	if not statsInstance then return true end
	return statsInstance.Value >= #NameTagConfig
end

function module.GetNextNameTagConfig(player)
	local statsInstance = module.GetStatsInstance_Level(player)
	if not statsInstance then return end
	if module.ReachedMaxLevel(player) then return end
	return NameTagConfig[statsInstance.Value + 1]
end
--------------------------------------------------------------------------------------------------------------


return module
