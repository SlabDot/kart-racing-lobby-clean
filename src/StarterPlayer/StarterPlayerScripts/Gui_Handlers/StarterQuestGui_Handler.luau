local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer

-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)

-- Game Services
local StarterQuestService_Client = require(game.ReplicatedStorage.Services.PlayerServices.StarterQuestService_Client)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- UI References
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
local StarterQuestGui = PlayerGui:WaitForChild("StarterQuestGui")

-- Specific UI References
local SplitQuest = StarterQuestGui:WaitForChild("Frame"):WaitForChild("Quests"):WaitForChild("SplitQuest")
local StealQuest = StarterQuestGui:WaitForChild("Frame"):WaitForChild("Quests"):WaitForChild("StealQuest")
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
function module:Initialize()
	local Started_StatsInstance = StarterQuestService_Client.GetStatsInstance_Started(LocalPlayer)
	if not Started_StatsInstance then return end
	
	local Steal_StatsInstance = StarterQuestService_Client.GetStatsInstance_Steal(LocalPlayer)
	if not Steal_StatsInstance then return end
	
	local Split_StatsInstance = StarterQuestService_Client.GetStatsInstance_Split(LocalPlayer)
	if not Split_StatsInstance then return end
	
	-- Already completed quests
	if Steal_StatsInstance.Value and Split_StatsInstance.Value then
		StarterQuestGui.Enabled = false
		return 
	end
	
	StarterQuestGui.Enabled = true
	
	local function UpdateSplitQuest()
		if not Split_StatsInstance.Value then return end

		SplitQuest.Completion.Text = "1/1"
		SplitQuest.Reward.Text = "Recieved"
		SplitQuest.BackgroundColor3 = Color3.fromRGB(0, 255, 0)

		if Steal_StatsInstance.Value then
			task.wait(1.5)
			StarterQuestGui.Enabled = false
		end
	end
	
	local function UpdateStealQuest()
		if not Steal_StatsInstance.Value then return end

		StealQuest.Completion.Text = "1/1"
		StealQuest.Reward.Text = "Recieved"
		StealQuest.BackgroundColor3 = Color3.fromRGB(0, 255, 0)

		if Split_StatsInstance.Value then
			task.wait(1.5)
			StarterQuestGui.Enabled = false
		end
	end
	
	UpdateSplitQuest()
	Split_StatsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateSplitQuest()
	end)
	
	UpdateStealQuest()
	Steal_StatsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateStealQuest()
	end)
	
	
end
--------------------------------------------------------------------------------------------------------------

return module
