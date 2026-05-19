local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local workspace = game:GetService("Workspace")
local TweenService = game:GetService("TweenService")
local SoundService = game:GetService("SoundService")

local player = Players.LocalPlayer
local shopGui = script.Parent
local mainFrame = shopGui:WaitForChild("MainShopFrame")

-- 🎵 SOUND SETUP
local openSound = Instance.new("Sound")
openSound.Name = "ShopOpenSound"
openSound.SoundId = "rbxassetid://88144489314003" 
openSound.Volume = 0.5
openSound.Parent = SoundService 

-- 🛑 CONFIGURATION
local shopCenter = workspace:WaitForChild("ShopModel"):WaitForChild("ShopCenter")
local activationDistance = 15 
local isMenuOpen = false

-- 🎞️ TWEEN SETTINGS
local hiddenPos = UDim2.new(0.5, 0, 1.5, 0) -- Off-screen bottom
local visiblePos = UDim2.new(0.5, 0, 0.5, 0) -- Centered

-- Setup initial state
shopGui.Enabled = true 
mainFrame.Position = hiddenPos
mainFrame.Visible = false -- 👈 FIX: Tell the game it starts invisible!

local function openShop()
	isMenuOpen = true

	-- 🔊 PLAY THE SOUND!
	openSound:Play()

	mainFrame.Visible = true -- 👈 FIX: Turn it on before sliding it up
	mainFrame:TweenPosition(visiblePos, "Out", "Back", 0.5, true)
end

local function closeShop()
	isMenuOpen = false
	mainFrame:TweenPosition(hiddenPos, "In", "Quad", 0.3, true)

	-- 👈 FIX: Wait for the slide down to finish, then turn visibility off
	task.delay(0.3, function()
		if not isMenuOpen then
			mainFrame.Visible = false
		end
	end)
end

RunService.Heartbeat:Connect(function()
	local character = player.Character
	if not character or not character:FindFirstChild("HumanoidRootPart") then return end

	local distance = (character.HumanoidRootPart.Position - shopCenter.Position).Magnitude

	if distance <= activationDistance and not isMenuOpen then
		openShop()
	elseif distance > activationDistance and isMenuOpen then
		closeShop()
	end
end)