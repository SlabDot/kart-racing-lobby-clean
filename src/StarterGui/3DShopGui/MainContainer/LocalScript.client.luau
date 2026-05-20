local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)
local MarketplaceService = game:GetService("MarketplaceService")

local player = Players.LocalPlayer
local camera = Workspace.CurrentCamera

-- 🛑 NEW GAMEPASS ID!
local MYTHIC_GAMEPASS_ID = 1823084792

-- 👇 UPDATED UI REFERENCES FOR THE NEW CONTAINER 👇
local mainContainer = script.Parent
local gui = mainContainer.Parent -- The ScreenGui (3DShopGui)

local drillGui = player:WaitForChild("PlayerGui"):WaitForChild("DrillGui", 10) 

local prevBtn = mainContainer:WaitForChild("PrevBtn")
local nextBtn = mainContainer:WaitForChild("NextBtn")
local buyBtn = mainContainer:WaitForChild("BuyBtn")
local exitBtn = mainContainer:WaitForChild("ExitBtn")

local imgLabel = mainContainer:WaitForChild("ImageLabel")
local nameText = imgLabel:WaitForChild("ItemNameText")
local priceText = imgLabel:WaitForChild("PriceText")
local strengthText = imgLabel:WaitForChild("StrengthText")
-- 👆 ------------------------------------------ 👆

local shopModel = Workspace:WaitForChild("PhysicalShop")
local prompt = shopModel:WaitForChild("Proximity"):WaitForChild("ShopPrompt")
prompt.MaxActivationDistance = 20  -- wider radius so E triggers from further away
local cameraNodes = shopModel:WaitForChild("CameraNodes")

local shopItems = {
	[1] = {name = "Starter Drill", price = 0, multi = "1x", node = cameraNodes:WaitForChild("CamNode1"), model = "DrillVehicle_BasicBit"},
	[2] = {name = "Golden Drill", price = 1500000, multi = "1.25x", node = cameraNodes:WaitForChild("CamNode2"), model = "DrillVehicle_GoldBit"},
	[3] = {name = "Diamond Drill", price = 15000000, multi = "1.5x", node = cameraNodes:WaitForChild("CamNode3"), model = "DrillVehicle_DiamondBit"},
	[4] = {name = "Magma Drill", price = 100000000, multi = "1.75x", node = cameraNodes:WaitForChild("CamNode4"), model = "DrillVehicle_MagmaBit"},
	[5] = {name = "Obsidian Drill", price = 750000000, multi = "2x", node = cameraNodes:WaitForChild("CamNode5"), model = "DrillVehicle_ObsidianBit"},
	[6] = {name = "Divine Drill", price = 5000000000, multi = "2.5x", node = cameraNodes:WaitForChild("CamNode6"), model = "DrillVehicle_HeavenlyBit"},
	[7] = {name = "Solar Drill", price = 150000000000, multi = "3.5x", node = cameraNodes:WaitForChild("CamNode7"), model = "DrillVehicle_SolarBit"},
	[8] = {name = "Crimson Drill", price = 2500000000000, multi = "5x", node = cameraNodes:WaitForChild("CamNode8"), model = "DrillVehicle_CrimsonBit"},
	[9] = {name = "Mythic Drill", price = "Gamepass", multi = "5x", node = cameraNodes:WaitForChild("CamNode9"), model = "DrillVehicle_MythicBit"}
}

local currentIndex = 1
local inShop = false

local buyEvent = Remotes.BuyPhysicalItemEvent
local equipEvent = Remotes.EquipDrillEvent

local ownedFolder = player:WaitForChild("OwnedDrills")
local equippedDrill = player:WaitForChild("EquippedDrill")

ownedFolder.ChildAdded:Connect(function()
	if inShop then updateView() end
end)
equippedDrill.Changed:Connect(function()
	if inShop then updateView() end
end)

local function formatPrice(n)
	if type(n) == "string" then return n end
	if n == 0 then return "FREE" end
	local formatted = tostring(n)
	while true do  
		formatted, k = string.gsub(formatted, "^(-?%d+)(%d%d%d)", '%1,%2')
		if k == 0 then break end
	end
	return "$" .. formatted
end

function updateView()
	local currentItem = shopItems[currentIndex]

	nameText.Text = currentItem.name
	priceText.Text = formatPrice(currentItem.price)
	strengthText.Text = "Strength: " .. currentItem.multi

	if equippedDrill.Value == currentItem.model then
		buyBtn.Text = "EQUIPPED" 
	elseif ownedFolder:FindFirstChild(currentItem.model) then
		buyBtn.Text = "EQUIP"    
	elseif currentItem.price == "Gamepass" then
		buyBtn.Text = "BUY ROBUX"
	else
		buyBtn.Text = "BUY"
	end

	local tweenInfo = TweenInfo.new(0.4, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)
	TweenService:Create(camera, tweenInfo, {CFrame = currentItem.node.CFrame}):Play()
end

-- Centralized exit so every code path that leaves the shop restores the
-- camera, the drill HUD, and the GUI visibility flags consistently.
local function exitShop()
	if not inShop then return end
	inShop = false
	gui.Enabled = false
	mainContainer.Visible = false
	if drillGui then drillGui.Enabled = true end
	camera.CameraType = Enum.CameraType.Custom
	local char = player.Character
	local humanoid = char and char:FindFirstChildOfClass("Humanoid")
	if humanoid then
		camera.CameraSubject = humanoid
	end
end

prompt.Triggered:Connect(function(triggerPlayer)
	if triggerPlayer == player and not inShop then
		inShop = true
		gui.Enabled = true
		mainContainer.Visible = true  -- ModalManager may have hidden it; restore.
		if drillGui then drillGui.Enabled = false end

		camera.CameraType = Enum.CameraType.Scriptable
		currentIndex = 1
		updateView()
	end
end)

exitBtn.MouseButton1Click:Connect(exitShop)

-- If ModalManager force-closes us (sets MainContainer.Visible=false), do the
-- full exit so the player isn't stuck staring at an empty scripted camera.
mainContainer:GetPropertyChangedSignal("Visible"):Connect(function()
	if not mainContainer.Visible and inShop then exitShop() end
end)

-- Resetting / dying / respawning while in the shop must release the camera.
-- The new character has its own Humanoid; the old subject would be invalid.
local function bindRespawnCleanup(character)
	local humanoid = character:WaitForChild("Humanoid", 5)
	if humanoid then
		humanoid.Died:Connect(exitShop)
	end
end

player.CharacterAdded:Connect(function(character)
	if inShop then exitShop() end
	bindRespawnCleanup(character)
end)
if player.Character then bindRespawnCleanup(player.Character) end

-- ─────────────────────────────────────────────────────────────────────────
-- Per-drill world prompts: walk near a drill display and press E to buy or
-- equip it directly. The display search is permissive — first child of
-- PhysicalShop whose name matches the item's model name, item name, or a
-- distinctive suffix wins.
-- ─────────────────────────────────────────────────────────────────────────

local function findDisplay(item)
	local model = item.model
	local nameKey = item.name
	local suffix = model:match("DrillVehicle_(.+)$")  -- "BasicBit", "GoldBit", ...
	for _, desc in ipairs(shopModel:GetDescendants()) do
		if desc:IsA("Model") or desc:IsA("BasePart") then
			local n = desc.Name
			if n == model or n == nameKey or (suffix and string.find(n, suffix, 1, true)) then
				return desc
			end
		end
	end
	return nil
end

local function getAnchor(display)
	if display:IsA("BasePart") then return display end
	return display.PrimaryPart or display:FindFirstChildWhichIsA("BasePart")
end

local worldPrompts = {}

local function refreshWorldPrompt(entry)
	local p, item = entry.prompt, entry.item
	if equippedDrill.Value == item.model then
		p.ActionText = "Equipped"
		p.ObjectText = item.name
		p.Enabled = false
	elseif ownedFolder:FindFirstChild(item.model) then
		p.ActionText = "Equip"
		p.ObjectText = item.name
		p.Enabled = true
	elseif item.price == "Gamepass" then
		p.ActionText = "Buy with Robux"
		p.ObjectText = item.name
		p.Enabled = true
	else
		p.ActionText = "Buy " .. formatPrice(item.price)
		p.ObjectText = item.name
		p.Enabled = true
	end
end

for _, item in pairs(shopItems) do
	local display = findDisplay(item)
	local anchor = display and getAnchor(display)
	if anchor then
		local p = Instance.new("ProximityPrompt")
		p.Name = "BuyPrompt"
		p.KeyboardKeyCode = Enum.KeyCode.E
		p.MaxActivationDistance = 12
		p.HoldDuration = 0
		p.RequiresLineOfSight = false
		p.Parent = anchor

		local entry = { prompt = p, item = item }
		table.insert(worldPrompts, entry)
		refreshWorldPrompt(entry)

		p.Triggered:Connect(function(triggerPlayer)
			if triggerPlayer ~= player then return end
			if equippedDrill.Value == item.model then return end
			if ownedFolder:FindFirstChild(item.model) then
				equipEvent:FireServer(item.model)
			elseif item.price == "Gamepass" then
				MarketplaceService:PromptGamePassPurchase(player, MYTHIC_GAMEPASS_ID)
			else
				buyEvent:FireServer(item.name, item.price, item.model)
			end
		end)
	end
end

local function refreshAllWorldPrompts()
	for _, entry in ipairs(worldPrompts) do refreshWorldPrompt(entry) end
end
ownedFolder.ChildAdded:Connect(refreshAllWorldPrompts)
equippedDrill.Changed:Connect(refreshAllWorldPrompts)

nextBtn.MouseButton1Click:Connect(function()
	currentIndex = currentIndex < #shopItems and currentIndex + 1 or 1
	updateView()
end)

prevBtn.MouseButton1Click:Connect(function()
	currentIndex = currentIndex > 1 and currentIndex - 1 or #shopItems
	updateView()
end)

buyBtn.MouseButton1Click:Connect(function()
	local item = shopItems[currentIndex]

	if buyBtn.Text == "EQUIPPED" then
		return 
	elseif buyBtn.Text == "EQUIP" then
		equipEvent:FireServer(item.model)
		buyBtn.Text = "EQUIPPED"
	elseif item.price == "Gamepass" then
		MarketplaceService:PromptGamePassPurchase(player, MYTHIC_GAMEPASS_ID)
	else
		buyEvent:FireServer(item.name, item.price, item.model)
	end
end)