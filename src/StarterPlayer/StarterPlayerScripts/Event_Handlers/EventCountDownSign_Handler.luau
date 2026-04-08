local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local CollectionService = game:GetService("CollectionService")

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Config
local EventConfig = require(game.ReplicatedStorage.Services.Configs.EventConfig)

-- Constants
local EVENT_COUNT_DOWN_SIGN_TAG = "EventCountDownSign"

-- References
local EventState = game.ReplicatedStorage.EventState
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
local function IsEventActive()
	return EventState:GetAttribute(EventConfig.Attributes.IS_EVENT_ACTIVE)
end

local function LastEventEndTime()
	return EventState:GetAttribute(EventConfig.Attributes.LAST_EVENT_END_TIME)
end

local function NextEventStartTime()
	return EventState:GetAttribute(EventConfig.Attributes.NEXT_EVENT_START_TIME)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function SetUp(model)
	local textLabel = model.TextPart.SurfaceGui.Frame.TextLabel

	local function UpdateText()
		
		local currentTime = Utils.Now()
		
		local lastEventEndsIn = math.max(0, LastEventEndTime() - currentTime)
		local nextEventStartsIn = math.max(0, NextEventStartTime() - currentTime)
				
		if IsEventActive() then
			textLabel.Text = "Event Ends In: " .. formatTime(lastEventEndsIn)
		else
			textLabel.Text = "Next Event: " .. formatTime(nextEventStartsIn)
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
	for _, model in CollectionService:GetTagged(EVENT_COUNT_DOWN_SIGN_TAG) do
		if not model:IsA("Model") then continue end
		SetUp(model)
	end
end
--------------------------------------------------------------------------------------------------------------

return module
