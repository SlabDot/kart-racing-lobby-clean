local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local CollectionService = game:GetService("CollectionService")

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local EventConfig = require(game.ReplicatedStorage.Services.Configs.EventConfig)

-- References
local EventState = game.ReplicatedStorage.EventState

-- Constants
local EVENT_SERVER_JACKPOT_REWARD_SIGN_TAG = "EventServerJackpotRewardSign"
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
-- Helper Functions

local function Get_NumJackpots()	
	return EventState:GetAttribute(EventConfig.Attributes.NUM_JACKPOTS) or 0
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function SetUp_CountDownTextLabel(model)
	-- GUI References
	local Frame = model.GuiAttachment.BillboardGui.Frame
	local CountDown_TextLabel = Frame.CountDown_TextLabel
	local Price_TextLabel = Frame.Price_TextLabel
	
	CountDown_TextLabel.TextColor3 = Color3.fromRGB(255, 0, 0)
	
	local function UpdateText()

		if IsEventActive() then
			CountDown_TextLabel.Visible = false
			Price_TextLabel.Visible = true
		else
			CountDown_TextLabel.Visible = true
			Price_TextLabel.Visible = false
			
			local currentTime = Utils.Now()
			local lastEventEndsIn = math.max(0, LastEventEndTime() - currentTime)
			local nextEventStartsIn = math.max(0, NextEventStartTime() - currentTime)
			CountDown_TextLabel.Text = formatTime(nextEventStartsIn)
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

local function Initialize_GuiDisplay(model)

	-- GUI References
	local Frame = model.GuiAttachment.BillboardGui.Frame

	local Title_TextLabel = Frame.Title_TextLabel
	local Instruction1_TextLabel = Frame.Instruction1_TextLabel
	local Instruction2_TextLabel = Frame.Instruction2_TextLabel
	local Price_TextLabel = Frame.Price_TextLabel

	local JackpotGoal = EventConfig.SERVER_JACKPOT_MAX

	Title_TextLabel.Text = "Server Challenge"
	Instruction1_TextLabel.Text = "Hit " .. JackpotGoal .. " Jackpots As A Server During The Event,"
	
	SetUp_CountDownTextLabel(model)
	
	local function UpdatePriceText()

		-- Update Text
		local numJackpots = Get_NumJackpots()	
		Price_TextLabel.Text = numJackpots .. "/" .. JackpotGoal .." Jackpots"

		-- Update Color
		if numJackpots >= JackpotGoal then Price_TextLabel.TextColor3 = ColorConfig.GOOD_COLOR3
		else Price_TextLabel.TextColor3 = ColorConfig.BAD_COLOR3 end
	end
	
	UpdatePriceText()
	EventState:GetAttributeChangedSignal(EventConfig.Attributes.NUM_JACKPOTS):Connect(function()
		UpdatePriceText()
	end)
	
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	for _, model in CollectionService:GetTagged(EVENT_SERVER_JACKPOT_REWARD_SIGN_TAG) do
		if not model:IsA("Model") then return end

		-- Initialize Gui Display
		Initialize_GuiDisplay(model)
	end	
end
--------------------------------------------------------------------------------------------------------------


return module
