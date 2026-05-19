local TweenService = game:GetService("TweenService")

-- 🎛️ The Animation Settings
local hoverInfo = TweenInfo.new(0.15, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local pressInfo = TweenInfo.new(0.05, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

-- 🪄 The function that injects the magic into a single button
local function applyJuice(button)
	if button:FindFirstChild("UIScale") then return end

	-- Create the main scaler for the button
	local uiScale = Instance.new("UIScale")
	uiScale.Scale = 1
	uiScale.Parent = button

	-- 🧠 THE TARGETED FIX: Find ONLY your specific stat texts by their exact names!
	local textScales = {}
	for _, child in ipairs(button:GetDescendants()) do
		if child.Name == "CurrentStatText" or child.Name == "NextStatText" then
			local tScale = Instance.new("UIScale")
			tScale.Scale = 1
			tScale.Parent = child
			table.insert(textScales, tScale)
		end
	end

	-- Helper function for Hovering (Uses Hover Tween)
	local function tweenHover(targetScale)
		TweenService:Create(uiScale, hoverInfo, {Scale = targetScale}):Play()

		-- Apply the exact mathematical opposite to the stat text!
		for _, tScale in ipairs(textScales) do
			TweenService:Create(tScale, hoverInfo, {Scale = 1 / targetScale}):Play()
		end
	end

	-- Helper function for Clicking (Uses Press Tween)
	local function tweenPress(targetScale)
		TweenService:Create(uiScale, pressInfo, {Scale = targetScale}):Play()

		for _, tScale in ipairs(textScales) do
			TweenService:Create(tScale, pressInfo, {Scale = 1 / targetScale}):Play()
		end
	end

	-- 1. Hover In (Grow slightly)
	button.MouseEnter:Connect(function()
		tweenHover(1.05)
	end)

	-- 2. Hover Out (Return to normal)
	button.MouseLeave:Connect(function()
		tweenHover(1)
	end)

	-- 3. Click Down (Shrink inward)
	button.MouseButton1Down:Connect(function()
		tweenPress(0.9)
	end)

	-- 4. Release Click (Pop back up to hover size)
	button.MouseButton1Up:Connect(function()
		tweenHover(1.05)
	end)
end

-- 🔍 Scan the entire Shop Frame and add juice to ANY button it finds!
for _, element in ipairs(script.Parent:GetDescendants()) do
	if element:IsA("TextButton") or element:IsA("ImageButton") then
		applyJuice(element)
	end
end