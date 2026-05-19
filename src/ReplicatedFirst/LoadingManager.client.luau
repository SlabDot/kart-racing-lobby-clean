local ReplicatedFirst = game:GetService("ReplicatedFirst")
local TweenService = game:GetService("TweenService")
local Players = game:GetService("Players")
local ContentProvider = game:GetService("ContentProvider")

-- ⏱️ Start the stopwatch the exact millisecond they join
local startTime = os.clock()

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

-- 📦 1. Clone your custom UI, but DO NOT put it on the screen yet!
local loadingGui = script:WaitForChild("LoadingScreen"):Clone()

-- ⏳ 2. Force Roblox to download the fonts and images inside your UI before moving on
ContentProvider:PreloadAsync({loadingGui})

-- 🛑 3. NOW that the font is downloaded, hide the default screen and show yours!
ReplicatedFirst:RemoveDefaultLoadingScreen()
loadingGui.Parent = playerGui

local background = loadingGui:WaitForChild("BackgroundFrame")
local statusLabel = background:WaitForChild("StatusLabel")

-- ⏳ 4. Hold the screen here until the 3D world is fully downloaded!
if not game:IsLoaded() then
	statusLabel.Text = "Downloading World Data..."
	game.Loaded:Wait()
end

-- ⏱️ 5. THE FIX: Enforce the 3-Second Minimum!
local elapsedTime = os.clock() - startTime
if elapsedTime < 3 then
	task.wait(3 - elapsedTime)
end

-- 🚀 6. The game is loaded! Give them a quick welcome message.
statusLabel.Text = "Welcome!"
task.wait(1.5) -- Pauses for 1.5 seconds so they can read it

-- 🪄 7. Smoothly fade the screen out using TweenService
local fadeTime = 1 -- Takes 1 second to fade out
local fadeInfo = TweenInfo.new(fadeTime)

local bgTween = TweenService:Create(background, fadeInfo, {BackgroundTransparency = 1})
local textTween = TweenService:Create(statusLabel, fadeInfo, {TextTransparency = 1, TextStrokeTransparency = 1})

-- 🛑 THE FIX: Find the modern UIStroke object and fade it too!
local uiStroke = statusLabel:FindFirstChildOfClass("UIStroke")
if uiStroke then
	local strokeTween = TweenService:Create(uiStroke, fadeInfo, {Transparency = 1})
	strokeTween:Play()
end

bgTween:Play()
textTween:Play()

-- Wait for the fade animation to finish
bgTween.Completed:Wait()

-- 🗑️ 8. Destroy the UI so it doesn't cause lag
loadingGui:Destroy()