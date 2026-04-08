local LeaderStatsService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Constants
local LEADERSTATS_FOLDER_NAME = "leaderstats"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

local function CreateLeaderStats(player)
	local leaderstats = Instance.new("Folder")
	leaderstats.Name = LEADERSTATS_FOLDER_NAME
	leaderstats.Parent = player
end

function LeaderStatsService.OnPlayerAdded(player)
	CreateLeaderStats(player)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

function LeaderStatsService.CreateStats(player, valueType, statsName, statsValue)
	local leaderstats = player:FindFirstChild(LEADERSTATS_FOLDER_NAME)
	
	local newStats = Instance.new(valueType)
	newStats.Name = statsName
	newStats.Value = statsValue
	newStats.Parent = leaderstats
end

function LeaderStatsService.UpdateStats(player, statsName, newValue)
	local leaderstats = player:FindFirstChild(LEADERSTATS_FOLDER_NAME)
	
	local targetStats = leaderstats:FindFirstChild(statsName)
	targetStats.Value = newValue
end
--------------------------------------------------------------------------------------------------------------

return LeaderStatsService
