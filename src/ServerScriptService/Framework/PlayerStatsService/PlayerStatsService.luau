local PlayerStatsService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

local function CreatePlayerStats(player)
	local playerstats = Instance.new("Folder")
	playerstats.Name = PLAYERSTATS_FOLDER_NAME
	playerstats.Parent = player
end

function PlayerStatsService.OnPlayerAdded(player)
	CreatePlayerStats(player)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Traverses or creates nested folders starting from root
local function GetOrCreateNestedFolder(root: Instance, path: string): Instance
	local current = root
	for folderName in string.gmatch(path, "[^/]+") do
		local nextFolder = current:FindFirstChild(folderName)
		if not nextFolder or not nextFolder:IsA("Folder") then
			nextFolder = Instance.new("Folder")
			nextFolder.Name = folderName
			nextFolder.Parent = current
		end
		current = nextFolder
	end
	return current
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

function PlayerStatsService.CreateStats(player, valueType, statsName, statsValue, folderPath: string?)
	
	-- Find PlayerStats Folder
	local playerstats = player:FindFirstChild(PLAYERSTATS_FOLDER_NAME)
	if not playerstats then return end 
	
	-- Traverse Folder Path
	local parentFolder = playerstats
	if folderPath then
		parentFolder = GetOrCreateNestedFolder(playerstats, folderPath)
	end

	-- Create Stats
	local newStats = Instance.new(valueType)
	newStats.Name = statsName
	newStats.Value = statsValue
	newStats.Parent = parentFolder
end

function PlayerStatsService.UpdateStats(player, statsName, newValue, folderPath: string?)
	
	-- Find PlayerStats Folder
	local playerstats = player:FindFirstChild(PLAYERSTATS_FOLDER_NAME)
	if not playerstats then return end

	-- Traverse Folder Path
	local parentFolder = playerstats
	if folderPath then
		parentFolder = GetOrCreateNestedFolder(playerstats, folderPath)
	end

	-- Update Stats
	local targetStats = parentFolder:FindFirstChild(statsName)
	if targetStats and targetStats:IsA("ValueBase") then
		targetStats.Value = newValue
		
		--warn(targetStats,newValue)
	end
end
--------------------------------------------------------------------------------------------------------------

return PlayerStatsService
