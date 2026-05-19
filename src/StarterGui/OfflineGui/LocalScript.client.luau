local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local RunService = game:GetService("RunService") 

local offlineEvent = Remotes.OfflineEarningsEvent

local frame = script.Parent:WaitForChild("MainFrame") 
local cashLabel = frame:WaitForChild("CashLabel") 
local claimButton = frame:WaitForChild("ClaimButton") 

-- 🛠️ Create the Layout Engine inside the main label
local layout = cashLabel:FindFirstChild("UIListLayout") or Instance.new("UIListLayout")
layout.FillDirection = Enum.FillDirection.Horizontal
layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
layout.VerticalAlignment = Enum.VerticalAlignment.Center
layout.SortOrder = Enum.SortOrder.LayoutOrder
layout.Parent = cashLabel

-- 🔢 Number Formatter
local suffixes = {"", "k", "M", "B", "T", "Qa"}
local function formatNumber(n)
	if n < 1000 then return tostring(n) end
	local i = math.floor(math.log10(n) / 3)
	local suffix = suffixes[i + 1] or ""
	local value = n / (10 ^ (i * 3))
	return string.format("%.1f", value):gsub("%.0$", "") .. suffix
end

local isAnimating = false
local letterLabels = {}

-- 🪄 THE TRUE JIGGLE ENGINE
local function startJiggleAnimation(textString)
	-- 1. Clear out any old letters
	for _, child in ipairs(cashLabel:GetChildren()) do
		if child:IsA("Frame") then child:Destroy() end
	end
	table.clear(letterLabels)

	cashLabel.Text = "" 
	local fontSize = cashLabel.AbsoluteSize.Y * 0.7 

	-- 2. Chop the string and create a bouncy clone for every character
	for i = 1, #textString do
		local char = textString:sub(i, i)

		local wrapper = Instance.new("Frame")
		wrapper.BackgroundTransparency = 1
		wrapper.Size = UDim2.new(0, 0, 1, 0)
		wrapper.AutomaticSize = Enum.AutomaticSize.X
		wrapper.LayoutOrder = i
		wrapper.Parent = cashLabel

		local letter = cashLabel:Clone()
		letter:ClearAllChildren()
		letter.Name = "Letter"
		letter.Text = char
		letter.TextScaled = false
		letter.TextSize = fontSize
		letter.Size = UDim2.new(0, 0, 1, 0)
		letter.AutomaticSize = Enum.AutomaticSize.X
		letter.Position = UDim2.new(0, 0, 0, 0)
		letter.Parent = wrapper

		-- ✨ NEW: ADD WHITE OUTLINE (UIStroke)
		local stroke = Instance.new("UIStroke")
		stroke.Color = Color3.fromRGB(255, 255, 255) -- Pure White
		stroke.Thickness = 3 -- Adjust this if you want it thicker/thinner!
		stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual
		stroke.Parent = letter

		table.insert(letterLabels, letter)
	end

	isAnimating = true
end

-- 🔄 THE ANIMATION LOOP
RunService.RenderStepped:Connect(function()
	if not isAnimating then return end

	local t = tick() * 12 
	for i, label in ipairs(letterLabels) do
		local bounce = math.sin(t + i) * 10 
		local wobble = math.cos(t + i) * 15 

		label.Position = UDim2.new(0, 0, 0, bounce)
		label.Rotation = wobble
	end
end)

-- 📡 Listen for the Server
offlineEvent.OnClientEvent:Connect(function(cashEarned)
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	while playerGui:FindFirstChild("LoadingScreen") do
		task.wait(0.5)
	end

	task.wait(1)

	local moneyString = "$" .. formatNumber(cashEarned)
	frame.Visible = true 
	startJiggleAnimation(moneyString)
end)

-- ❌ Close Button
claimButton.MouseButton1Click:Connect(function()
	frame.Visible = false
	isAnimating = false 
end)