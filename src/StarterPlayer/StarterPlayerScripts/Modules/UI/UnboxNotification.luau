-- Pops up an arcade-style label when a lucky block unboxes server-side.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local UnboxNotification = {}

local RARITY_COLORS = {
	Common = Color3.fromRGB(200, 200, 200), Rare = Color3.fromRGB(85, 255, 127),
	Epic = Color3.fromRGB(170, 85, 255), Legendary = Color3.fromRGB(255, 170, 0),
	Mythic = Color3.fromRGB(255, 85, 85), Exotic = Color3.fromRGB(85, 255, 255),
	Celestial = Color3.fromRGB(255, 255, 127), Eternal = Color3.fromRGB(255, 85, 255),
	Primordial = Color3.fromRGB(80, 80, 80), Meme = Color3.fromRGB(255, 120, 200),
	Secret = Color3.fromRGB(255, 0, 0),
}

local ARCADE_FONT = Font.fromName("PressStart2P", Enum.FontWeight.Regular)

local function show(itemName, rarity, mutation)
	local player = Players.LocalPlayer
	local gui = player:WaitForChild("PlayerGui")
	local notifGui = gui:FindFirstChild("UnboxNotifGui")
	if not notifGui then
		notifGui = Instance.new("ScreenGui")
		notifGui.Name = "UnboxNotifGui"
		notifGui.Parent = gui
	end

	local text = "[" .. rarity .. "] " .. itemName
	if mutation then text = text .. " (" .. mutation .. ")" end

	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, 0, 0.1, 0)
	label.Position = UDim2.new(0, 0, 0.75, 0)
	label.BackgroundTransparency = 1
	label.FontFace = ARCADE_FONT
	label.Text = text
	label.TextColor3 = RARITY_COLORS[rarity] or Color3.fromRGB(255, 255, 255)
	label.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
	label.TextStrokeTransparency = 0
	label.TextScaled = true

	local uiScale = Instance.new("UIScale")
	uiScale.Scale = 0
	uiScale.Parent = label
	label.Parent = notifGui

	local sfx = Instance.new("Sound")
	sfx.SoundId = "rbxassetid://2865227271"
	sfx.Volume = 1
	sfx.Parent = label
	sfx:Play()

	TweenService:Create(uiScale, TweenInfo.new(0.5, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()

	task.delay(3, function()
		local fade = TweenService:Create(label, TweenInfo.new(0.5), { TextTransparency = 1, TextStrokeTransparency = 1 })
		fade:Play()
		fade.Completed:Connect(function() label:Destroy() end)
	end)
end

function UnboxNotification.Init() end

function UnboxNotification.Start()
	Remotes.UnboxNotifEvent.OnClientEvent:Connect(show)
end

return UnboxNotification
