local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService") -- 🚀 Brings in the animation engine!

local player = Players.LocalPlayer
local cashLabel = script.Parent

-- 🧮 THE ABBREVIATOR: Turns 1500 into 1.5k, 1000000 into 1M, etc.
local suffixes = {"", "k", "M", "B", "T", "Qa", "Qi"}
local function formatNumber(n)
	if n < 1000 then return tostring(math.floor(n)) end
	local i = math.floor(math.log10(n) / 3)
	local suffix = suffixes[i + 1] or ""
	local value = n / (10 ^ (i * 3))
	-- The gsub("%.0$", "") makes sure 1.0k just shows as 1k!
	return string.format("%.1f", value):gsub("%.0$", "") .. suffix
end

-- 1. Create a "Ghost" number to animate
local animatedCash = Instance.new("NumberValue")
animatedCash.Value = 0

-- 2. Every time the ghost number moves, update the screen!
animatedCash.Changed:Connect(function()
	-- 🌟 Instead of raw math.floor, we push the ghost number through our formatter!
	cashLabel.Text = "$ " .. formatNumber(animatedCash.Value)
end)

-- ==========================================
-- 🔄 THE LIVE UPDATE SYSTEM
-- ==========================================
local function updateCash()
	local leaderstats = player:FindFirstChild("leaderstats")
	if leaderstats and leaderstats:FindFirstChild("Cash") then
		local targetCash = leaderstats.Cash.Value

		-- 3. Set up the Animation Rules
		local tweenInfo = TweenInfo.new(
			0.5, -- Speed: Takes half a second to count up.
			Enum.EasingStyle.Quad, -- Style: Starts fast, then slows down smoothly
			Enum.EasingDirection.Out
		)

		-- 4. Tell the TweenService to animate the ghost number up to the real cash amount
		local tween = TweenService:Create(animatedCash, tweenInfo, {Value = targetCash})
		tween:Play()
	end
end

-- Wait for the game to load the player's stats
local leaderstats = player:WaitForChild("leaderstats", 10)
if leaderstats then
	local cash = leaderstats:WaitForChild("Cash", 10)
	if cash then
		-- Set their starting money instantly so it doesn't animate from 0 when they join
		animatedCash.Value = cash.Value 
		cashLabel.Text = "$ " .. formatNumber(cash.Value) -- 🌟 Formatted the starting cash!

		-- Trigger the cool animation every time they earn (or lose!) money
		cash.Changed:Connect(updateCash) 
	end
end