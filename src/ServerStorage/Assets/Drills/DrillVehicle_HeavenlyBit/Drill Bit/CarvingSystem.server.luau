local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local SoundService = game:GetService("SoundService")

local localPlayer = Players.LocalPlayer
local sfxGroup = SoundService:WaitForChild("SFXGroup", 5)

local function getVehicleOwner()
	local current = script.Parent
	while current and current ~= workspace do
		local ownerId = current:GetAttribute("Owner")
		if ownerId then return ownerId end
		current = current.Parent
	end
	return nil
end

task.wait(0.1)

if getVehicleOwner() ~= localPlayer.UserId then
	script.Enabled = false
	return 
end

local drillBit = script.Parent
local vehicle = drillBit:FindFirstAncestorOfClass("Model")
local drillTip = drillBit:WaitForChild("DrillTip")
local iceParticles = drillTip:WaitForChild("IceParticles")

local carveBoxSize = Vector3.new(8, 8, 8) 

-- Highlight Setup
local iceHighlight = Instance.new("Highlight")
iceHighlight.Name = "ActiveMiningGlow"
iceHighlight.FillColor = Color3.fromRGB(255, 255, 255)
iceHighlight.FillTransparency = 0.5
iceHighlight.OutlineColor = Color3.fromRGB(255, 255, 255)
iceHighlight.OutlineTransparency = 0
iceHighlight.Adornee = nil 
iceHighlight.Parent = script 

-- UI Setup
local masterHealthGui = Instance.new("BillboardGui")
masterHealthGui.Name = "MasterHealthBar"
masterHealthGui.Size = UDim2.new(8, 0, 2.5, 0) 
masterHealthGui.StudsOffset = Vector3.new(0, 8, 0) 
masterHealthGui.AlwaysOnTop = true
masterHealthGui.Enabled = false
masterHealthGui.Parent = drillBit 

local healthText = Instance.new("TextLabel")
healthText.Name = "HealthText" -- Fixed: Ensure name matches for reference
healthText.Parent = masterHealthGui
healthText.Size = UDim2.new(1, 0, 0.6, 0)
healthText.BackgroundTransparency = 1
healthText.TextScaled = true
healthText.TextColor3 = Color3.fromRGB(255, 255, 255)
healthText.FontFace = Font.fromName("PressStart2P", Enum.FontWeight.Bold)
healthText.Text = ""

local bgFrame = Instance.new("Frame")
bgFrame.Size = UDim2.new(1, 0, 0.3, 0) 
bgFrame.Position = UDim2.new(0, 0, 0.7, 0) 
bgFrame.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
bgFrame.BorderSizePixel = 0
bgFrame.Parent = masterHealthGui

local fillFrame = Instance.new("Frame")
fillFrame.Name = "Fill"
fillFrame.Size = UDim2.new(1, 0, 1, 0) 
fillFrame.BackgroundColor3 = Color3.fromRGB(85, 255, 127) 
fillFrame.BorderSizePixel = 0
fillFrame.Parent = bgFrame

local function formatNumber(n)
	if n < 1000 then return tostring(math.floor(n)) end
	local suffixes = {"", "k", "M", "B", "T", "Qa"}
	local i = math.floor(math.log10(n) / 3)
	local value = n / (10 ^ (i * 3))
	return string.format("%.1f", value):gsub("%.0$", "") .. (suffixes[i + 1] or "")
end

local function breakIce(iceBlock)
	local shadow = iceBlock:FindFirstChild("CollisionShadow")
	if shadow then shadow:Destroy() end

	iceBlock.Transparency = 1
	iceBlock.CanCollide = false
	iceBlock:SetAttribute("Broken", true) 

	masterHealthGui.Enabled = false
	iceHighlight.Adornee = nil 

	local breakSound = Instance.new("Sound")
	breakSound.SoundId = "rbxassetid://130119081561391" 
	if sfxGroup then breakSound.SoundGroup = sfxGroup end
	breakSound.Volume = 3 
	breakSound.Parent = SoundService 
	breakSound:Play()
	Debris:AddItem(breakSound, 2)
end

-- Main Loop
local lockedTarget = nil

RunService.Stepped:Connect(function(_, dt)
	local mechanicalTipPos = drillTip.WorldPosition
	local nearbyParts = workspace:GetPartBoundsInBox(CFrame.new(mechanicalTipPos), carveBoxSize)

	local hittingIce = false
	local currentTarget = nil

	-- 1. Locked Target Validation
	if lockedTarget and not lockedTarget:GetAttribute("Broken") then
		local found = false
		for _, p in ipairs(nearbyParts) do
			if p == lockedTarget or (p.Name == "CollisionShadow" and p.Parent == lockedTarget) then
				found = true; break
			end
		end
		if found then
			currentTarget = lockedTarget
			hittingIce = true
		else
			lockedTarget = nil
		end
	end

	-- 2. Find Closest Target
	if not hittingIce then
		local closestDist = math.huge
		for _, part in ipairs(nearbyParts) do
			local actualPart = (part.Name == "CollisionShadow") and part.Parent or part
			if string.find(actualPart.Name, "IceChunk") and not actualPart:GetAttribute("Broken") then
				local dist = (actualPart.Position - mechanicalTipPos).Magnitude
				if dist < closestDist then
					closestDist = dist
					lockedTarget = actualPart
					currentTarget = actualPart
					hittingIce = true
				end
			end
		end
	end

	-- 3. Damage Processing
	if hittingIce and currentTarget then
		local currentHealth = currentTarget:GetAttribute("Health")
		local maxHealth = currentTarget:GetAttribute("MaxHealth") or 50

		-- Strength Calculation
		local finalDamage = 25
		local upgrades = localPlayer:FindFirstChild("Upgrades")
		if upgrades then
			local lvl = upgrades:FindFirstChild("StrengthLevel")
			local mul = upgrades:FindFirstChild("DrillMultiplier")
			if lvl then finalDamage = math.floor(25 * (1.0424 ^ lvl.Value)) end
			if mul then finalDamage = math.floor(finalDamage * mul.Value) end
		end

		-- RESTORED: Insta-kill logic
		if finalDamage >= maxHealth then
			breakIce(currentTarget)
			lockedTarget = nil
			return
		end

		-- Normal Mining Logic
		if not currentTarget:GetAttribute("OrigYSize") then
			currentTarget:SetAttribute("OrigYSize", currentTarget.Size.Y)
			currentTarget:SetAttribute("BaseYPos", currentTarget.Position.Y - (currentTarget.Size.Y / 2))

			local shadow = Instance.new("Part")
			shadow.Name = "CollisionShadow"
			shadow.Size = currentTarget.Size
			shadow.CFrame = currentTarget.CFrame
			shadow.Transparency = 1
			shadow.CanCollide = true
			shadow.Anchored = true
			shadow.Parent = currentTarget
			currentTarget.CanCollide = false
		end

		local damage = finalDamage * dt
		local newHealth = math.max(0, currentHealth - damage)
		currentTarget:SetAttribute("Health", newHealth)

		-- Update UI Text (Fixed)
		healthText.Text = formatNumber(math.ceil(newHealth)) .. " / " .. formatNumber(maxHealth)

		local healthPercent = math.clamp(newHealth / maxHealth, 0.01, 1)
		fillFrame.Size = UDim2.new(healthPercent, 0, 1, 0)

		masterHealthGui.Adornee = currentTarget
		masterHealthGui.Enabled = true
		iceHighlight.Adornee = currentTarget 

		-- Shrink logic
		local origY = currentTarget:GetAttribute("OrigYSize")
		local bottomY = currentTarget:GetAttribute("BaseYPos")
		local newSizeY = origY * healthPercent
		currentTarget.Size = Vector3.new(currentTarget.Size.X, newSizeY, currentTarget.Size.Z)
		currentTarget.Position = Vector3.new(currentTarget.Position.X, bottomY + (newSizeY/2), currentTarget.Position.Z)

		if newHealth <= 0 then
			breakIce(currentTarget)
			lockedTarget = nil
		end
		vehicle:SetAttribute("Carving", true)
	else
		iceHighlight.Adornee = nil
		masterHealthGui.Enabled = false
		vehicle:SetAttribute("Carving", false)
	end

	-- Particles
	local touchingParts = workspace:GetPartBoundsInRadius(drillTip.WorldPosition, 3)
	local isTouching = false
	for _, p in ipairs(touchingParts) do
		local check = (p.Name == "CollisionShadow") and p.Parent or p
		if string.find(check.Name, "IceChunk") and not check:GetAttribute("Broken") then
			isTouching = true; break
		end
	end
	iceParticles.Enabled = isTouching and not (localPlayer:GetAttribute("FastMode") == true)
end)