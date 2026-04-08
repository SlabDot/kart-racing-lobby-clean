local State = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local RunService = game:GetService("RunService")

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local PlayerStateEnum = Enums.PlayerStateEnum

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Config
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Player State Utils
local PlayerStateService = require(script.Parent.Parent.PlayerStateService)

-- PlayerScripts
local PlayerScripts = LocalPlayer:WaitForChild("PlayerScripts")
local GuideArrows_Handler = require(PlayerScripts.Gui_Handlers.GuideArrows_Handler)
local ServerDeveloperProductsGui_Handler = require(PlayerScripts.Gui_Handlers.ServerDeveloperProductsGui_Handler)
local QuickPlay_Handler = require(PlayerScripts.Handlers.QuickPlay_Handler)
local DailyQuestGui_Handler = require(PlayerScripts.Gui_Handlers.DailyQuestGui_Handler)

-- UI References
local ButtonAnimations = require(game.ReplicatedStorage.Framework.UI.ButtonAnimations)
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

-- Specific UI References
local PlayerStateGui = PlayerGui:WaitForChild("PlayerStateGui")
local IdleStateFrame = PlayerStateGui:WaitForChild("IdleStateFrame")
local QuickPlayButton = IdleStateFrame:WaitForChild("Frame"):WaitForChild("QuickPlayButton")

-- StarterQuestGui
local StarterQuestGui = PlayerGui:WaitForChild("StarterQuestGui")
local StarterQuestFrame = StarterQuestGui:WaitForChild("Frame")

-- Constant
local GUIDE_ARROW_UPDATE_CONNECTION = "Guide_Arrow_Update_Connection"
local QUICK_PLAY_BUTTON_CONNECTION = "Quick_Play_Button_Connection"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function OnInitialize_ButtonAnimations(PlayerStateManager)
	
	-- Quick Play Button Animation
	ButtonAnimations.OnHover_Expand(QuickPlayButton)
	ButtonAnimations.OnHover_StrokeThickness(QuickPlayButton)
	ButtonAnimations.OnClick_Shrink(QuickPlayButton)
end

local function OnInitialize_ButtonLogic(PlayerStateManager)

	-- Invite Button Logic
	QuickPlayButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		
		local seat = QuickPlay_Handler:FindSeat()
		if seat == nil then return end
		
		PlayerStateService.SitAtSeat(seat)		
	end)
end

local function OnInitialize_Button(PlayerStateManager)
	
	-- Buttons
	OnInitialize_ButtonAnimations(PlayerStateManager)
	OnInitialize_ButtonLogic(PlayerStateManager)
	
	-- Initialize Connection
	PlayerStateManager[QUICK_PLAY_BUTTON_CONNECTION] = nil
end

local function UpdateQuickPlayButton()
	local character = LocalPlayer.Character
	if not character then return end

	local hrp = character:WaitForChild("HumanoidRootPart")
	local position = hrp.Position
	
	local QuickPlayBorder = -100
	QuickPlayBorder = -80 -- For the Event Spinner Wheel
	
	QuickPlayButton.Visible = position.Z > QuickPlayBorder
end

local function OnEnter_Button(PlayerStateManager)
	
	-- UI
	IdleStateFrame.Visible = true
	
	-- Connection
	PlayerStateManager[QUICK_PLAY_BUTTON_CONNECTION] = RunService.RenderStepped:Connect(function()
		UpdateQuickPlayButton()	
	end)
end

local function OnExit_Button(PlayerStateManager)
	
	-- UI
	IdleStateFrame.Visible = false
	
	-- Disconnect Connection
	PlayerStateManager:Disconnect(QUICK_PLAY_BUTTON_CONNECTION)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function OnInitialize_GuideArrows(PlayerStateManager)
	
	-- Initialize Guide Arrow Update Connection
	PlayerStateManager[GUIDE_ARROW_UPDATE_CONNECTION] = nil
end

local function OnEnter_GuideArrows(PlayerStateManager)
	GuideArrows_Handler.ToggleBeamVisibility(true)
	GuideArrows_Handler.Update()

	PlayerStateManager[GUIDE_ARROW_UPDATE_CONNECTION] = RunService.RenderStepped:Connect(function()
		GuideArrows_Handler.Update()
	end)
end

local function OnExit_GuideArrows(PlayerStateManager)
	GuideArrows_Handler.ToggleBeamVisibility(false)

	-- Disconnect Count Down Connection
	PlayerStateManager:Disconnect(GUIDE_ARROW_UPDATE_CONNECTION)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = PlayerStateEnum.IDLE

function State.OnInitialize(PlayerStateManager)
	
	-- Buttons
	OnInitialize_Button(PlayerStateManager)
	
	-- Guide Arrows
	OnInitialize_GuideArrows(PlayerStateManager)
end

function State.OnEnter(PlayerStateManager)
	
	-- Starter Quest
	StarterQuestFrame.Visible = true
	
	-- Server Developer Products
	ServerDeveloperProductsGui_Handler.ToggleVisible(true)
	
	-- Daily Quest
	DailyQuestGui_Handler.ToggleVisible(true)
	
	-- Buttons
	OnEnter_Button(PlayerStateManager)
	
	-- Guide Arrows
	OnEnter_GuideArrows(PlayerStateManager)
end

function State.OnExit(PlayerStateManager)
	
	-- Starter Quest
	StarterQuestFrame.Visible = false
	
	-- Server Developer Products
	ServerDeveloperProductsGui_Handler.ToggleVisible(false)
	
	-- Daily Quest
	DailyQuestGui_Handler.ToggleVisible(false)
	
	-- Buttons
	OnExit_Button(PlayerStateManager)
	
	-- Guide Arrows
	OnExit_GuideArrows(PlayerStateManager)
end
--------------------------------------------------------------------------------------------------------------


return State
