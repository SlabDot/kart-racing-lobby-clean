--!strict
--@title: LoadingScreen
--[[@description:
	Custom join loading screen (ReplicatedFirst). Replaces the Roblox default, holds until
	game.Loaded (world replicated) and player.leaderstats (a data-ready proxy, since
	DataService builds leaderstats once the profile loads), then fades out. A 30s failsafe
	guarantees the overlay never traps the player.
]]

local ReplicatedFirst = game:GetService("ReplicatedFirst")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

ReplicatedFirst:RemoveDefaultLoadingScreen()

local FAILSAFE_SECONDS = 30

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

-- "BootSplash", not "LoadingScreen": the authored PlayerGui.LoadingScreen is a different
-- GUI that LoadingScreenController binds by name — sharing the name races that lookup.
local gui = Instance.new("ScreenGui")
gui.Name = "BootSplash"
gui.IgnoreGuiInset = true
gui.ResetOnSpawn = false
gui.DisplayOrder = 1000
gui.Parent = playerGui

local backdrop = Instance.new("Frame")
backdrop.Size = UDim2.new(1, 0, 1, 0)
backdrop.BackgroundColor3 = Color3.fromRGB(10, 11, 16)
backdrop.BorderSizePixel = 0
backdrop.Parent = gui

local title = Instance.new("TextLabel")
title.AnchorPoint = Vector2.new(0.5, 0.5)
title.Position = UDim2.new(0.5, 0, 0.42, 0)
title.Size = UDim2.new(0, 600, 0, 70)
title.BackgroundTransparency = 1
title.Font = Enum.Font.GothamBlack
title.TextSize = 52
title.TextColor3 = Color3.fromRGB(255, 220, 120)
title.Text = "⚡ VOLT KARTS"
title.Parent = backdrop

local spinner = Instance.new("TextLabel")
spinner.AnchorPoint = Vector2.new(0.5, 0.5)
spinner.Position = UDim2.new(0.5, 0, 0.56, 0)
spinner.Size = UDim2.new(0, 48, 0, 48)
spinner.BackgroundTransparency = 1
spinner.Font = Enum.Font.GothamBold
spinner.TextSize = 36
spinner.TextColor3 = Color3.fromRGB(150, 200, 255)
spinner.Text = "◐"
spinner.Parent = backdrop

local status = Instance.new("TextLabel")
status.AnchorPoint = Vector2.new(0.5, 0.5)
status.Position = UDim2.new(0.5, 0, 0.63, 0)
status.Size = UDim2.new(0, 500, 0, 26)
status.BackgroundTransparency = 1
status.Font = Enum.Font.GothamMedium
status.TextSize = 17
status.TextColor3 = Color3.fromRGB(190, 195, 210)
status.Text = "Loading world…"
status.Parent = backdrop

local spinConn = RunService.RenderStepped:Connect(function()
	spinner.Rotation = (spinner.Rotation + 4) % 360
end)

local function fadeOutAndDestroy()
	spinConn:Disconnect()
	local tweens = {
		TweenService:Create(backdrop, TweenInfo.new(0.6), { BackgroundTransparency = 1 }),
		TweenService:Create(title, TweenInfo.new(0.6), { TextTransparency = 1 }),
		TweenService:Create(spinner, TweenInfo.new(0.6), { TextTransparency = 1 }),
		TweenService:Create(status, TweenInfo.new(0.6), { TextTransparency = 1 }),
	}
	for _, t in tweens do
		t:Play()
	end
	tweens[1].Completed:Once(function()
		gui:Destroy()
	end)
end

task.spawn(function()
	local deadline = os.clock() + FAILSAFE_SECONDS

	while not game:IsLoaded() and os.clock() < deadline do
		task.wait(0.1)
	end

	status.Text = "Loading your data…"
	while not player:FindFirstChild("leaderstats") and os.clock() < deadline do
		task.wait(0.1)
	end

	status.Text = "Ready!"
	task.wait(0.3)
	fadeOutAndDestroy()
end)
