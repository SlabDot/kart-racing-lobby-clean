local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local player = Players.LocalPlayer
local shopFrame = script.Parent 

-- 📞 Connections
local buyEvent = Remotes.BuyUpgrade

-- 🔊 The physical sound
local cashSound = shopFrame:WaitForChild("CashSound")

-- ==========================================
-- 🌟 1. THE MATH & FORMATTERS
-- ==========================================

local suffixes = {"", "k", "M", "B", "T", "Qa", "Qi"}
local function formatNumber(n)
	if n < 1000 then return tostring(n) end
	local i = math.floor(math.log10(n) / 3)
	local suffix = suffixes[i + 1] or ""
	local value = n / (10 ^ (i * 3))
	return string.format("%.1f", value):gsub("%.0$", "") .. suffix
end

-- Strength Cost Calculation
local function calculateStrengthCost(currentLevel, amountToBuy)
	local totalCost = 0
	for i = 0, amountToBuy - 1 do
		totalCost += math.floor(200 * (1.07 ^ (currentLevel + i)))
	end
	return totalCost
end

-- Strength Damage Calculation
local function calculateDamage(currentLevel)
	return math.floor(25 * (1.0424 ^ currentLevel))
end

-- ==========================================
-- 🔄 2. THE UI UPDATER
-- ==========================================

local function updateShopPrices()
	local speedLvl = 0
	local actualSpeed = 15 -- Starting Speed
	local strengthLvl = 0

	-- 🔍 Fetch Player Data
	if player:FindFirstChild("Upgrades") then
		if player.Upgrades:FindFirstChild("DrillSpeed") then
			actualSpeed = player.Upgrades.DrillSpeed.Value
			speedLvl = math.clamp(actualSpeed - 15, 0, 35) 
		end
		if player.Upgrades:FindFirstChild("StrengthLevel") then
			strengthLvl = player.Upgrades.StrengthLevel.Value
		end
	end

	-- === 🟩 UPDATE SPEED BUTTON (+1 Only) ===
	local btnSpeed1 = shopFrame:FindFirstChild("+1 Speed")
	if btnSpeed1 then 
		local priceLabel = btnSpeed1:FindFirstChild("TextLabel") or btnSpeed1:FindFirstChild("TextBox")
		local currentText = shopFrame:FindFirstChild("+1SpeedCurrentText")
		local nextText = shopFrame:FindFirstChild("+1SpeedNextText")

		if actualSpeed >= 50 then
			-- MAXED
			if priceLabel then priceLabel.Text = "MAXED" end
			if nextText then nextText.Text = "MAX" end
			btnSpeed1.Active = false
		else
			-- 🧮 NEW PRICE TABLE: Smoothly curves to exactly 20 Billion!
			local speedPrices = {
				25000,         -- Upgrade 1  (Speed 16)
				75000,         -- Upgrade 2  (Speed 17)
				250000,        -- Upgrade 3  (Speed 18)
				750000,        -- Upgrade 4  (Speed 19)
				2000000,       -- Upgrade 5  (Speed 20)
				5000000,       -- Upgrade 6  (Speed 21)
				12000000,      -- Upgrade 7  (Speed 22)
				25000000,      -- Upgrade 8  (Speed 23)
				50000000,      -- Upgrade 9  (Speed 24)
				100000000,     -- Upgrade 10 (Speed 25)
				200000000,     -- Upgrade 11 (Speed 26)
				350000000,     -- Upgrade 12 (Speed 27)
				550000000,     -- Upgrade 13 (Speed 28)
				750000000,     -- Upgrade 14 (Speed 29)
				1000000000,    -- Upgrade 15 (Speed 30 - 1B)
				1250000000,    -- Upgrade 16 (Speed 31 - 1.25B)
				1500000000,    -- Upgrade 17 (Speed 32 - 1.5B)
				1800000000,    -- Upgrade 18 (Speed 33 - 1.8B)
				2250000000,    -- Upgrade 19 (Speed 34 - 2.25B)
				2750000000,    -- Upgrade 20 (Speed 35 - 2.75B)
				3250000000,    -- Upgrade 21 (Speed 36 - 3.25B)
				3750000000,    -- Upgrade 22 (Speed 37 - 3.75B)
				4500000000,    -- Upgrade 23 (Speed 38 - 4.5B)
				5250000000,    -- Upgrade 24 (Speed 39 - 5.25B)
				6000000000,    -- Upgrade 25 (Speed 40 - 6B)
				7000000000,    -- Upgrade 26 (Speed 41 - 7B)
				8000000000,    -- Upgrade 27 (Speed 42 - 8B)
				9000000000,    -- Upgrade 28 (Speed 43 - 9B)
				10000000000,   -- Upgrade 29 (Speed 44 - 10B)
				11500000000,   -- Upgrade 30 (Speed 45 - 11.5B)
				13000000000,   -- Upgrade 31 (Speed 46 - 13B)
				14500000000,   -- Upgrade 32 (Speed 47 - 14.5B)
				16000000000,   -- Upgrade 33 (Speed 48 - 16B)
				18000000000,   -- Upgrade 34 (Speed 49 - 18B)
				20000000000    -- Upgrade 35 (Speed 50 - 20B)
			}

			local speedCost = speedPrices[speedLvl + 1] or 20000000000

			if priceLabel then priceLabel.Text = "$" .. formatNumber(speedCost) end
			if nextText then nextText.Text = actualSpeed + 1 end
			btnSpeed1.Active = true
		end
		if currentText then currentText.Text = actualSpeed end
	end

	-- === 🟥 UPDATE STRENGTH BUTTONS (+1 and +10) ===
	local currentDamage = calculateDamage(strengthLvl)

	-- +1 Strength
	local btnStr1 = shopFrame:FindFirstChild("+1 Strength")
	if btnStr1 then
		local priceLabel = btnStr1:FindFirstChild("TextLabel") or btnStr1:FindFirstChild("TextBox")
		if priceLabel then priceLabel.Text = "$" .. formatNumber(calculateStrengthCost(strengthLvl, 1)) end

		local curLabel = shopFrame:FindFirstChild("+1StrengthCurrentText")
		local nxtLabel = shopFrame:FindFirstChild("+1StrengthNextText")
		if curLabel then curLabel.Text = formatNumber(currentDamage) end
		if nxtLabel then nxtLabel.Text = formatNumber(calculateDamage(strengthLvl + 1)) end
	end

	-- +10 Strength
	local btnStr10 = shopFrame:FindFirstChild("+10 Strength")
	if btnStr10 then
		local priceLabel = btnStr10:FindFirstChild("TextLabel") or btnStr10:FindFirstChild("TextBox")
		if priceLabel then priceLabel.Text = "$" .. formatNumber(calculateStrengthCost(strengthLvl, 10)) end

		local curLabel = shopFrame:FindFirstChild("+10StrengthCurrentText")
		local nxtLabel = shopFrame:FindFirstChild("+10StrengthNextText")
		if curLabel then curLabel.Text = formatNumber(currentDamage) end
		if nxtLabel then nxtLabel.Text = formatNumber(calculateDamage(strengthLvl + 10)) end
	end
end

-- ==========================================
-- 🎧 3. LISTENERS & EVENTS
-- ==========================================

updateShopPrices()

-- Sync with Data Changes
local upgrades = player:WaitForChild("Upgrades", 10)
if upgrades then
	upgrades.DrillSpeed.Changed:Connect(function()
		updateShopPrices()
		cashSound:Play()
	end)
	upgrades.StrengthLevel.Changed:Connect(function()
		updateShopPrices()
		cashSound:Play()
	end)
end

-- Button Clicks
if shopFrame:FindFirstChild("+1 Speed") then
	shopFrame["+1 Speed"].MouseButton1Click:Connect(function() buyEvent:FireServer("Speed", 1) end)
end
if shopFrame:FindFirstChild("+1 Strength") then
	shopFrame["+1 Strength"].MouseButton1Click:Connect(function() buyEvent:FireServer("Strength", 1) end)
end
if shopFrame:FindFirstChild("+10 Strength") then
	shopFrame["+10 Strength"].MouseButton1Click:Connect(function() buyEvent:FireServer("Strength", 10) end)
end