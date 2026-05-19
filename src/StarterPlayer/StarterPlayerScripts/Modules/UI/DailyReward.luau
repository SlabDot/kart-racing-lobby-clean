-- Generates the Daily Reward popup inside the existing DailyRewardsGui ScreenGui,
-- handles open/close, claim, countdown timer.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local SoundService = game:GetService("SoundService")
local Debris = game:GetService("Debris")

local Remotes = require(ReplicatedStorage.Shared.Remotes)

local DailyReward = {}

local ARCADE_FONT = Font.fromName("PressStart2P", Enum.FontWeight.Bold)

local checkDailyFunc
local claimDailyEvent

local frame
local infoText
local nextRewardText
local claimBtn
local closeBtn
local uiScale
local openBtn

local isMenuOpen = false
local timerThread

local function ensureUICorner(parent, radius)
	local c = parent:FindFirstChildOfClass("UICorner") or Instance.new("UICorner")
	c.CornerRadius = radius
	c.Parent = parent
	return c
end

local function ensureUIStroke(parent, thickness, color)
	local s = parent:FindFirstChildOfClass("UIStroke") or Instance.new("UIStroke")
	s.Thickness = thickness
	if color then s.Color = color end
	s.Parent = parent
	return s
end

local function createAutoUI(dailyGui)
	local old = dailyGui:FindFirstChild("DailyMainFrame")
	if old then old:Destroy() end

	frame = Instance.new("Frame")
	frame.Name = "DailyMainFrame"
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.Position = UDim2.new(0.5, 0, 0.5, 0)
	frame.Size = UDim2.new(0, 450, 0, 300)
	frame.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	frame.BackgroundTransparency = 0.2
	frame.Visible = false
	frame.Parent = dailyGui
	ensureUICorner(frame, UDim.new(0, 12))
	ensureUIStroke(frame, 4, Color3.fromRGB(255, 215, 0))

	local function label(name, color, size, pos, text)
		local lbl = Instance.new("TextLabel")
		lbl.Name = name
		lbl.Size = size
		lbl.Position = pos
		lbl.BackgroundTransparency = 1
		lbl.FontFace = ARCADE_FONT
		lbl.Text = text
		lbl.TextColor3 = color
		lbl.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
		lbl.TextStrokeTransparency = 0
		lbl.TextScaled = true
		lbl.Parent = frame
		return lbl
	end

	label("Title", Color3.fromRGB(255, 215, 0), UDim2.new(0.9, 0, 0.2, 0), UDim2.new(0.05, 0, 0.05, 0), "DAILY REWARD")
	infoText = label("InfoText", Color3.fromRGB(255, 255, 255), UDim2.new(0.9, 0, 0.2, 0), UDim2.new(0.05, 0, 0.3, 0), "Loading...")
	nextRewardText = label("NextRewardText", Color3.fromRGB(180, 180, 180), UDim2.new(0.9, 0, 0.12, 0), UDim2.new(0.05, 0, 0.55, 0), "")

	claimBtn = Instance.new("TextButton")
	claimBtn.Name = "ClaimBtn"
	claimBtn.Size = UDim2.new(0.5, 0, 0.2, 0)
	claimBtn.Position = UDim2.new(0.25, 0, 0.72, 0)
	claimBtn.BackgroundColor3 = Color3.fromRGB(46, 204, 113)
	claimBtn.FontFace = ARCADE_FONT
	claimBtn.Text = "CLAIM!"
	claimBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	claimBtn.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
	claimBtn.TextStrokeTransparency = 0
	claimBtn.TextScaled = true
	claimBtn.Parent = frame
	ensureUICorner(claimBtn, UDim.new(0, 8))
	ensureUIStroke(claimBtn, 3)

	closeBtn = Instance.new("TextButton")
	closeBtn.Name = "CloseBtn"
	closeBtn.Size = UDim2.new(0, 35, 0, 35)
	closeBtn.Position = UDim2.new(1, -15, 0, -15)
	closeBtn.AnchorPoint = Vector2.new(1, 0)
	closeBtn.BackgroundColor3 = Color3.fromRGB(231, 76, 60)
	closeBtn.FontFace = ARCADE_FONT
	closeBtn.Text = "X"
	closeBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	closeBtn.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
	closeBtn.TextStrokeTransparency = 0
	closeBtn.TextScaled = true
	closeBtn.Parent = frame
	ensureUICorner(closeBtn, UDim.new(1, 0))
	ensureUIStroke(closeBtn, 2)

	uiScale = Instance.new("UIScale")
	uiScale.Scale = 0
	uiScale.Parent = frame
end

local function playClick()
	local sfx = Instance.new("Sound")
	sfx.SoundId = "rbxassetid://130119081561391"
	sfx.Volume = 1.5
	sfx.Parent = SoundService
	sfx:Play()
	Debris:AddItem(sfx, 2)
end

local function wireButtonAnim(btn, clickScale)
	local s = btn:FindFirstChildOfClass("UIScale") or Instance.new("UIScale", btn)
	local hovering = false
	btn.MouseEnter:Connect(function() hovering = true; TweenService:Create(s, TweenInfo.new(0.1), { Scale = 1.1 }):Play() end)
	btn.MouseLeave:Connect(function() hovering = false; TweenService:Create(s, TweenInfo.new(0.1), { Scale = 1 }):Play() end)
	btn.MouseButton1Down:Connect(function() TweenService:Create(s, TweenInfo.new(0.05), { Scale = clickScale }):Play() end)
	btn.MouseButton1Up:Connect(function() TweenService:Create(s, TweenInfo.new(0.1), { Scale = hovering and 1.1 or 1 }):Play() end)
end

local function formatTime(seconds)
	local h = math.floor(seconds / 3600)
	local m = math.floor((seconds % 3600) / 60)
	local s = seconds % 60
	return string.format("%02d:%02d:%02d", h, m, s)
end

local closeMenu
local openMenu

closeMenu = function()
	if not isMenuOpen then return end
	isMenuOpen = false
	if timerThread then task.cancel(timerThread); timerThread = nil end
	local closeTw = TweenService:Create(uiScale, TweenInfo.new(0.3, Enum.EasingStyle.Back, Enum.EasingDirection.In), { Scale = 0 })
	closeTw:Play()
	closeTw.Completed:Connect(function() frame.Visible = false end)
end

openMenu = function()
	if isMenuOpen or not checkDailyFunc then return end
	playClick()
	infoText.Text = "Checking..."
	nextRewardText.Text = ""
	claimBtn.Visible = false
	frame.Visible = true
	isMenuOpen = true
	TweenService:Create(uiScale, TweenInfo.new(0.4, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()

	local data = checkDailyFunc:InvokeServer()
	if data.isReady then
		infoText.Text = "Day " .. data.streak .. ": " .. data.reward
		nextRewardText.Text = "Tomorrow: Day " .. data.nextStreak .. " (" .. data.nextReward .. ")"
		claimBtn.Visible = true
	else
		claimBtn.Visible = false
		nextRewardText.Text = "Next up: Day " .. data.streak .. " (" .. data.reward .. ")"
		if timerThread then task.cancel(timerThread) end
		timerThread = task.spawn(function()
			local timeLeft = data.timeRemaining
			while timeLeft > 0 and isMenuOpen do
				infoText.Text = "Ready in:\n" .. formatTime(timeLeft)
				task.wait(1)
				timeLeft -= 1
			end
			if isMenuOpen then openMenu() end
		end)
	end
end

function DailyReward.Init()
	checkDailyFunc = Remotes.CheckDailyReward
	claimDailyEvent = Remotes.ClaimDailyReward
end

function DailyReward.Start()
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui")

	-- DailyRewardsGui is authored in StarterGui in the live game. We have to
	-- wait for it to replicate, but if the artist hasn't placed it yet we
	-- bail rather than hang the client boot forever.
	local dailyGui = playerGui:WaitForChild("DailyRewardsGui", 20)
	if not dailyGui then
		warn("[DailyReward] DailyRewardsGui missing from PlayerGui — daily reward UI disabled")
		return
	end
	local openBtnCandidate = dailyGui:WaitForChild("OpenDailyRewardsBtn", 10)
	if not openBtnCandidate then
		warn("[DailyReward] OpenDailyRewardsBtn missing inside DailyRewardsGui — daily reward UI disabled")
		return
	end
	openBtn = openBtnCandidate

	createAutoUI(dailyGui)
	wireButtonAnim(claimBtn, 0.9)
	wireButtonAnim(closeBtn, 0.8)
	wireButtonAnim(openBtn, 0.9)

	openBtn.MouseButton1Click:Connect(function()
		if isMenuOpen then closeMenu() else openMenu() end
	end)
	closeBtn.MouseButton1Click:Connect(closeMenu)
	claimBtn.MouseButton1Click:Connect(function()
		playClick()
		if claimDailyEvent then claimDailyEvent:FireServer() end
		closeMenu()
	end)

	task.spawn(function()
		task.wait(2)
		if checkDailyFunc then
			local data = checkDailyFunc:InvokeServer()
			if data.isReady then openMenu() end
		end
	end)
end

return DailyReward
