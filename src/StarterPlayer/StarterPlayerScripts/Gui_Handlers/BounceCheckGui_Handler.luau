local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local guis = game:GetService("GuiService")

-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)

-- Game Services
local BounceCheckService_Client = require(game.ReplicatedStorage.Services.PlayerServices.BounceCheckService_Client)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Button Animations
local ButtonAnimations = require(game.ReplicatedStorage.Framework.UI.ButtonAnimations)

-- UI References
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
local BounceCheckGui = PlayerGui:WaitForChild("BounceCheckGui")

-- Specific UI References
local Frame = BounceCheckGui:WaitForChild("Frame")
local AcceptButton = Frame:WaitForChild("AcceptButton")

-- Bindable Events
local ServerMessage_BindableEvent = game.ReplicatedStorage.BindableEvents.ServerMessage.ServerMessage

-- Remote Events
local AcceptBounceCheckReward_RemoteEvent = game.ReplicatedStorage.RemoteEvents.NewPlayer.AcceptBounceCheckReward

-- Variables
local bounceCheck_PopUp_Sound = nil
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function InitializeGui()
	guis.MenuOpened:Connect(function()
		
		-- Already Recieved Reward
		if BounceCheckService_Client.RecievedBounceCheckReward(LocalPlayer) then
			return
		end

		-- Reset Previous Sound
		if bounceCheck_PopUp_Sound then
			bounceCheck_PopUp_Sound:Destroy()
			bounceCheck_PopUp_Sound = nil
		end
		
		-- Play Sound
		bounceCheck_PopUp_Sound = UISounds.PlaySound_BounceCheck_PopUp()
		
		-- Show Frame
		Frame.Visible = true
	end)
end

local function InitializeButton()
	
	-- Accept Button Animation
	ButtonAnimations.OnHover_Expand(AcceptButton)
	ButtonAnimations.OnHover_StrokeThickness(AcceptButton)
	ButtonAnimations.OnClick_Shrink(AcceptButton)
	
	-- Accept Button Logic
	AcceptButton.Activated:Connect(function()
		
		-- Reset Previous Sound
		if bounceCheck_PopUp_Sound then
			bounceCheck_PopUp_Sound:Destroy()
			bounceCheck_PopUp_Sound = nil
		end
		
		-- Play sound
		UISounds.PlaySound_BounceCheck_Accepted()
		
		-- Hide Frame
		Frame.Visible = false
		
		-- Send Message
		local SuperRollText = ColorConfig.ColorText("Super Roll", ColorConfig.SUPER_ROLL_COLOR3)
		local CashText = ColorConfig.ColorText("$250", ColorConfig.CASH_COLOR3)
		ServerMessage_BindableEvent:Fire("Enjoy A " .. SuperRollText .. " + " .. CashText)
		
		-- Tell Server Player Accepted Bounce Check Reward
		AcceptBounceCheckReward_RemoteEvent:FireServer()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module:Initialize()
	InitializeGui()
	InitializeButton()
end
--------------------------------------------------------------------------------------------------------------

return module
