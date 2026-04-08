local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Player = game:GetService("Players")
local LocalPlayer = Player.LocalPlayer

-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local DailyQuestConfig = require(game.ReplicatedStorage.Services.Configs.DailyQuestConfig)

-- Game Services
local DailyQuestService_Client = require(game.ReplicatedStorage.Services.PlayerServices.DailyQuestService_Client)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- UI References
local ButtonAnimations = require(game.ReplicatedStorage.Framework.UI.ButtonAnimations)
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

-- Specific UI References
local DailyQuestGui = PlayerGui:WaitForChild("DailyQuestGui")
local Frame = DailyQuestGui:WaitForChild("Frame")
local Quests = Frame:WaitForChild("Quests")

local ResetTime_TextLabel = Frame:WaitForChild("ResetTime")
local DuelWithAFriendQuest = Quests:WaitForChild("DuelWithAFriendQuest")
local MatchesPlayedQuest = Quests:WaitForChild("MatchesPlayedQuest")
local PlayTimeQuest = Quests:WaitForChild("PlayTimeQuest")

local Rewards_TextLabel = Frame:WaitForChild("Rewards")
local ClaimRewardButton = Frame:WaitForChild("ClaimRewardButton")

-- Bindable Events
local ServerMessage_BindableEvent = game.ReplicatedStorage.BindableEvents.ServerMessage.ServerMessage
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

-- Function to turn seconds into 00:00:00 format
local function formatTime(seconds)
	local hours = math.floor(seconds / 3600)
	local mins = math.floor((seconds % 3600) / 60)
	local secs = seconds % 60
	return string.format("%02d:%02d:%02d", hours, mins, secs)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local Completed_DuelWithAFriend = false
local Completed_MatchesPlayed = false
local Completed_PlayTime = false

local function UpdateClaimRewards()	
	if not Completed_DuelWithAFriend then return end
	if not Completed_MatchesPlayed then return end	
	if not Completed_PlayTime then return end
	
	ClaimRewardButton.Visible = true
end

local function Initalize_ClaimRewardButton()
	Rewards_TextLabel.RichText = true
	local text1 = ColorConfig.ColorText("Reward:", ColorConfig.GOOD_COLOR3)
	local text2 = ColorConfig.ColorText(" +1 Super Roll", ColorConfig.SUPER_ROLL_COLOR3)
	Rewards_TextLabel.Text =  text1 .. text2
	
	ClaimRewardButton.Visible = false

	-- Button Animations
	ButtonAnimations.OnHover_Expand(ClaimRewardButton)
	ButtonAnimations.OnHover_StrokeThickness(ClaimRewardButton)
	ButtonAnimations.OnClick_Shrink(ClaimRewardButton)

	-- Button Logic
	ClaimRewardButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		game.ReplicatedStorage.RemoteEvents.DailyQuest.RequestClaimReward:FireServer()
	end)
end

--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function Initialize_ResetTime()
	
	local statsInstance = DailyQuestService_Client.GetStatsInstance_LastReset(LocalPlayer)
	if not statsInstance then return end

	local function UpdateText()
		local currentTime = os.time()

		-- How many seconds have passed since UTC midnight
		local secondsSinceMidnight = currentTime % DailyQuestConfig.ResetInterval

		-- How many seconds until the NEXT UTC midnight
		local secondsLeft = DailyQuestConfig.ResetInterval - secondsSinceMidnight

		if secondsLeft <= 0 then
			ResetTime_TextLabel.Text = "Reset In " .. "00:00:00"
		else
			ResetTime_TextLabel.Text = "Reset In " .. formatTime(secondsLeft)
		end
	end

	-- Run a loop to update the UI every second
	task.spawn(function()
		UpdateText()
		while task.wait(1) do
			UpdateText()
		end
	end)
end

local function Initialize_DuelWithAFriendQuest()
	
	local statsInstance = DailyQuestService_Client.GetStatsInstance_FriendDuels(LocalPlayer)
	if not statsInstance then return end
	
	local goal = DailyQuestConfig.Quests.FriendDuels.Goal
	local QuestGui = DuelWithAFriendQuest
	
	local function UpdateText()
		local progress = math.clamp(statsInstance.Value, 0, goal)
		QuestGui.Completion.Text = progress .. "/" .. goal
		
		if progress >= goal then
			QuestGui.BackgroundColor3 = ColorConfig.GOOD_COLOR3
			Completed_DuelWithAFriend = true
			UpdateClaimRewards()
		else
			QuestGui.BackgroundColor3 = ColorConfig.BLACK_COLOR3
		end
	end
	
	UpdateText()
	statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateText()
	end)
end

local function Initialize_MatchesPlayedQuest()
	
	local statsInstance = DailyQuestService_Client.GetStatsInstance_MatchesPlayed(LocalPlayer)
	if not statsInstance then return end
	
	local goal = DailyQuestConfig.Quests.MatchesPlayed.Goal
	local QuestGui = MatchesPlayedQuest
	
	local function UpdateText()
		local progress = math.clamp(statsInstance.Value, 0, goal)
		QuestGui.Completion.Text = progress .. "/" .. goal
		
		if progress >= goal then
			QuestGui.BackgroundColor3 = ColorConfig.GOOD_COLOR3
			Completed_MatchesPlayed = true
			UpdateClaimRewards()
		else
			QuestGui.BackgroundColor3 = ColorConfig.BLACK_COLOR3
		end
	end
	
	UpdateText()
	statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateText()
	end)
end

local function Initialize_PlayTimeQuest()
	local statsInstance = DailyQuestService_Client.GetStatsInstance_PlayTimeStart(LocalPlayer)
	if not statsInstance then return end

	local GOAL_SECONDS = DailyQuestConfig.Quests.PlayTime.Goal

	-- Helper to format seconds into MM:SS
	local function formatTime(seconds)
		local mins = math.floor(seconds / 60)
		local secs = math.floor(seconds % 60)
		return string.format("%02d:%02d", mins, secs)
	end

	task.spawn(function()
		-- We use a variable to track if the quest is finished to exit the loop
		local isFinished = false

		while not isFinished do
			local startTime = statsInstance.Value

			if startTime > 0 then
				local currentTime = workspace:GetServerTimeNow()
				local elapsed = currentTime - startTime
				local remaining = GOAL_SECONDS - elapsed

				if remaining <= 0 then
					-- QUEST COMPLETE
					PlayTimeQuest.Completion.Text = "00:00"
					-- You could also set it to "COMPLETED" here
					isFinished = true 
				else
					-- Update the countdown text
					PlayTimeQuest.Completion.Text = formatTime(remaining)
				end
			end

			-- Only wait if we aren't finished yet
			if not isFinished then
				task.wait(1)
			end
		end
		
		PlayTimeQuest.Completion.Text = "Complete"
		PlayTimeQuest.BackgroundColor3 = ColorConfig.GOOD_COLOR3
		
		Completed_PlayTime = true
		UpdateClaimRewards()
	end)
end

local function Initialize_ReceivedRewardMessage()
	local statsInstance = DailyQuestService_Client.GetStatsInstance_ReceivedReward(LocalPlayer)
	if not statsInstance then return end
	
	statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		if statsInstance.Value == 1 then
			-- Received Daily Quest Reward
			
			-- Play Sound
			UISounds.PlaySound_SuperRoll()
			
			-- Send Message
			local SuperRollText = ColorConfig.ColorText("+1 Super Roll", ColorConfig.SUPER_ROLL_COLOR3)
			ServerMessage_BindableEvent:Fire("Completed Daily Quest: " .. SuperRollText)
			
			-- Disable Gui
			DailyQuestGui.Enabled = false
		end
	end)
end

local function Initialize_Gui()
	
	-- Already received reward
	if DailyQuestService_Client.Get_ReceivedReward(LocalPlayer) > 0 then
		
		-- Disable Gui
		DailyQuestGui.Enabled = false
		return
	end
	
	DailyQuestGui.Enabled = true
		
	-- Initialize Titles
	DuelWithAFriendQuest.Title.Text = DailyQuestConfig.Quests.FriendDuels.Title
	MatchesPlayedQuest.Title.Text = DailyQuestConfig.Quests.MatchesPlayed.Title
	PlayTimeQuest.Title.Text = DailyQuestConfig.Quests.PlayTime.Title
	
	Initialize_ResetTime()
	Initialize_DuelWithAFriendQuest()
	Initialize_MatchesPlayedQuest()
	Initialize_PlayTimeQuest()
	
	Initalize_ClaimRewardButton()
	
	Initialize_ReceivedRewardMessage()
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.ToggleVisible(visible: boolean)
	Frame.Visible = visible
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	Initialize_Gui()
end
--------------------------------------------------------------------------------------------------------------

return module
