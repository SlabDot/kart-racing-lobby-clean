-- Attaches a per-brainrot BillboardGui (name, rarity, mutation, level, $/s) to
-- every Tool or Model anywhere in workspace that has a SourceFolder attribute.

local Workspace = game:GetService("Workspace")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local BrainrotConfig = require(ReplicatedStorage.Shared.Config.BrainrotConfig)
local EconomyConfig = require(ReplicatedStorage.Shared.Config.EconomyConfig)
local Format = require(ReplicatedStorage.Shared.Util.Format)

local UniversalBrainrotUI = {}

local RETRO_FONT = Font.fromName("PressStart2P", Enum.FontWeight.Bold)
local UI_SCALE = 0.75

local RARITY_INFO = {
	Secret = { color = Color3.fromRGB(0, 0, 0),       fallback = BrainrotConfig.FallbackIncome.Secret },
	Exclusive = { color = Color3.fromRGB(170, 0, 255), fallback = 50000 },
	Primordial = { color = Color3.fromRGB(255, 0, 0), fallback = BrainrotConfig.FallbackIncome.Primordial },
	Meme = { color = Color3.fromRGB(50, 255, 50),     fallback = BrainrotConfig.FallbackIncome.Meme },
	Eternal = { color = Color3.fromRGB(0, 100, 255),  fallback = BrainrotConfig.FallbackIncome.Eternal },
	Celestial = { color = Color3.fromRGB(255, 255, 0), fallback = BrainrotConfig.FallbackIncome.Celestial },
	Exotic = { color = Color3.fromRGB(0, 255, 255),   fallback = BrainrotConfig.FallbackIncome.Exotic },
	Mythic = { color = Color3.fromRGB(255, 0, 127),   fallback = BrainrotConfig.FallbackIncome.Mythic },
	Legendary = { color = Color3.fromRGB(255, 50, 0), fallback = BrainrotConfig.FallbackIncome.Legendary },
	Epic = { color = Color3.fromRGB(170, 0, 255),     fallback = BrainrotConfig.FallbackIncome.Epic },
	Rare = { color = Color3.fromRGB(255, 150, 0),     fallback = BrainrotConfig.FallbackIncome.Rare },
	Common = { color = Color3.fromRGB(220, 220, 220), fallback = BrainrotConfig.FallbackIncome.Common },
}

-- Order matters: most-specific tier first so "Mythic" is detected before "Common".
local RARITY_ORDER = {
	"Secret", "Exclusive", "Primordial", "Meme", "Eternal", "Celestial",
	"Exotic", "Mythic", "Legendary", "Epic", "Rare",
}

local function rarityFromFolder(folderName)
	for _, name in ipairs(RARITY_ORDER) do
		if string.find(folderName, name) then return name end
	end
	return "Common"
end

local function variantFromFolder(folderName, rarity)
	local stripped = string.gsub(folderName, rarity, "")
	return (string.gsub(stripped, "^%s*(.-)%s*$", "%1"))
end

local function makeLabel(parent, text, color, order, scale)
	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(1, 0, scale, 0)
	lbl.BackgroundTransparency = 1
	lbl.TextScaled = true
	lbl.FontFace = RETRO_FONT
	lbl.Text = text
	lbl.TextColor3 = color
	lbl.TextStrokeTransparency = 0
	lbl.LayoutOrder = order
	lbl.Parent = parent
	return lbl
end

local function applyVariantGradient(label, variant)
	local g = Instance.new("UIGradient")
	g.Rotation = 15
	if variant == "Rainbow" then
		g.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, Color3.fromRGB(255, 0, 0)),
			ColorSequenceKeypoint.new(0.2, Color3.fromRGB(255, 127, 0)),
			ColorSequenceKeypoint.new(0.4, Color3.fromRGB(255, 255, 0)),
			ColorSequenceKeypoint.new(0.6, Color3.fromRGB(0, 255, 0)),
			ColorSequenceKeypoint.new(0.8, Color3.fromRGB(0, 0, 255)),
			ColorSequenceKeypoint.new(1.0, Color3.fromRGB(139, 0, 255)),
		})
	elseif variant == "Galaxy" then
		g.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, Color3.fromRGB(20, 0, 60)),
			ColorSequenceKeypoint.new(0.5, Color3.fromRGB(100, 0, 200)),
			ColorSequenceKeypoint.new(1.0, Color3.fromRGB(255, 50, 150)),
		})
	elseif variant == "Magma" then
		g.Rotation = 90
		g.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, Color3.fromRGB(150, 10, 0)),
			ColorSequenceKeypoint.new(0.5, Color3.fromRGB(255, 80, 0)),
			ColorSequenceKeypoint.new(1.0, Color3.fromRGB(255, 200, 0)),
		})
	elseif variant == "Diamond" then
		g.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, Color3.fromRGB(150, 255, 255)),
			ColorSequenceKeypoint.new(0.5, Color3.fromRGB(50, 150, 255)),
			ColorSequenceKeypoint.new(1.0, Color3.fromRGB(255, 255, 255)),
		})
	elseif variant == "Gold" then
		g.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, Color3.fromRGB(200, 120, 0)),
			ColorSequenceKeypoint.new(0.5, Color3.fromRGB(255, 215, 0)),
			ColorSequenceKeypoint.new(1.0, Color3.fromRGB(255, 255, 150)),
		})
	end
	g.Parent = label
end

local function getPrimaryPart(target)
	if target:IsA("Tool") then
		return target:FindFirstChild("Handle") or target:FindFirstChildWhichIsA("BasePart")
	end
	return target.PrimaryPart or target:FindFirstChildWhichIsA("BasePart")
end

local function buildLuckyBlockUI(target, primary, sizeMult, heightMult)
	local gui = Instance.new("BillboardGui")
	gui.Name = "StatsUI"
	gui.Size = UDim2.new(6.5 * sizeMult, 0, (2 * 1.35) * sizeMult, 0)
	gui.StudsOffset = Vector3.new(0, 3 * heightMult, 0)
	gui.MaxDistance = 60
	gui.Parent = primary

	local frame = Instance.new("Frame")
	frame.Size = UDim2.new(1, 0, 1, 0)
	frame.BackgroundTransparency = 1
	frame.Parent = gui

	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Bottom
	layout.Parent = frame

	makeLabel(frame, target.Name, Color3.fromRGB(255, 255, 255), 1, 0.5)
	makeLabel(frame, "Lucky Block", Color3.fromRGB(255, 215, 0), 2, 0.5)
end

local function attachUI(target)
	if target:FindFirstChild("StatsUI", true) then return end

	local isTool = target:IsA("Tool") or target:FindFirstAncestorOfClass("Tool")
	local heightMult = isTool and 0.3 or 1.0
	local sizeMult = heightMult * UI_SCALE

	if target:GetAttribute("IsLuckyBlock") then
		local primary = getPrimaryPart(target)
		if primary then buildLuckyBlockUI(target, primary, sizeMult, heightMult) end
		return
	end

	local folder = target:GetAttribute("SourceFolder")
	if not folder then return end

	local rarity = rarityFromFolder(folder)
	local info = RARITY_INFO[rarity]
	local variant = variantFromFolder(folder, rarity)
	local level = target:GetAttribute("UpgradeLevel") or 1
	local baseIncome = target:GetAttribute("BaseIncome") or info.fallback
	local mut = BrainrotConfig.GetMutationMultiplier(folder)
	local computeIncome = function(lv) return math.floor(EconomyConfig.GetUpgradedIncome(baseIncome, mut, lv)) end

	if variant == "Rainbow" then CollectionService:AddTag(target, "Rainbow") end

	local primary = getPrimaryPart(target)
	if not primary then return end

	local requiredHeight = 3.0
	if target:IsA("Model") then
		local cf, sz = target:GetBoundingBox()
		requiredHeight = ((cf.Position.Y + sz.Y / 2) - primary.Position.Y) + 3.0
	end

	local isSpawnedOnIce = target.Parent and target.Parent.Name == "SpawnedBrainrots"
	local rows = 4
	if variant ~= "" then rows += 1 end
	if isSpawnedOnIce then rows += 1 end

	local gui = Instance.new("BillboardGui")
	gui.Name = "StatsUI"
	gui.Size = UDim2.new(6.5 * sizeMult, 0, (rows * 1.35) * sizeMult, 0)
	gui.StudsOffset = Vector3.new(0, math.max(1, requiredHeight) * heightMult, 0)
	gui.MaxDistance = 60
	gui.Parent = primary

	local frame = Instance.new("Frame")
	frame.Size = UDim2.new(1, 0, 1, 0)
	frame.BackgroundTransparency = 1
	frame.Parent = gui

	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Bottom
	layout.Parent = frame

	local scale = 1 / rows
	local order = 1

	if isSpawnedOnIce then
		local timerLabel = makeLabel(frame, "⏳ --:--", Color3.fromRGB(255, 255, 255), order, scale)
		order += 1
		local despawnTime = target:GetAttribute("DespawnTime") or (os.time() + 180)
		task.spawn(function()
			while target.Parent and target.Parent.Name == "SpawnedBrainrots" do
				local timeLeft = math.max(0, despawnTime - os.time())
				timerLabel.Text = string.format("⏳ %d:%02d", math.floor(timeLeft / 60), timeLeft % 60)
				if timeLeft <= 30 then
					timerLabel.TextColor3 = (timeLeft % 2 == 0) and Color3.fromRGB(255, 50, 50) or Color3.fromRGB(255, 255, 255)
				end
				if timeLeft <= 0 then break end
				task.wait(1)
			end
			if timerLabel then timerLabel:Destroy() end
		end)
	end

	makeLabel(frame, target.Name, Color3.fromRGB(255, 255, 255), order, scale)
	order += 1
	local rarityLabel = makeLabel(frame, rarity, info.color, order, scale)
	if rarity == "Exclusive" then
		rarityLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
		local g = Instance.new("UIGradient")
		g.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.00, Color3.fromRGB(150, 0, 255)),
			ColorSequenceKeypoint.new(0.50, Color3.fromRGB(255, 0, 200)),
			ColorSequenceKeypoint.new(1.00, Color3.fromRGB(85, 0, 255)),
		})
		g.Rotation = 45
		g.Parent = rarityLabel
	elseif rarity == "Secret" then
		rarityLabel.TextColor3 = Color3.fromRGB(0, 0, 0)
		rarityLabel.TextStrokeColor3 = Color3.fromRGB(255, 255, 255)
		rarityLabel.Size = UDim2.new(1, 0, scale * 0.6, 0)
	end
	order += 1

	if variant ~= "" then
		local label = makeLabel(frame, variant, Color3.fromRGB(255, 255, 255), order, scale)
		applyVariantGradient(label, variant)
		order += 1
	end

	local levelLabel = makeLabel(frame, "Lvl. " .. level, Color3.fromRGB(255, 255, 150), order, scale)
	order += 1
	local incomeLabel = makeLabel(frame, "$" .. Format.Number(computeIncome(level)) .. "/s", Color3.fromRGB(85, 255, 127), order, scale)

	target:GetAttributeChangedSignal("UpgradeLevel"):Connect(function()
		local newLevel = target:GetAttribute("UpgradeLevel") or 1
		levelLabel.Text = "Lvl. " .. newLevel
		incomeLabel.Text = "$" .. Format.Number(computeIncome(newLevel)) .. "/s"
	end)
end

function UniversalBrainrotUI.Init() end

function UniversalBrainrotUI.Start()
	Workspace.DescendantAdded:Connect(function(child)
		if child:IsA("Model") or child:IsA("Tool") then
			task.defer(function() attachUI(child) end)
		end
	end)
	for _, child in ipairs(Workspace:GetDescendants()) do
		if child:IsA("Model") or child:IsA("Tool") then attachUI(child) end
	end
end

return UniversalBrainrotUI
