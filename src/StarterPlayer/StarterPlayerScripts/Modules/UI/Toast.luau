-- Stackable toast notifications. Listens on Remotes.Notification and renders a
-- short message that fades up the right edge of the screen. Used by gift,
-- daily reward, and any other service that fires Remotes.Notification.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Remotes = require(ReplicatedStorage.Shared.Remotes)

local Toast = {}

local LIFETIME = 3.5
local SLIDE_IN = TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local FADE_OUT = TweenInfo.new(0.4, Enum.EasingStyle.Sine, Enum.EasingDirection.In)

local screenGui
local stack -- Frame holding all active toasts in a UIListLayout

local function buildContainer()
	local player = Players.LocalPlayer
	local pg = player:WaitForChild("PlayerGui")
	local old = pg:FindFirstChild("ToastGui")
	if old then old:Destroy() end

	screenGui = Instance.new("ScreenGui")
	screenGui.Name = "ToastGui"
	screenGui.ResetOnSpawn = false
	screenGui.IgnoreGuiInset = true
	screenGui.DisplayOrder = 50
	screenGui.Parent = pg

	stack = Instance.new("Frame")
	stack.AnchorPoint = Vector2.new(1, 0)
	stack.Position = UDim2.new(1, -20, 0, 80)
	stack.Size = UDim2.new(0, 320, 0, 0)
	stack.AutomaticSize = Enum.AutomaticSize.Y
	stack.BackgroundTransparency = 1
	stack.Parent = screenGui

	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 6)
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Right
	layout.Parent = stack
end

local nextOrder = 0
local function pushToast(text, color)
	if not stack then return end
	nextOrder += 1

	local frame = Instance.new("Frame")
	frame.Size = UDim2.new(1, 0, 0, 40)
	frame.BackgroundColor3 = color or Color3.fromRGB(28, 32, 40)
	frame.BackgroundTransparency = 0.05
	frame.BorderSizePixel = 0
	frame.LayoutOrder = nextOrder
	frame.Position = UDim2.new(1, 350, 0, 0)  -- slide in from the right
	frame.Parent = stack

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = frame

	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(0, 0, 0)
	stroke.Transparency = 0.6
	stroke.Thickness = 1
	stroke.Parent = frame

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 12)
	pad.PaddingRight = UDim.new(0, 12)
	pad.PaddingTop = UDim.new(0, 6)
	pad.PaddingBottom = UDim.new(0, 6)
	pad.Parent = frame

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.new(1, 0, 1, 0)
	label.Text = tostring(text)
	label.TextColor3 = Color3.fromRGB(240, 245, 255)
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Center
	label.TextWrapped = true
	label.Font = Enum.Font.GothamMedium
	label.TextSize = 13
	label.Parent = frame

	TweenService:Create(frame, SLIDE_IN, { Position = UDim2.new(0, 0, 0, 0) }):Play()

	task.delay(LIFETIME, function()
		if not frame.Parent then return end
		local fadeFrame = TweenService:Create(frame, FADE_OUT, { BackgroundTransparency = 1 })
		local fadeLabel = TweenService:Create(label, FADE_OUT, { TextTransparency = 1 })
		local fadeStroke = TweenService:Create(stroke, FADE_OUT, { Transparency = 1 })
		fadeFrame:Play() fadeLabel:Play() fadeStroke:Play()
		fadeFrame.Completed:Connect(function() frame:Destroy() end)
	end)
end

function Toast.Init() end

function Toast.Start()
	buildContainer()
	Remotes.Notification.OnClientEvent:Connect(function(text, color)
		pushToast(text, typeof(color) == "Color3" and color or nil)
	end)
end

return Toast
