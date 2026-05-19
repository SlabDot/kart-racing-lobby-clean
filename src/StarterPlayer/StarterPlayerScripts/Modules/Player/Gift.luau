-- Receives GiftRequest from server, shows accept/decline UI, fires GiftResponse.
-- Lives session-level (StarterPlayerScripts) because the UI is ResetOnSpawn=false.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local SoundService = game:GetService("SoundService")
local Debris = game:GetService("Debris")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local Gift = {}

local ARCADE_FONT = Font.fromName("PressStart2P", Enum.FontWeight.Bold)
local TWEEN_IN = TweenInfo.new(0.3, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local TWEEN_OUT = TweenInfo.new(0.2, Enum.EasingStyle.Back, Enum.EasingDirection.In)
local BTN_DOWN = TweenInfo.new(0.08, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local BTN_UP = TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local frame
local giftText
local acceptBtn
local declineBtn
local uiScale
local screenGui

local activeReqId
local autoHideThread
local acceptConn
local declineConn
local hideTween
local hideToken = 0

local function createAutoUI(playerGui)
	local old = playerGui:FindFirstChild("AutoGiftGui")
	if old then old:Destroy() end

	screenGui = Instance.new("ScreenGui")
	screenGui.Name = "AutoGiftGui"
	screenGui.ResetOnSpawn = false
	screenGui.Parent = playerGui

	frame = Instance.new("Frame")
	frame.Name = "GiftAcceptDecline"
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.Position = UDim2.new(0.5, 0, 0.2, 0)
	frame.Size = UDim2.new(0, 400, 0, 160)
	frame.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	frame.BackgroundTransparency = 0.5
	frame.Visible = false
	frame.Parent = screenGui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = frame

	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(0, 0, 0)
	stroke.Thickness = 3
	stroke.Parent = frame

	giftText = Instance.new("TextLabel")
	giftText.Name = "Text"
	giftText.Size = UDim2.new(0.9, 0, 0.4, 0)
	giftText.Position = UDim2.new(0.05, 0, 0.1, 0)
	giftText.BackgroundTransparency = 1
	giftText.FontFace = ARCADE_FONT
	giftText.Text = "[ Player ] wants to give [ Tool ] to you"
	giftText.TextColor3 = Color3.fromRGB(255, 255, 255)
	giftText.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
	giftText.TextStrokeTransparency = 0
	giftText.TextScaled = true
	giftText.RichText = true
	giftText.Parent = frame

	local function makeBtn(name, pos, color, text)
		local btn = Instance.new("TextButton")
		btn.Name = name
		btn.Size = UDim2.new(0.4, 0, 0.3, 0)
		btn.Position = pos
		btn.BackgroundColor3 = color
		btn.FontFace = ARCADE_FONT
		btn.Text = text
		btn.TextColor3 = Color3.fromRGB(255, 255, 255)
		btn.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
		btn.TextStrokeTransparency = 0
		btn.TextScaled = true
		btn.Parent = frame
		local c = Instance.new("UICorner"); c.CornerRadius = UDim.new(0, 8); c.Parent = btn
		local s = Instance.new("UIStroke"); s.Color = Color3.fromRGB(0, 0, 0); s.Thickness = 2; s.Parent = btn
		return btn
	end

	acceptBtn = makeBtn("AcceptButton", UDim2.new(0.075, 0, 0.6, 0), Color3.fromRGB(46, 204, 113), "ACCEPT")
	declineBtn = makeBtn("DeclineButton", UDim2.new(0.525, 0, 0.6, 0), Color3.fromRGB(231, 76, 60), "DECLINE")

	uiScale = Instance.new("UIScale")
	uiScale.Scale = 0
	uiScale.Parent = frame
end

local function wireButtonAnim(btn)
	local btnScale = Instance.new("UIScale"); btnScale.Parent = btn
	local hovering = false
	btn.MouseEnter:Connect(function() hovering = true; TweenService:Create(btnScale, BTN_UP, { Scale = 1.12 }):Play() end)
	btn.MouseLeave:Connect(function() hovering = false; TweenService:Create(btnScale, BTN_UP, { Scale = 1 }):Play() end)
	btn.MouseButton1Down:Connect(function() TweenService:Create(btnScale, BTN_DOWN, { Scale = 0.92 }):Play() end)
	btn.MouseButton1Up:Connect(function() TweenService:Create(btnScale, BTN_UP, { Scale = hovering and 1.12 or 1 }):Play() end)
end

local function showFeedback(message, color)
	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(0.8, 0, 0.08, 0)
	label.Position = UDim2.new(0.1, 0, -0.1, 0)
	label.BackgroundTransparency = 1
	label.FontFace = ARCADE_FONT
	label.Text = message
	label.TextColor3 = color
	label.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
	label.TextStrokeTransparency = 0
	label.TextScaled = true
	label.Parent = screenGui
	TweenService:Create(label, TweenInfo.new(0.3, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Position = UDim2.new(0.1, 0, 0.05, 0) }):Play()
	task.delay(2, function()
		local fade = TweenService:Create(label, TweenInfo.new(0.5), { TextTransparency = 1, TextStrokeTransparency = 1 })
		fade:Play()
		fade.Completed:Connect(function() label:Destroy() end)
	end)
end

local function hideUI()
	if autoHideThread then task.cancel(autoHideThread); autoHideThread = nil end
	if acceptConn then acceptConn:Disconnect(); acceptConn = nil end
	if declineConn then declineConn:Disconnect(); declineConn = nil end
	activeReqId = nil
	if hideTween then hideTween:Cancel(); hideTween = nil end
	hideToken += 1
	local myToken = hideToken
	hideTween = TweenService:Create(uiScale, TWEEN_OUT, { Scale = 0 })
	hideTween:Play()
	hideTween.Completed:Connect(function()
		if hideToken == myToken then frame.Visible = false end
	end)
end

local function respond(accepted)
	if not activeReqId then return end
	local id = activeReqId
	hideUI()
	Remotes.GiftResponse:FireServer(id, accepted)
	if accepted then
		showFeedback("Successfully Accepted!", Color3.fromRGB(46, 204, 113))
	else
		showFeedback("Declined!", Color3.fromRGB(231, 76, 60))
	end
end

local function startHidePromptSweep()
	local player = Players.LocalPlayer
	task.spawn(function()
		while task.wait(0.5) do
			local char = player.Character
			if not char then continue end
			for _, prompt in pairs(char:GetDescendants()) do
				if prompt:IsA("ProximityPrompt") and prompt.Name == "GiftPrompt" then
					prompt.Enabled = false
				end
			end
		end
	end)
end

function Gift.Init() end

function Gift.Start()
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui")
	createAutoUI(playerGui)
	wireButtonAnim(acceptBtn)
	wireButtonAnim(declineBtn)
	startHidePromptSweep()

	Remotes.GiftRequest.OnClientEvent:Connect(function(reqId, giverName, toolName)
		if hideTween then hideTween:Cancel(); hideTween = nil end
		hideToken += 1
		activeReqId = reqId

		local sfx = Instance.new("Sound")
		sfx.SoundId = "rbxassetid://130119081561391"
		sfx.Volume = 1.5
		sfx.Parent = SoundService
		sfx:Play()
		Debris:AddItem(sfx, 3)

		giftText.Text = "<b>" .. giverName .. "</b> wants to give you: <b>" .. toolName .. "</b>"

		if acceptConn then acceptConn:Disconnect() end
		if declineConn then declineConn:Disconnect() end
		acceptConn = acceptBtn.MouseButton1Click:Connect(function() respond(true) end)
		declineConn = declineBtn.MouseButton1Click:Connect(function() respond(false) end)

		uiScale.Scale = 0
		frame.Visible = true
		TweenService:Create(uiScale, TWEEN_IN, { Scale = 1 }):Play()

		if autoHideThread then task.cancel(autoHideThread) end
		autoHideThread = task.delay(15, function()
			if activeReqId == reqId then hideUI() end
		end)
	end)
end

return Gift
