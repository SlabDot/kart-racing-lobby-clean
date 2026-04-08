local State = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Player = game:GetService("Players")
local LocalPlayer = Player.LocalPlayer
local SocialService = game:GetService("SocialService")

-- Framework Services
local EasyVisuals = require(game.ReplicatedStorage.Framework.UI.EasyVisuals)

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local PlayerStateEnum = Enums.PlayerStateEnum

-- Player State Utils
local PlayerStateService = require(script.Parent.Parent.PlayerStateService)

-- Game Services
local SuperRollService_Client = require(game.ReplicatedStorage.Services.PlayerServices.SpecialRoll.SuperRollService_Client)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- UI References
local ButtonAnimations = require(game.ReplicatedStorage.Framework.UI.ButtonAnimations)
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

-- Specific UI References
local PlayerStateGui = PlayerGui:WaitForChild("PlayerStateGui")
local WaitingStateFrame = PlayerStateGui:WaitForChild("WaitingStateFrame")
local InviteButton = WaitingStateFrame:WaitForChild("TopHalf"):WaitForChild("InviteButton")
local LuckButton = WaitingStateFrame:WaitForChild("TopHalf"):WaitForChild("LuckButton")
local JackpotButton = WaitingStateFrame:WaitForChild("TopHalf"):WaitForChild("JackpotButton")
local LeaveButton = WaitingStateFrame:WaitForChild("LeaveButton")

local JackpotButton_Description2TextLabel = JackpotButton:WaitForChild("Description2TextLabel")

-- StarterQuestGui
local StarterQuestGui = PlayerGui:WaitForChild("StarterQuestGui")
local StarterQuestFrame = StarterQuestGui:WaitForChild("Frame")

-- Remote Events
local RequestSuperRoll_RemoteEvent = game.ReplicatedStorage.RemoteEvents.DeveloperProducts.RequestSuperRoll
local RequestJackpot_RemoteEvent = game.ReplicatedStorage.RemoteEvents.DeveloperProducts.RequestJackpot
----------------------------------------------------------------------------------------------c----------------



--------------------------------------------------------------------------------------------------------------
local function InitializeButtonAnimations()
	
	-- Invite Button Animation
	ButtonAnimations.OnHover_Expand(InviteButton)
	ButtonAnimations.OnHover_StrokeThickness(InviteButton)
	ButtonAnimations.OnClick_Shrink(InviteButton)

	-- Luck Button Animation
	ButtonAnimations.ApplyEffect_Shine(LuckButton)
	ButtonAnimations.OnHover_Expand(LuckButton)
	ButtonAnimations.OnHover_StrokeThickness(InviteButton)
	ButtonAnimations.OnClick_Shrink(LuckButton)
	
	-- Jackpot Button Animation
	ButtonAnimations.ApplyEffect_Shine(JackpotButton)
	ButtonAnimations.OnHover_Expand(JackpotButton)
	ButtonAnimations.OnHover_StrokeThickness(JackpotButton)
	ButtonAnimations.OnClick_Shrink(JackpotButton)

	-- Leave Button Animation
	ButtonAnimations.OnHover_Expand(LeaveButton)
	ButtonAnimations.OnHover_StrokeThickness(InviteButton)
	ButtonAnimations.OnClick_Shrink(LeaveButton)
	
	-- Color
	JackpotButton_Description2TextLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
	EasyVisuals.new(JackpotButton_Description2TextLabel, "Rainbow", 1, 0.1)
end

local function InitializeButtonLogic(PlayerStateManager)
	
	-- Invite Button Logic
	InviteButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		SocialService:PromptGameInvite(LocalPlayer)
	end)
	
	-- Luck Button Logic
	LuckButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		RequestSuperRoll_RemoteEvent:FireServer()
	end)
	
	-- Jackpot Button Logic
	JackpotButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		RequestJackpot_RemoteEvent:FireServer()
	end)
	
	-- Leave Button Logic
	LeaveButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		PlayerStateService.TeleportPlayerFromGameTable(PlayerStateManager)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = PlayerStateEnum.WAITING

function State.OnInitialize(PlayerStateManager)
	
	-- Initialize UI
	WaitingStateFrame.Visible = false
	InitializeButtonAnimations()
	InitializeButtonLogic(PlayerStateManager)
end

function State.OnEnter(PlayerStateManager)
	
	-- Starter Quest
	StarterQuestFrame.Visible = true
	
	-- UI
	WaitingStateFrame.Visible = true
	InviteButton.Visible = true
	LuckButton.Visible = true
	JackpotButton.Visible = SuperRollService_Client.BoughtSuperRollBefore(LocalPlayer)
	LeaveButton.Visible = true
end

function State.OnExit(PlayerStateManager)
	
	-- Starter Quest
	StarterQuestFrame.Visible = false
	
	-- UI
	WaitingStateFrame.Visible = false
end
--------------------------------------------------------------------------------------------------------------


return State
