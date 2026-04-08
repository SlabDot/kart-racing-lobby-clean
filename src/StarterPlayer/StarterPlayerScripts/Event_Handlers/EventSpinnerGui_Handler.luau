local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Player = game:GetService("Players")
local LocalPlayer = Player.LocalPlayer
local TweenService = game:GetService("TweenService")
local MarketplaceService = game:GetService("MarketplaceService")

-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local EventSpinnerConfig = require(game.ReplicatedStorage.Services.Configs.EventSpinnerConfig)

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Game Services
local EventSpinnerTicketService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Event.EventSpinnerTicketService_Client)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Bindable Events
local ServerMessage_BindableEvent = game.ReplicatedStorage.BindableEvents.ServerMessage.ServerMessage

-- Remote Function
local RequestEventSpinnerPurchase_RemoteFunction = game.ReplicatedStorage.RemoteEvents.Event.RequestEventSpinnerPurchase
local Request1EventSpin_RemoteEvent = game.ReplicatedStorage.RemoteEvents.DeveloperProducts.Request1EventSpin

-- UI References
local ButtonAnimations = require(game.ReplicatedStorage.Framework.UI.ButtonAnimations)
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

-- Specific UI References
local EventSpinnerGui = PlayerGui:WaitForChild("EventSpinnerGui")
local SpinnerFrame = EventSpinnerGui:WaitForChild("SpinnerFrame")

-- Buttons
local SpinButton = SpinnerFrame:WaitForChild("Buttons"):WaitForChild("SpinButton")
local CloseButton = SpinnerFrame:WaitForChild("CloseButton")
local ToggleButton = EventSpinnerGui:WaitForChild("ToggleButton")
local AutoSpinButton = SpinnerFrame.Buttons:WaitForChild("Folder"):WaitForChild("AutoSpin")

local Buy1SpinButton = SpinnerFrame:WaitForChild("Buttons"):WaitForChild("Buy1SpinButton")
local Buy5SpinButton = SpinnerFrame:WaitForChild("Buttons"):WaitForChild("Buy5SpinButton")

-- Rewards
local SpinWheel = SpinnerFrame:WaitForChild("SpinWheel")
local RedArrow = SpinnerFrame:WaitForChild("RedArrow")
local Pattern = SpinWheel:WaitForChild("Pattern")

-- Text
local SpinButton_Description = SpinButton:WaitForChild("Description")

-- Variables
local isSpinning = false
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function PlayTickEffect()
	UISounds.PlaySound_SpinnerTick()
	RedArrow.Rotation = -15 
	TweenService:Create(RedArrow, TweenInfo.new(0.1, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {Rotation = 0}):Play()
end

local function AnimateSpin(targetIndex: number)
	isSpinning = true
	SpinWheel.Rotation = 0

	local degreesPerSlot = 360 / 6
	local fullSpins = 5
	local finalAngle = (360 * fullSpins) + ((targetIndex - 1) * degreesPerSlot)

	local lastTickAngle = 0
	local rotationTracker = Instance.new("NumberValue")
	rotationTracker.Value = 0

	local rotationConn = rotationTracker.Changed:Connect(function(val)
		SpinWheel.Rotation = val
		if val - lastTickAngle >= degreesPerSlot then
			lastTickAngle = val
			PlayTickEffect()
		end
	end)

	local tween = TweenService:Create(rotationTracker, TweenInfo.new(EventSpinnerConfig.SPIN_DURATION, Enum.EasingStyle.Quart, Enum.EasingDirection.Out), {Value = finalAngle})

	tween:Play()
	tween.Completed:Connect(function()
		rotationConn:Disconnect()
		rotationTracker:Destroy()
		
		-- Sound
		UISounds.PlaySound_SpinnerReward()

		-- Spinner Reward Message
		local rewardData = EventSpinnerConfig.Rewards[targetIndex]
		local message = ColorConfig.ColorText(rewardData.Name, rewardData.NameColor)
		ServerMessage_BindableEvent:Fire("Spinner Reward: " .. message)

		task.wait(0.5)
		isSpinning = false
		
		task.wait(.5)
		if LocalPlayer:GetAttribute("AutoSpinEnabled") then
			RequestEventSpinnerPurchase()
		end
	end)
end

function RequestEventSpinnerPurchase()
	
	--warn("requesting event spinner purchase")
	-- Already Spinning
	if isSpinning then return end
	
	-- Not enough Event Spinner Tickets
	if EventSpinnerTicketService_Client.Get_EventSpinnerTickets(LocalPlayer) < EventSpinnerConfig.SPIN_COST then
		Request1EventSpin_RemoteEvent:FireServer()
		return
	end
	
	local success, result, chosenIndex = pcall(function()
		return RequestEventSpinnerPurchase_RemoteFunction:InvokeServer()
	end)
	
	if success and result and chosenIndex then
		AnimateSpin(chosenIndex)
	else
		ServerMessage_BindableEvent:Fire("Failed To Purchase Event Spinner.")
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function InitializeButtonAnimations()
	
	-- Spin Button Animation
	ButtonAnimations.OnHover_Expand(SpinButton)
	ButtonAnimations.OnClick_Shrink(SpinButton)
	
	-- Buy 1 Spin Button Animation
	ButtonAnimations.OnHover_Expand(Buy1SpinButton)
	ButtonAnimations.OnClick_Shrink(Buy1SpinButton)
	
	-- Buy 5 Spin Button Animation
	ButtonAnimations.OnHover_Expand(Buy5SpinButton)
	ButtonAnimations.OnClick_Shrink(Buy5SpinButton)
	
	-- Close Button Animation
	ButtonAnimations.OnHover_Expand(CloseButton)
	ButtonAnimations.OnClick_Shrink(CloseButton)
	
	-- Toggle Button Animation
	ButtonAnimations.OnHover_Expand(ToggleButton)
	ButtonAnimations.OnClick_Shrink(ToggleButton)
end

local function InitializeButtonLogic()
	
	-- Spin Button Logic
	SpinButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		RequestEventSpinnerPurchase()
	end)
	
	-- Buy 1 Spin Button Logic
	Buy1SpinButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		Request1EventSpin_RemoteEvent:FireServer()
	end)
	
	-- Buy 5 Spin Button Logic
	Buy5SpinButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		game.ReplicatedStorage.RemoteEvents.DeveloperProducts.Request5EventSpin:FireServer()
	end)
	
	-- Close Button Logic
	CloseButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		module.ToggleVisible(false)
	end)
	
	-- Toggle Button Logic
	ToggleButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		module.ToggleVisible()
	end)
	
	AutoSpinButton.Activated:Connect(function()
		UISounds.PlaySound_ButtonTick()
		if not LocalPlayer:GetAttribute("CanUseAutoSpin") then
			MarketplaceService:PromptGamePassPurchase(LocalPlayer,1752444862)
			return
		end
		LocalPlayer:SetAttribute("AutoSpinEnabled", not LocalPlayer:GetAttribute("AutoSpinEnabled"))
		AutoSpinButton.Design.enabled.Enabled = LocalPlayer:GetAttribute("AutoSpinEnabled")
		AutoSpinButton.Design.disabled.Enabled = not AutoSpinButton.Design.enabled.Enabled

		--warn(AutoSpinButton.Design.disabled,AutoSpinButton.Design.enabled)
	end)
end

local function InitializeSpinnerRewards()
	for i = 1, 6 do
		local rewardData = EventSpinnerConfig.Rewards[i]
		
		-- Gui References
		local item_TextLabel = Pattern:FindFirstChild(tostring(i))
		local image = item_TextLabel.Image
		local chance_TextLabel = image.Chance
		
		item_TextLabel.Text = rewardData.Name
		item_TextLabel.TextColor3 = rewardData.NameColor
		
		image.Image = rewardData.IconId
		
		chance_TextLabel.Text = Utils.FormatDecimalAsPercentage(rewardData.Weight / EventSpinnerConfig.GetTotalWeight())
	end
end

local function InitializeText()
	SpinButton_Description.Text = EventSpinnerConfig.SPIN_COST .. " Event Tickets = 1 Spin"
end

local function SetUpSpinButtonText()
	local statsInstance = EventSpinnerTicketService_Client.GetStatsInstance_EventSpinnerTickets(LocalPlayer)
	if not statsInstance then return end
	
	local textLabel = SpinButton:FindFirstChild("Text")
	local design = SpinButton:FindFirstChild("Design")
	
	local function UpdateText()
		local numTickets = statsInstance.Value
		local cost = EventSpinnerConfig.SPIN_COST
		
		local numSpins = math.floor(numTickets / cost)
		textLabel.Text = "Spin: (" .. numSpins .. ")"
		
		if numTickets < cost then
			design.BackgroundColor3 = ColorConfig.GRAY_COLOR3
		else
			design.BackgroundColor3 = ColorConfig.GOOD_COLOR3
		end
	end
	
	UpdateText()
	local UpdateConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateText()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.ToggleVisible(visible: boolean)
	if visible == nil then
		visible = not SpinnerFrame.Visible
	end
	
	SpinnerFrame.Visible = visible
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	InitializeButtonAnimations()
	InitializeButtonLogic()
	InitializeSpinnerRewards()
	InitializeText()
	
	SetUpSpinButtonText()
end
--------------------------------------------------------------------------------------------------------------

return module
