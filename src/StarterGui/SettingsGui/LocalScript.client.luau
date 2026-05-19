local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local SoundService = game:GetService("SoundService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService") 

local player = Players.LocalPlayer
local gui = script.Parent
local menu = gui:WaitForChild("SettingsMenu")
local openBtn = gui:WaitForChild("OpenSettingsBtn")

-- UIScale is normally attached by the UIScaler module (frames tagged "AutoScaledUI").
-- If the tag isn't there, create one ourselves so the rest of this script still works.
local uiScale = menu:WaitForChild("UIScale", 3) or Instance.new("UIScale", menu)
local isMenuAnimating = false 

-- 🎛️ FIND OUR UI ELEMENTS
local toggles = {
	FastMode = menu:WaitForChild("FastModeBtn"),
	Overhead = menu:WaitForChild("OverheadBtn")
}

local sliders = {
	Music = menu:WaitForChild("MusicSlider"),
	SFX = menu:WaitForChild("SFXSlider")
}

-- 💾 DEFAULT SETTINGS
local settings = {
	FastMode = false,
	Overhead = true 
}

-- 🔊 SETUP SOUND GROUPS
local musicGroup = SoundService:FindFirstChild("MusicGroup") or Instance.new("SoundGroup", SoundService)
musicGroup.Name = "MusicGroup"
musicGroup.Volume = 0.75 

local sfxGroup = SoundService:FindFirstChild("SFXGroup") or Instance.new("SoundGroup", SoundService)
sfxGroup.Name = "SFXGroup"
sfxGroup.Volume = 0.75

-- ==========================================
-- 🎚️ THE SLIDER ENGINE
-- ==========================================
local function setupSlider(sliderFrame, audioGroup, startVolume)
	local fill = sliderFrame:WaitForChild("Fill")
	local percentText = sliderFrame:WaitForChild("PercentText")
	local isDragging = false

	local initialFill = math.clamp(startVolume / 1.5, 0, 1)
	fill.Size = UDim2.new(initialFill, 0, 1, 0)
	percentText.Text = math.floor(initialFill * 150) .. "%"

	sliderFrame.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			isDragging = true
		end
	end)

	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			isDragging = false
		end
	end)

	UserInputService.InputChanged:Connect(function(input)
		if isDragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			local sliderX = sliderFrame.AbsolutePosition.X
			local sliderWidth = sliderFrame.AbsoluteSize.X
			local mouseX = input.Position.X

			local visualPercent = math.clamp((mouseX - sliderX) / sliderWidth, 0, 1)
			fill.Size = UDim2.new(visualPercent, 0, 1, 0)

			local textPercent = math.floor(visualPercent * 150)
			percentText.Text = textPercent .. "%"
			audioGroup.Volume = visualPercent * 1.5
		end
	end)
end

setupSlider(sliders.Music, musicGroup, musicGroup.Volume)
setupSlider(sliders.SFX, sfxGroup, sfxGroup.Volume)

-- ==========================================
-- 🔘 THE TOGGLE BUTTONS
-- ==========================================
local function updateToggles()
	toggles.FastMode.Text = "Fast Mode: " .. (settings.FastMode and "ON" or "OFF")
	toggles.FastMode.BackgroundColor3 = settings.FastMode and Color3.fromRGB(85, 255, 127) or Color3.fromRGB(255, 85, 85)

	toggles.Overhead.Text = "Overhead: " .. (settings.Overhead and "FULL" or "NAME ONLY")
	toggles.Overhead.BackgroundColor3 = settings.Overhead and Color3.fromRGB(85, 255, 127) or Color3.fromRGB(255, 170, 0)
end

-- 🖱️ ANIMATED OPEN/CLOSE MENU LOGIC
openBtn.MouseButton1Click:Connect(function()
	if isMenuAnimating then return end 
	isMenuAnimating = true

	-- We get the "Target" scale that the Universal Scaler already calculated
	local targetScale = uiScale.Scale 

	if not menu.Visible then
		-- 🌟 OPENING ANIMATION
		uiScale.Scale = 0
		menu.Visible = true

		local openInfo = TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
		-- We tween back to whatever scale the Master Script says is perfect!
		local openTween = TweenService:Create(uiScale, openInfo, {Scale = targetScale})

		openTween.Completed:Connect(function()
			isMenuAnimating = false
		end)
		openTween:Play()
	else
		-- 💨 CLOSING ANIMATION
		local closeInfo = TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		local closeTween = TweenService:Create(uiScale, closeInfo, {Scale = 0})

		closeTween.Completed:Connect(function()
			menu.Visible = false
			-- Reset the scale so the Universal Scaler can manage it while closed
			uiScale.Scale = targetScale 
			isMenuAnimating = false
		end)
		closeTween:Play()
	end
end)

-- (Rest of your toggle logic...)
toggles.FastMode.MouseButton1Click:Connect(function()
	settings.FastMode = not settings.FastMode
	player:SetAttribute("FastMode", settings.FastMode)
	updateToggles()
end)

toggles.Overhead.MouseButton1Click:Connect(function()
	settings.Overhead = not settings.Overhead
	updateToggles()
end)

task.spawn(function()
	while task.wait(0.5) do
		for _, otherPlayer in ipairs(Players:GetPlayers()) do
			local char = otherPlayer.Character
			local head = char and char:FindFirstChild("Head")
			local overhead = head and head:FindFirstChild("OverheadUI")

			if overhead then
				local frame = overhead:FindFirstChild("Frame")
				if frame then
					local strengthLbl = frame:FindFirstChild("StrengthLabel")
					local moneyLbl = frame:FindFirstChild("MoneyLabel")

					if strengthLbl then strengthLbl.Visible = settings.Overhead end
					if moneyLbl then moneyLbl.Visible = settings.Overhead end
				end
			end
		end
	end
end)

updateToggles()