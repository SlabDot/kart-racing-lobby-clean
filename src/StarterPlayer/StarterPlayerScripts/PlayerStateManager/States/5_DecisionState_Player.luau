local State = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Player = game:GetService("Players")
local LocalPlayer = Player.LocalPlayer
local RunService = game:GetService("RunService")

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local PlayerStateEnum = Enums.PlayerStateEnum
local PlayerDecisionEnum = Enums.PlayerDecisionEnum

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Config
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)

-- Player State Utils
local PlayerStateService = require(script.Parent.Parent.PlayerStateService)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- UI References
local ButtonAnimations = require(game.ReplicatedStorage.Framework.UI.ButtonAnimations)
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
local PlayerStateGui = PlayerGui:WaitForChild("PlayerStateGui")

local DEFAULT_BUTTON_STROKE_COLOR = Color3.fromRGB(0, 0, 0)
local DEFAULT_BUTTON_STROKE_THICKNESS = 3
local HOVER_BUTTON_STROKE_THICKNESS = 4

local function GetOrCreateButtonStroke(button: GuiButton): UIStroke
	local existingStroke = button:FindFirstChildWhichIsA("UIStroke")
	if existingStroke then
		return existingStroke
	end

	local templateStroke = button:FindFirstChildWhichIsA("UIStroke", true)
	local buttonStroke = Instance.new("UIStroke")
	buttonStroke.Name = "UIStroke"
	buttonStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	buttonStroke.Color = DEFAULT_BUTTON_STROKE_COLOR
	buttonStroke.Thickness = DEFAULT_BUTTON_STROKE_THICKNESS
	buttonStroke.LineJoinMode = Enum.LineJoinMode.Miter

	if templateStroke then
		buttonStroke.Color = templateStroke.Color
		buttonStroke.Thickness = math.max(templateStroke.Thickness, DEFAULT_BUTTON_STROKE_THICKNESS)
	end

	buttonStroke.Parent = button
	return buttonStroke
end

-- Specific UI References
local DecisionStateFrame = PlayerStateGui:WaitForChild("DecisionStateFrame")
local CountDownTextLabel = DecisionStateFrame:WaitForChild("CountDown"):WaitForChild("CountDownTextLabel")
local SplitButton = DecisionStateFrame:WaitForChild("TopHalf"):WaitForChild("SplitButton")
local SplitButton_UIStroke = GetOrCreateButtonStroke(SplitButton)
local SplitAmountTextLabel = SplitButton:WaitForChild("SplitAmountTextLabel")
local StealButton = DecisionStateFrame:WaitForChild("TopHalf"):WaitForChild("StealButton")
local StealButton_UIStroke = GetOrCreateButtonStroke(StealButton)
local StealAmountTextLabel = StealButton:WaitForChild("StealAmountTextLabel")
local ConfirmButton = DecisionStateFrame:WaitForChild("ConfirmButton")
GetOrCreateButtonStroke(ConfirmButton)
local ConfirmCountDownTextLabel = ConfirmButton:WaitForChild("ConfirmCountDownTextLabel")

-- Events
local PlayerDecision_RemoteEvent = game.ReplicatedStorage.RemoteEvents.GameTable.PlayerDecision.PlayerDecision

-- Constants
local COUNT_DOWN_CONNECTION_KEY = "Decision_CountDown_Connection"
local SELECTED_STROKE_COLOR = Color3.fromRGB(255, 255, 255)
local DESELECTED_STROKE_COLOR = Color3.fromRGB(0, 0, 0)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function SetDecisionButtonStrokeColor(buttonStroke: UIStroke, color: Color3)
	buttonStroke.Color = color
end

local function ToggleButtonHighlight(PlayerDecision)
	if PlayerDecision == PlayerDecisionEnum.STEAL then
		SetDecisionButtonStrokeColor(StealButton_UIStroke, SELECTED_STROKE_COLOR)
		SetDecisionButtonStrokeColor(SplitButton_UIStroke, DESELECTED_STROKE_COLOR)
		SplitButton_UIStroke.Transparency = 1
		StealButton_UIStroke.Transparency = 0

	elseif PlayerDecision == PlayerDecisionEnum.SPLIT then
		SetDecisionButtonStrokeColor(SplitButton_UIStroke, SELECTED_STROKE_COLOR)
		SetDecisionButtonStrokeColor(StealButton_UIStroke, DESELECTED_STROKE_COLOR)
		SplitButton_UIStroke.Transparency = 0
		StealButton_UIStroke.Transparency = 1
	end
end

local function InitializeButtonAnimations()

	-- Split Button Animation
	ButtonAnimations.OnHover_Expand(SplitButton)
	ButtonAnimations.OnHover_StrokeThickness(SplitButton, { HoverThickness = HOVER_BUTTON_STROKE_THICKNESS })
	ButtonAnimations.OnClick_Shrink(SplitButton)

	-- Steal Button Animation
	ButtonAnimations.OnHover_Expand(StealButton)
	ButtonAnimations.OnHover_StrokeThickness(StealButton, { HoverThickness = HOVER_BUTTON_STROKE_THICKNESS })
	ButtonAnimations.OnClick_Shrink(StealButton)

	-- Confirm Button Animation
	ButtonAnimations.OnHover_Expand(ConfirmButton)
	ButtonAnimations.OnHover_StrokeThickness(ConfirmButton, { HoverThickness = HOVER_BUTTON_STROKE_THICKNESS })
	ButtonAnimations.OnClick_Shrink(ConfirmButton)
end

local function InitializeButtonLogic(PlayerStateManager)

	-- Split Button Logic
	SplitButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()

		if ConfirmButton.Visible == true and PlayerStateManager.Decision == PlayerDecisionEnum.SPLIT then return end -- Already picked this option

		PlayerStateManager.Decision = PlayerDecisionEnum.SPLIT
		ToggleButtonHighlight(PlayerStateManager.Decision)
		ConfirmButton.Visible = true

		PlayerDecision_RemoteEvent:FireServer(PlayerStateManager.CurrentGameTableModel, PlayerDecisionEnum.SPLIT)
	end)

	-- Steal Button Logic
	StealButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()

		if ConfirmButton.Visible == true and PlayerStateManager.Decision == PlayerDecisionEnum.STEAL then return end -- Already picked this option

		PlayerStateManager.Decision = PlayerDecisionEnum.STEAL
		ToggleButtonHighlight(PlayerStateManager.Decision)
		ConfirmButton.Visible = true

		PlayerDecision_RemoteEvent:FireServer(PlayerStateManager.CurrentGameTableModel, PlayerDecisionEnum.STEAL)
	end)

	-- Confirm Button Logic
	ConfirmButton.Activated:Connect(function()
		UISounds.PlaySound_ConfirmButton()

		SplitButton.Visible = false
		StealButton.Visible = false
		ConfirmButton.Visible = false

		PlayerDecision_RemoteEvent:FireServer(PlayerStateManager.CurrentGameTableModel, PlayerDecisionEnum.CONFIRM)
	end)
end

local function UpdateUIAmountTexts(PlayerStateManager)
	local finalCashAmount = PlayerStateManager:GetFinalCashAmount()
	SplitAmountTextLabel.Text = "$" .. Utils.FormatNumberWithCommas(math.ceil(finalCashAmount / 2))
	StealAmountTextLabel.Text = "$" .. Utils.FormatNumberWithCommas(math.ceil(finalCashAmount))
end

-- Handle Confirm Button's Display Logic
local function ConfirmButtonRuntimeLogic(remainingTime)
	local passedTime = GameTableConfig.DECISION_WAIT_TIME - remainingTime
	if passedTime >= GameTableConfig.CONFIRM_BUTTON_DISABLE_TIME then

		-- Confirm Button Unlocked
		ConfirmButton.Active = true
		ConfirmButton.AutoButtonColor = true
		ConfirmButton.BackgroundColor3 = Color3.fromRGB(0, 255, 0)

		ConfirmCountDownTextLabel.Visible = false
	else

		-- Confirm Button Locked
		ConfirmButton.Active = false
		ConfirmButton.AutoButtonColor = false
		ConfirmButton.BackgroundColor3 = Color3.fromRGB(100, 100, 100)

		ConfirmCountDownTextLabel.Visible = true

		-- Update Confirm Button Count Down Text
		local rawCountdown = math.ceil(GameTableConfig.CONFIRM_BUTTON_DISABLE_TIME - passedTime)
		local confirmDisplayTime = math.max(rawCountdown, 0)
		ConfirmCountDownTextLabel.Text = tostring(confirmDisplayTime) .. "s"
	end
end

local function StartCountDownConnection(PlayerStateManager)
	local onUpdate = function(remainingTime)

		-- Update Count Down Text
		local displayTime = math.ceil(remainingTime)
		CountDownTextLabel.Text = "" .. displayTime .. "s"

		-- Handle Confirm Button's Display Logic
		ConfirmButtonRuntimeLogic(remainingTime)
	end
	PlayerStateService.StartCountDown(PlayerStateManager, COUNT_DOWN_CONNECTION_KEY, GameTableConfig.DECISION_WAIT_TIME, onUpdate)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = PlayerStateEnum.DECISION

function State.OnInitialize(PlayerStateManager)	

	-- Initialize UI
	DecisionStateFrame.Visible = false
	InitializeButtonAnimations()
	InitializeButtonLogic(PlayerStateManager)

	-- Initialize Music
	PlayerStateManager.MakeADecision_Music = nil

	-- Initialize Count Down Connection
	PlayerStateManager[COUNT_DOWN_CONNECTION_KEY] = nil
end

function State.OnEnter(PlayerStateManager)

	-- Store Decision
	PlayerStateManager.Decision = PlayerDecisionEnum.STEAL
	ToggleButtonHighlight(PlayerStateManager.Decision)

	-- UI
	DecisionStateFrame.Visible = true
	SplitButton.Visible = true
	StealButton.Visible = true
	ConfirmButton.Visible = false

	-- Update UI Texts
	UpdateUIAmountTexts(PlayerStateManager)

	-- Play Music
	PlayerStateManager.MakeADecision_Music = UISounds.PlayMusic_MakeADecision()	

	-- Camera
	local camera = workspace.CurrentCamera
	camera.CameraType = Enum.CameraType.Scriptable
	Utils.TweenCameraToModel(PlayerStateManager.CurrentGameTableModel, GameTableConfig.CAMERA_OFFSET, GameTableConfig.CAMERA_TILT_DEGREES, 0)

	-- Count Down Connection
	StartCountDownConnection(PlayerStateManager)
end

function State.OnExit(PlayerStateManager)

	-- UI
	DecisionStateFrame.Visible = false

	-- Stop Music
	if PlayerStateManager.MakeADecision_Music then
		PlayerStateManager.MakeADecision_Music:Destroy()
	end

	-- Camera
	PlayerStateService.ExitCameraLock()

	-- Disconnect Count Down Connection
	PlayerStateManager:Disconnect(COUNT_DOWN_CONNECTION_KEY)
end
--------------------------------------------------------------------------------------------------------------


return State
