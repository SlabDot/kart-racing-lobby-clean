local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local CollectionService = game:GetService("CollectionService")

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Configs
local DailyQuestConfig = require(game.ReplicatedStorage.Services.Configs.DailyQuestConfig)

-- Constants
local DAILY_QUEST_COUNT_DOWN_SIGN_TAG = "DailyQuestCountDownSign"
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
local function SetUp(model)
	local message = "Daily Quest Resets In "
	
	local function UpdateText()
		local currentTime = os.time()

		-- How many seconds have passed since UTC midnight
		local secondsSinceMidnight = currentTime % DailyQuestConfig.ResetInterval

		-- How many seconds until the NEXT UTC midnight
		local secondsLeft = DailyQuestConfig.ResetInterval - secondsSinceMidnight
		
		if secondsLeft <= 0 then
			model.TextPart.SurfaceGui.Frame.TextLabel.Text = message .. "00:00:00"
		else
			model.TextPart.SurfaceGui.Frame.TextLabel.Text = message .. formatTime(secondsLeft)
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
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()	
	for _, model in CollectionService:GetTagged(DAILY_QUEST_COUNT_DOWN_SIGN_TAG) do
		if not model:IsA("Model") then continue end
		SetUp(model)
	end
end
--------------------------------------------------------------------------------------------------------------

return module
