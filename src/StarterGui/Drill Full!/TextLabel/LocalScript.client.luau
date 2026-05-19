local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local TweenService = game:GetService("TweenService")

local drillFullEvent = Remotes.DrillFullEvent
local textLabel = script.Parent

-- Safely find the main ScreenGui
local screenGui = textLabel:FindFirstAncestorWhichIsA("ScreenGui")

-- Auto-create a UIScale
local uiScale = textLabel:FindFirstChildWhichIsA("UIScale")
if not uiScale then
	uiScale = Instance.new("UIScale")
	uiScale.Parent = textLabel
end

-- Start it completely shrunk and invisible
uiScale.Scale = 0
if screenGui then screenGui.Enabled = false end

local debounce = false

-- ⚙️ TWEEN SETTINGS
local popInInfo = TweenInfo.new(0.4, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local popOutInfo = TweenInfo.new(0.3, Enum.EasingStyle.Sine, Enum.EasingDirection.In)

drillFullEvent.OnClientEvent:Connect(function()
	if debounce then return end
	debounce = true

	-- Turn the GUI on, but keep the text shrunk at 0
	if screenGui then screenGui.Enabled = true end
	uiScale.Scale = 0 

	-- 💥 POP IN!
	local tweenIn = TweenService:Create(uiScale, popInInfo, {Scale = 1})
	tweenIn:Play()

	-- 🫨 THE SHAKY EFFECT!
	local originalRotation = textLabel.Rotation
	local shakeDuration = 2.5 -- How long it stays on screen
	local endTime = tick() + shakeDuration

	-- Rapidly jitter the rotation back and forth to create "panic"
	while tick() < endTime do
		textLabel.Rotation = originalRotation + math.random(-8, 8)
		task.wait(0.04) -- Super fast updates for maximum jitter
	end

	-- Snap it back to perfectly straight before it shrinks away
	textLabel.Rotation = originalRotation

	-- 💨 SHRINK OUT!
	local tweenOut = TweenService:Create(uiScale, popOutInfo, {Scale = 0})
	tweenOut:Play()

	tweenOut.Completed:Wait()
	if screenGui then screenGui.Enabled = false end

	debounce = false
end)