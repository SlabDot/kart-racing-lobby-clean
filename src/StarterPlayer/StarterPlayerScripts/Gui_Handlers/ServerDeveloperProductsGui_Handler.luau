local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Player = game:GetService("Players")
local LocalPlayer = Player.LocalPlayer

-- Game Services
local SuperRollService_Client = require(game.ReplicatedStorage.Services.PlayerServices.SpecialRoll.SuperRollService_Client)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- UI References
local ButtonAnimations = require(game.ReplicatedStorage.Framework.UI.ButtonAnimations)
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

-- Specific UI References
local ServerDeveloperProductsGui = PlayerGui:WaitForChild("ServerDeveloperProductsGui")
local ButtonFrame = ServerDeveloperProductsGui:WaitForChild("ButtonFrame")
local Server2xCashBonusButton = ButtonFrame:WaitForChild("Server2xCashBonusButton")
local ServerSuperRollsButton = ButtonFrame:WaitForChild("ServerSuperRollsButton")
local ServerJackpotsButton = ButtonFrame:WaitForChild("ServerJackpotsButton")

local HideButton = ServerDeveloperProductsGui:WaitForChild("HideButton")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function InitializeButtonAnimations()
	
	-- Server 2x Cash Bonus Button Animation
	ButtonAnimations.OnHover_Expand(Server2xCashBonusButton)
	ButtonAnimations.OnHover_StrokeThickness(Server2xCashBonusButton)
	ButtonAnimations.OnClick_Shrink(Server2xCashBonusButton)
	ButtonAnimations.ApplyEffect_Shine(Server2xCashBonusButton)
	
	-- Server Super Rolls Button Animation
	ButtonAnimations.OnHover_Expand(ServerSuperRollsButton)
	ButtonAnimations.OnHover_StrokeThickness(ServerSuperRollsButton)
	ButtonAnimations.OnClick_Shrink(ServerSuperRollsButton)
	ButtonAnimations.ApplyEffect_Shine(ServerSuperRollsButton)
	
	-- Server Jackpots Button Animations
	ButtonAnimations.OnHover_Expand(ServerJackpotsButton)
	ButtonAnimations.OnHover_StrokeThickness(ServerJackpotsButton)
	ButtonAnimations.OnClick_Shrink(ServerJackpotsButton)
	ButtonAnimations.ApplyEffect_Shine(ServerJackpotsButton)
	
	-- Hide Button
	ButtonAnimations.OnHover_Expand(HideButton)
	ButtonAnimations.OnClick_Shrink(HideButton)
end

local function InitializeButtonLogic()
	
	-- Server 2x Cash Bonus Button Logic
	Server2xCashBonusButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		
	end)

	-- Server Super Rolls Button Logic
	ServerSuperRollsButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		game.ReplicatedStorage.RemoteEvents.DeveloperProducts.RequestServerSuperRolls:FireServer()
	end)

	-- Server Jackpots Button Logic
	ServerJackpotsButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		game.ReplicatedStorage.RemoteEvents.DeveloperProducts.RequestServerJackpots:FireServer()
	end)
	
	-- Hide Button Logic
	local IsHiding = false
	
	local function UpdateHideButton()
		if IsHiding then
			ButtonFrame.Visible = false
			HideButton.Rotation = 180
		else
			ButtonFrame.Visible = true
			HideButton.Rotation = 0
		end
	end
	
	UpdateHideButton()
	HideButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		IsHiding = not IsHiding
		UpdateHideButton()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	InitializeButtonAnimations()
	InitializeButtonLogic()
end
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
-- Public Functions

function module.ToggleVisible(visible: boolean)
	
	-- Never bought Super Rolls before
	if not SuperRollService_Client.BoughtSuperRollBefore(LocalPlayer) then
		ServerDeveloperProductsGui.Enabled = false
		return
	end
	
	-- Toggle on and off
	ServerDeveloperProductsGui.Enabled = visible
end
--------------------------------------------------------------------------------------------------------------

return module
