--!nonstrict
-- LoadingScreen: shown immediately on join (ReplicatedFirst runs before
-- almost everything else). Removes the default Roblox loading screen,
-- waits for game to load + packages to replicate, then fades out.

local Players           = game:GetService("Players")
local ReplicatedFirst   = game:GetService("ReplicatedFirst")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService      = game:GetService("TweenService")

ReplicatedFirst:RemoveDefaultLoadingScreen()

local player = Players.LocalPlayer
local gui = Instance.new("ScreenGui")
gui.Name = "LoadingScreen"
gui.IgnoreGuiInset = true
gui.DisplayOrder = 1000
gui.ResetOnSpawn = false
gui.Parent = player:WaitForChild("PlayerGui")

local bg = Instance.new("Frame")
bg.Size, bg.BackgroundColor3 = UDim2.fromScale(1, 1), Color3.fromRGB(12, 12, 18)
bg.BorderSizePixel, bg.Parent = 0, gui

local title = Instance.new("TextLabel")
title.AnchorPoint, title.Position = Vector2.new(0.5, 0.5), UDim2.fromScale(0.5, 0.42)
title.Size = UDim2.fromOffset(800, 120)
title.BackgroundTransparency, title.TextColor3 = 1, Color3.new(1, 1, 1)
title.Font, title.TextScaled = Enum.Font.GothamBlack, true
title.Text, title.Parent = "SPLIT OR STEAL", bg

local status = Instance.new("TextLabel")
status.AnchorPoint, status.Position = Vector2.new(0.5, 0.5), UDim2.fromScale(0.5, 0.58)
status.Size = UDim2.fromOffset(600, 40)
status.BackgroundTransparency, status.TextColor3 = 1, Color3.fromRGB(180, 180, 200)
status.Font, status.TextScaled = Enum.Font.Gotham, true
status.Text, status.Parent = "Loading...", bg

local function setStatus(text)
	status.Text = text
end

setStatus("Waiting for game to load...")
if not game:IsLoaded() then game.Loaded:Wait() end

setStatus("Loading packages...")
ReplicatedStorage:WaitForChild("Packages", 30)

setStatus("Ready")
task.wait(0.25)

local tween = TweenService:Create(bg, TweenInfo.new(0.4), { BackgroundTransparency = 1 })
local tt    = TweenService:Create(title, TweenInfo.new(0.4), { TextTransparency = 1 })
local st    = TweenService:Create(status, TweenInfo.new(0.4), { TextTransparency = 1 })
tween:Play(); tt:Play(); st:Play()
tween.Completed:Wait()
gui:Destroy()
