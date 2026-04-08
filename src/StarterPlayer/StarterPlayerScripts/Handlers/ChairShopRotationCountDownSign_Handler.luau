local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local CollectionService = game:GetService("CollectionService")

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Config
local Chair_LootTableConfig = require(game.ReplicatedStorage.Services.Configs.Chair_LootTableConfig)

-- Constants
local TAG = "ChairShopRotationCountDownSign"

-- References
local ChairShopState = game.ReplicatedStorage.ChairShopState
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
	local textLabel = model.TextPart.SurfaceGui.Frame.TextLabel

	local function UpdateText()
		local currentTime = Utils.Now()
		
		local lastResetTime = currentTime - (currentTime % Chair_LootTableConfig.Settings.RESET_FREQUENCY)
		local nextResetTime = lastResetTime + Chair_LootTableConfig.Settings.RESET_FREQUENCY
		local remainingTime = math.max(nextResetTime - currentTime, 0)
		
		textLabel.Text = "Refresh In " .. formatTime(remainingTime)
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
	for _, model in CollectionService:GetTagged(TAG) do
		if not model:IsA("Model") then continue end
		SetUp(model)
	end
end
--------------------------------------------------------------------------------------------------------------

return module
