local GoldGameTable_Wall_Handler = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")

-- Constants
local GOLD_GAME_TABLE_WALL_TAG = "GoldGameTable_Wall"
local WINS_INSTANT_NAME = "Wins"
local WINS_REQUIREMENT = 10
--------------------------------------------------------------------------------------------------------------

local function UpdateWall(wallModel, WinsStatsInstance)
	local RequirementsTextLabel = wallModel.SurfaceGui.Frame.RequirementsTextLabel
	local LockImageLabel = wallModel.SurfaceGui.Frame.LockImageLabel
	local TitleTextLabel = wallModel.SurfaceGui.Frame.TitleTextLabel
	
	if WinsStatsInstance.Value >= WINS_REQUIREMENT then
		wallModel.CanCollide = false
		RequirementsTextLabel.Visible = false
		LockImageLabel.Visible = false
		TitleTextLabel.Visible = false
		
	else
		wallModel.CanCollide = true	
		RequirementsTextLabel.Visible = true
		RequirementsTextLabel.Text = WinsStatsInstance.Value .. "/10 Wins To Enter"
		LockImageLabel.Visible = true
		TitleTextLabel.Visible = true
	end
end

local function SetUpWall(wallModel)
	local localPlayer = Players.LocalPlayer
	if not localPlayer then return end
	
	-- leaderstats
	local leaderstats = localPlayer:WaitForChild("leaderstats")
	if not leaderstats then 
		warn("[GoldGameTable_Wall_Handler] player did not have leaderstats")
		return 
	end
	
	local WinsStatsInstance = leaderstats:WaitForChild(WINS_INSTANT_NAME)
	if not WinsStatsInstance then return end
	
	UpdateWall(wallModel, WinsStatsInstance)
	
	WinsStatsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateWall(wallModel, WinsStatsInstance)
	end)
end

function GoldGameTable_Wall_Handler.Initialize()
	
	CollectionService:GetInstanceAddedSignal(GOLD_GAME_TABLE_WALL_TAG):Connect(function(instance)
		if not instance:IsA("BasePart") then return end
		SetUpWall(instance)
	end)
	
	for _, wall in CollectionService:GetTagged(GOLD_GAME_TABLE_WALL_TAG) do
		if not wall:IsA("BasePart") then continue end
		SetUpWall(wall)
	end
end

return GoldGameTable_Wall_Handler
