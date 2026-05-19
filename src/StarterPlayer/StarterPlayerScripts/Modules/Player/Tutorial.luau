-- 6-step tutorial: zone → drill → brainrot → deposit → place → shop tour.
-- Builds its UI and floating 3D arrow on demand when StartTutorial fires.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local Tutorial = {}

local STEP_SFX_ID = "rbxassetid://130119081561391"
local pressStartFont = Font.fromName("PressStart2P", Enum.FontWeight.Bold)

local startEvent
local completeEvent

local isTutorialActive = false
local arrowTarget
local activeDrill
local isTrackingBrainrot = false
local nextClickedEvent

-- Built lazily in Start()
local gui
local textLabel
local promptFrame
local promptText
local yesBtn
local noBtn
local nextBtn
local skipBtn
local arrowModel
local arrowRoot
local arrowTail
local arrowHead
local stepSound
local camera = workspace.CurrentCamera

local function makeUICorner(parent, radius)
	local c = Instance.new("UICorner"); c.CornerRadius = radius; c.Parent = parent
end

local function buildUI()
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui")

	stepSound = Instance.new("Sound")
	stepSound.SoundId = STEP_SFX_ID
	stepSound.Volume = 0.5
	stepSound.Parent = playerGui

	gui = Instance.new("ScreenGui")
	gui.Name = "TutorialUI"
	gui.IgnoreGuiInset = true
	gui.Enabled = false
	gui.Parent = playerGui

	textLabel = Instance.new("TextLabel")
	textLabel.Size = UDim2.new(0.6, 0, 0.12, 0)
	textLabel.Position = UDim2.new(0.2, 0, 0.05, 0)
	textLabel.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
	textLabel.BackgroundTransparency = 0.2
	textLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
	textLabel.TextScaled = true
	textLabel.FontFace = pressStartFont
	textLabel.Visible = false
	textLabel.Parent = gui
	makeUICorner(textLabel, UDim.new(0, 12))

	promptFrame = Instance.new("Frame")
	promptFrame.Size = UDim2.new(0.4, 0, 0.25, 0)
	promptFrame.Position = UDim2.new(0.3, 0, 0.05, 0)
	promptFrame.BackgroundColor3 = Color3.fromRGB(40, 40, 40)
	promptFrame.Visible = false
	promptFrame.Parent = gui
	makeUICorner(promptFrame, UDim.new(0, 12))

	promptText = Instance.new("TextLabel")
	promptText.Size = UDim2.new(0.9, 0, 0.4, 0)
	promptText.Position = UDim2.new(0.05, 0, 0.1, 0)
	promptText.BackgroundTransparency = 1
	promptText.TextColor3 = Color3.fromRGB(255, 255, 255)
	promptText.TextScaled = true
	promptText.FontFace = pressStartFont
	promptText.Text = "Play the tutorial?"
	promptText.Parent = promptFrame

	local function makeBtn(name, color, pos, text)
		local b = Instance.new("TextButton")
		b.Name = name
		b.Size = UDim2.new(0.4, 0, 0.3, 0)
		b.Position = pos
		b.BackgroundColor3 = color
		b.TextColor3 = Color3.fromRGB(255, 255, 255)
		b.TextScaled = true
		b.FontFace = pressStartFont
		b.Text = text
		b.Parent = promptFrame
		makeUICorner(b, UDim.new(0, 8))
		return b
	end

	yesBtn = makeBtn("Yes", Color3.fromRGB(50, 200, 50), UDim2.new(0.05, 0, 0.6, 0), "YES")
	noBtn = makeBtn("No", Color3.fromRGB(200, 50, 50), UDim2.new(0.55, 0, 0.6, 0), "NO")

	nextBtn = Instance.new("TextButton")
	nextBtn.Size = UDim2.new(0.15, 0, 0.08, 0)
	nextBtn.Position = UDim2.new(0.425, 0, 0.2, 0)
	nextBtn.BackgroundColor3 = Color3.fromRGB(50, 150, 255)
	nextBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	nextBtn.TextScaled = true
	nextBtn.FontFace = pressStartFont
	nextBtn.Text = "NEXT >"
	nextBtn.Visible = false
	nextBtn.Parent = gui
	makeUICorner(nextBtn, UDim.new(0, 8))

	nextClickedEvent = Instance.new("BindableEvent")
	nextBtn.MouseButton1Click:Connect(function() nextClickedEvent:Fire() end)

	skipBtn = Instance.new("TextButton")
	skipBtn.Size = UDim2.new(0.1, 0, 0.05, 0)
	skipBtn.Position = UDim2.new(0.85, 0, 0.05, 0)
	skipBtn.BackgroundColor3 = Color3.fromRGB(200, 50, 50)
	skipBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	skipBtn.TextScaled = true
	skipBtn.FontFace = pressStartFont
	skipBtn.Text = "SKIP"
	skipBtn.Visible = false
	skipBtn.Parent = gui
	makeUICorner(skipBtn, UDim.new(0, 8))

	-- 3D arrow
	arrowModel = Instance.new("Model")
	arrowModel.Name = "TutorialArrow"
	arrowModel.Parent = workspace

	arrowRoot = Instance.new("Part")
	arrowRoot.Size = Vector3.new(0.1, 0.1, 0.1)
	arrowRoot.Transparency = 1
	arrowRoot.Anchored = true
	arrowRoot.CanCollide = false
	arrowRoot.Parent = arrowModel
	arrowModel.PrimaryPart = arrowRoot

	arrowTail = Instance.new("Part")
	arrowTail.Size = Vector3.new(0.8, 0.2, 2.5)
	arrowTail.Color = Color3.fromRGB(255, 255, 0)
	arrowTail.Material = Enum.Material.Neon
	arrowTail.Anchored = false
	arrowTail.CanCollide = false
	arrowTail.CFrame = arrowRoot.CFrame * CFrame.new(0, 0, 1)
	arrowTail.Transparency = 1
	arrowTail.Parent = arrowModel
	local tw = Instance.new("WeldConstraint"); tw.Part0 = arrowRoot; tw.Part1 = arrowTail; tw.Parent = arrowTail

	arrowHead = Instance.new("Part")
	arrowHead.Size = Vector3.new(1.8, 0.2, 1.8)
	arrowHead.Color = Color3.fromRGB(255, 255, 0)
	arrowHead.Material = Enum.Material.Neon
	arrowHead.Anchored = false
	arrowHead.CanCollide = false
	arrowHead.CFrame = arrowRoot.CFrame * CFrame.new(0, 0, -0.8) * CFrame.Angles(0, math.rad(45), 0)
	arrowHead.Transparency = 1
	arrowHead.Parent = arrowModel
	local hw = Instance.new("WeldConstraint"); hw.Part0 = arrowRoot; hw.Part1 = arrowHead; hw.Parent = arrowHead
end

local function setArrowVisible(visible)
	if not (arrowTail and arrowHead) then return end
	arrowTail.Transparency = visible and 0.3 or 1
	arrowHead.Transparency = visible and 0.3 or 1
end

local function showText(text, duration)
	if not isTutorialActive then return end
	textLabel.Text = text
	stepSound:Play()
	if duration > 0 then task.wait(duration) end
end

local function getNearestBrainrot(player)
	local folder = workspace:FindFirstChild("SpawnedBrainrots")
	if not folder then return nil end
	local char = player.Character
	local hrp = char and (char:FindFirstChild("HumanoidRootPart") or char.PrimaryPart)
	if not hrp then return nil end
	local minDist = math.huge
	local nearest
	for _, item in ipairs(folder:GetChildren()) do
		local dist = (hrp.Position - item:GetPivot().Position).Magnitude
		if dist < minDist then minDist = dist; nearest = item end
	end
	return nearest
end

local function countTools(player)
	local n = 0
	local bp = player:FindFirstChild("Backpack")
	if bp then for _, v in ipairs(bp:GetChildren()) do if v:IsA("Tool") then n += 1 end end end
	if player.Character then for _, v in ipairs(player.Character:GetChildren()) do if v:IsA("Tool") then n += 1 end end end
	return n
end

local function tweenCameraTo(targetPart, duration)
	if not isTutorialActive or not targetPart then return end
	camera.CameraType = Enum.CameraType.Scriptable
	local tween = TweenService:Create(camera, TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut), { CFrame = targetPart.CFrame })
	tween:Play()
	tween.Completed:Wait()
end

local function restoreCamera(player)
	camera.CameraType = Enum.CameraType.Custom
	camera.CameraSubject = player.Character and player.Character:FindFirstChild("Humanoid")
end

local function endTutorial(player)
	isTutorialActive = false
	if gui then gui:Destroy() end
	if arrowModel then arrowModel:Destroy() end
	if stepSound then stepSound:Destroy() end
	restoreCamera(player)
	if completeEvent then completeEvent:FireServer() end
end

local function startArrowLoop(player)
	RunService.RenderStepped:Connect(function()
		if not isTutorialActive then return end
		local char = player.Character
		local hrp = char and (char:FindFirstChild("HumanoidRootPart") or char.PrimaryPart)
		if not hrp then return end
		local bob = math.sin(time() * 5) * 0.5
		local arrowPos = hrp.Position + Vector3.new(0, 6 + bob, 0)

		local currentTarget
		if isTrackingBrainrot then
			local nearest = getNearestBrainrot(player)
			if nearest then currentTarget = nearest:GetPivot().Position end
		elseif arrowTarget then
			currentTarget = arrowTarget.Position
		end

		if currentTarget then
			setArrowVisible(true)
			arrowRoot.CFrame = CFrame.lookAt(arrowPos, currentTarget)
		else
			setArrowVisible(false)
		end
	end)
end

local function runSequence(player)
	local tutorialPoints = workspace:WaitForChild("TutorialPoints")
	local drillZonesFolder = workspace:WaitForChild("DrillZones")
	local vehiclesFolder = workspace:WaitForChild("SpawnedVehicles")

	gui.Enabled = true
	promptFrame.Visible = true

	local wantsTutorial
	local cy = yesBtn.MouseButton1Click:Connect(function() wantsTutorial = true end)
	local cn = noBtn.MouseButton1Click:Connect(function() wantsTutorial = false end)
	repeat task.wait() until wantsTutorial ~= nil
	cy:Disconnect(); cn:Disconnect()

	if not wantsTutorial then endTutorial(player); return end

	promptFrame.Visible = false
	textLabel.Visible = true
	skipBtn.Visible = true
	isTutorialActive = true

	-- 1. Walk into drill zone
	arrowTarget = tutorialPoints:FindFirstChild("IceArea")
	showText("Walk into the Drill Zone to spawn your drill and head toward the ice!", 0)

	local function findMyDrill()
		for _, vehicle in ipairs(vehiclesFolder:GetChildren()) do
			if vehicle:GetAttribute("Owner") == player.UserId then return vehicle end
		end
		return nil
	end

	repeat
		task.wait(0.3)
		if not isTutorialActive then return end
		activeDrill = findMyDrill()
	until activeDrill ~= nil

	-- 2. Pick up a brainrot
	showText("Great! Now drive onto the ice and pick up a Brainrot!", 0)
	arrowTarget = nil
	isTrackingBrainrot = true

	local function drillHasBrainrot(drill)
		if not drill or not drill.Parent then return false end
		local dz = drill:FindFirstChild("Dropzone", true)
		if not dz then return false end
		for _, c in ipairs(dz:GetChildren()) do
			if c:GetAttribute("SourceFolder") then return true end
		end
		return false
	end

	while isTutorialActive do
		task.wait(0.3)
		if not activeDrill or not activeDrill.Parent then activeDrill = findMyDrill() end
		if activeDrill and drillHasBrainrot(activeDrill) then break end
	end
	if not isTutorialActive then return end
	isTrackingBrainrot = false

	-- 3. Deposit
	showText("Drive back to safe zone to deposit", 0)
	local firstZone = drillZonesFolder:FindFirstChildWhichIsA("BasePart")
	if firstZone then arrowTarget = firstZone end

	local initialTools = countTools(player)
	repeat
		task.wait(0.5)
		if not isTutorialActive then return end
	until countTools(player) > initialTools

	-- 4. Place
	arrowTarget = nil
	showText("Equip the brainrot and click your Spawner to place it!", 0)
	local afterDeposit = countTools(player)
	repeat
		task.wait(0.5)
		if not isTutorialActive then return end
	until countTools(player) < afterDeposit

	-- 5/6. Shop tours
	showText("Awesome job! Let's check out the shops. Click NEXT.", 0)
	nextBtn.Visible = true
	nextClickedEvent.Event:Wait()
	nextBtn.Visible = false

	tweenCameraTo(tutorialPoints:FindFirstChild("UpgradeShopView"), 2)
	showText("You can buy more strength and speed here. Click NEXT.", 0)
	nextBtn.Visible = true
	nextClickedEvent.Event:Wait()
	nextBtn.Visible = false

	tweenCameraTo(tutorialPoints:FindFirstChild("DrillShopView"), 2)
	showText("Drill Shop: Buy powerful new drills to mine faster! Click NEXT.", 0)
	nextBtn.Visible = true
	nextClickedEvent.Event:Wait()
	nextBtn.Visible = false

	restoreCamera(player)
	showText("Thanks for playing my game :D", 4)
	endTutorial(player)
end

function Tutorial.Init()
	local TutorialEvents = ReplicatedStorage:WaitForChild("TutorialSystem")
	startEvent = TutorialEvents:WaitForChild("StartTutorial")
	completeEvent = TutorialEvents:WaitForChild("CompleteTutorial")
end

function Tutorial.Start()
	local player = Players.LocalPlayer
	buildUI()
	startArrowLoop(player)

	skipBtn.MouseButton1Click:Connect(function()
		if isTutorialActive then endTutorial(player) end
	end)

	if startEvent then
		startEvent.OnClientEvent:Connect(function()
			task.spawn(runSequence, player)
		end)
	end
end

return Tutorial
