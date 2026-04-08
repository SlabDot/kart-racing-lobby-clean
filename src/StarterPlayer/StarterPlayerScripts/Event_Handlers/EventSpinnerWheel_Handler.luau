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
local EventSpinnerConfig = require(game.ReplicatedStorage.Services.Configs.EventSpinnerConfig)

-- Game Services
local EventSpinnerTicketService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Event.EventSpinnerTicketService_Client)

-- PlayerScripts
local PlayerScripts = LocalPlayer:WaitForChild("PlayerScripts")
local EventSpinnerGui_Handler = require(PlayerScripts.Event_Handlers.EventSpinnerGui_Handler)

-- References
local EventState = game.ReplicatedStorage.EventState

-- Constants
local EVENT_SPINNER_WHEEL_TAG = "EventSpinnerWheel"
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
local function SetUp_CountDownTextLabel(model)
	-- GUI References
	local Frame = model.GuiAttachment.BillboardGui.Frame
	local Instruction_TextLabel = Frame.Instruction_TextLabel
	local Price_TextLabel = Frame.Price_TextLabel

	local function UpdateText()

		if IsEventActive() then
			Instruction_TextLabel.Visible = true
			Price_TextLabel.Visible = true
			
			Instruction_TextLabel.Text = "+1 Ticket Per Game"
			Instruction_TextLabel.TextColor3 = ColorConfig.GOOD_COLOR3
		else
			Instruction_TextLabel.Visible = true
			Price_TextLabel.Visible = false

			local currentTime = Utils.Now()
			local lastEventEndsIn = math.max(0, LastEventEndTime() - currentTime)
			local nextEventStartsIn = math.max(0, NextEventStartTime() - currentTime)
			
			
			Instruction_TextLabel.Text = formatTime(nextEventStartsIn)
			Instruction_TextLabel.TextColor3 = ColorConfig.BAD_COLOR3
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
	
	-- Set Up Count Down Text
	SetUp_CountDownTextLabel(model)
		
	-- Update Price Text
	local Price_TextLabel = Frame.Price_TextLabel
	
	local statsInstance = EventSpinnerTicketService_Client.GetStatsInstance_EventSpinnerTickets(LocalPlayer)
	if not statsInstance then return end

	local function UpdatePriceText()
		
		-- Update Text
		local ticketsValue = statsInstance.Value
		Price_TextLabel.Text = "Price: " .. ticketsValue .. "/" .. EventSpinnerConfig.SPIN_COST .." Event Tickets"

		-- Update Color
		if ticketsValue >= EventSpinnerConfig.SPIN_COST then Price_TextLabel.TextColor3 = ColorConfig.GOOD_COLOR3
		else Price_TextLabel.TextColor3 = ColorConfig.BAD_COLOR3 end
	end

	UpdatePriceText()
	local connection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdatePriceText()
	end)
end

local function Initialize_ProximityPrompt(model)

	-- Get proximity prompt
	local ProximityPrompt = model:FindFirstChild("ProximityPrompt", true)
	if not ProximityPrompt then return end
	
	-- Proximity Prompt Text Update
	ProximityPrompt.ObjectText = "Event Spinner Wheel"
	ProximityPrompt.ActionText = "Open"
	
	-- Proximity Prompt Logic
	local triggerConnection = nil
	triggerConnection = ProximityPrompt.Triggered:Connect(function(player)
		EventSpinnerGui_Handler.ToggleVisible()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	for _, model in CollectionService:GetTagged(EVENT_SPINNER_WHEEL_TAG) do
		if not model:IsA("Model") then return end

		-- Initialize Gui Display
		Initialize_GuiDisplay(model)

		-- Initialize Proximity Prompt
		Initialize_ProximityPrompt(model)
	end	
end
--------------------------------------------------------------------------------------------------------------


return module
