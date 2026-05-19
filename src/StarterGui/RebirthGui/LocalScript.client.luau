local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local TweenService = game:GetService("TweenService")
local MarketplaceService = game:GetService("MarketplaceService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local player = Players.LocalPlayer
local camera = Workspace.CurrentCamera
local gui = script.Parent

-- 🔍 MAPPING TO YOUR EXACT NAMES!
local openBtn = gui:WaitForChild("OpenRebirthButton") 
local menu = gui:WaitForChild("Rebirth Menu")
local rebirthBtn = menu:WaitForChild("RebirthBtn") 
local robuxBtn = menu:WaitForChild("RebirthRobuxBtn") 

-- Progress Bar Elements
local reqContainer = menu:WaitForChild("Requirements Label")
local barBackground = reqContainer:WaitForChild("Frame")
local fillBar = barBackground:WaitForChild("Fill")
local strengthText = barBackground:WaitForChild("StrengthLabel")

-- Rewards Elements
local rewardsLabel = menu:WaitForChild("RewardsLabel")

local RebirthEvent = Remotes.RebirthEvent

-- ==========================================
-- 🔍 THE SMART AUTO-SCALING ENGINE
-- ==========================================
local BASE_WIDTH = 1920 
local BASE_HEIGHT = 1080 
local PC_MULTIPLIER = 0.9      -- 👈 Tweak for PC size
local MOBILE_MULTIPLIER = 1.8  -- 👈 Tweak for Phone size

local uiScale = menu:FindFirstChildOfClass("UIScale")
if not uiScale then
	uiScale = Instance.new("UIScale")
	uiScale.Parent = menu
end

local function getTargetScale()
	local currentWidth = camera.ViewportSize.X
	local currentHeight = camera.ViewportSize.Y
	local baseScale = math.min(currentWidth / BASE_WIDTH, currentHeight / BASE_HEIGHT)

	local isMobile = UserInputService.TouchEnabled and currentHeight < 800
	local finalScale = isMobile and (baseScale * MOBILE_MULTIPLIER) or (baseScale * PC_MULTIPLIER)

	return math.clamp(finalScale, 0.1, 2.5)
end

-- Automatically update scale if window resizes while open
camera:GetPropertyChangedSignal("ViewportSize"):Connect(function()
	if menu.Visible and not isMenuAnimating then
		uiScale.Scale = getTargetScale()
	end
end)

local isMenuAnimating = false 

-- 🧮 Calculates their ACTUAL Damage Output!
local function calculateActualStrength(level)
	return math.floor(25 * (1.0424 ^ level))
end

-- 🧮 UPGRADED: Slower exponential curve with a 250k Hard Cap!
local function calculateRebirthCost(currentRebirths)
	local calculatedCost = math.floor(100 * (1.75 ^ currentRebirths))
	return math.min(calculatedCost, 250000) 
end

-- 🧮 Number Formatter
local suffixes = {"", "k", "M", "B", "T", "Qa"}
local function formatNumber(n)
	if n < 1000 then return tostring(math.floor(n)) end
	local i = math.floor(math.log10(n) / 3)
	local suffix = suffixes[i + 1] or ""
	local value = n / (10 ^ (i * 3))
	return string.format("%.1f", value):gsub("%.0$", "") .. suffix
end

local function updateUI()
	local leaderstats = player:FindFirstChild("leaderstats")
	local upgrades = player:FindFirstChild("Upgrades")

	if leaderstats and upgrades then
		local currentRebirths = leaderstats:FindFirstChild("Rebirths") and leaderstats.Rebirths.Value or 0
		local strengthLevel = upgrades:FindFirstChild("StrengthLevel") and upgrades.StrengthLevel.Value or 1

		local currentActualStrength = calculateActualStrength(strengthLevel)
		local requiredStrength = calculateRebirthCost(currentRebirths)

		-- 1️⃣ UPDATE THE PROGRESS BAR
		local fillPercentage = math.clamp(currentActualStrength / requiredStrength, 0, 1)

		local tweenInfo = TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
		TweenService:Create(fillBar, tweenInfo, {Size = UDim2.new(fillPercentage, 0, 1, 0)}):Play()

		-- 2️⃣ UPDATE THE STRENGTH TEXT & BUTTON COLOR
		if currentActualStrength >= requiredStrength then
			strengthText.Text = "READY TO REBIRTH!"
			strengthText.TextColor3 = Color3.fromRGB(85, 255, 127) 
		else
			strengthText.Text = "NEEDS " .. formatNumber(currentActualStrength) .. "/" .. formatNumber(requiredStrength) .. " STRENGTH!"
			strengthText.TextColor3 = Color3.fromRGB(255, 255, 255) 
		end

		-- 3️⃣ DYNAMIC REWARDS TEXT
		local nextRebirth = currentRebirths + 1
		local currentMultiplier = 1 + (currentRebirths * 0.25)
		local nextMultiplier = 1 + (nextRebirth * 0.25)

		local rewardString = "Cash Multiplier: " .. currentMultiplier .. "x -> " .. nextMultiplier .. "x"

		if nextRebirth % 5 == 0 then
			rewardString = rewardString .. "\n& +1 Storage Capacity!"
		end

		rewardsLabel.Text = rewardString
	end
end

-- 🖱️ ANIMATED OPEN/CLOSE MENU LOGIC
openBtn.MouseButton1Click:Connect(function()
	if isMenuAnimating then return end 
	isMenuAnimating = true

	if not menu.Visible then
		updateUI()

		-- Calculate the perfect size right before opening
		local targetScale = getTargetScale()

		uiScale.Scale = 0
		menu.Visible = true

		-- Tween to the calculated scale instead of 1
		local openInfo = TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
		local openTween = TweenService:Create(uiScale, openInfo, {Scale = targetScale})

		openTween.Completed:Connect(function()
			isMenuAnimating = false
		end)
		openTween:Play()
	else
		local closeInfo = TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		local closeTween = TweenService:Create(uiScale, closeInfo, {Scale = 0})

		closeTween.Completed:Connect(function()
			menu.Visible = false
			isMenuAnimating = false
		end)
		closeTween:Play()
	end
end)

-- 🖱️ NORMAL REBIRTH CLICK LOGIC
rebirthBtn.MouseButton1Click:Connect(function()
	local leaderstats = player:FindFirstChild("leaderstats")
	local upgrades = player:FindFirstChild("Upgrades")

	if leaderstats and upgrades then
		local currentRebirths = leaderstats:FindFirstChild("Rebirths") and leaderstats.Rebirths.Value or 0
		local strengthLevel = upgrades:FindFirstChild("StrengthLevel") and upgrades.StrengthLevel.Value or 1

		local currentActualStrength = calculateActualStrength(strengthLevel)
		local requiredStrength = calculateRebirthCost(currentRebirths)

		if currentActualStrength >= requiredStrength then
			RebirthEvent:FireServer()
			task.wait(0.2)
			updateUI()
		else
			strengthText.Text = "NOT ENOUGH STRENGTH!"
			strengthText.TextColor3 = Color3.fromRGB(255, 50, 50)
			task.wait(1)
			updateUI()
		end
	end
end)

-- 💰 ROBUX "SKIP REBIRTH" LOGIC (✨ UPDATED ID)
robuxBtn.MouseButton1Click:Connect(function()
	local PRODUCT_ID = 3586460361
	MarketplaceService:PromptProductPurchase(player, PRODUCT_ID)
end)

task.spawn(function()
	while task.wait(0.5) do
		if menu.Visible then
			updateUI()
		end
	end
end)