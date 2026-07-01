--@title: AbilitySwitchPanel
--[[@description: Training-area ability switcher. Press T while in the training area to open a
	loadout editor: pick a slot (Q/E/R), then an owned ability to equip into it (AbilityEquipRequest).
	On its own key (T) because Q/E/R are the ability CAST binds and Q already opens the kart switcher.
	Code-built UI; live-updates from DataController. ]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local AbilityConfigs = require(Shared.Abilities)
local AbilitySlotConfig = require(Shared.Abilities.Util.AbilitySlotConfig)

local DataController = require(script.Parent.Parent.DataController)
local InteractionController = require(script.Parent.Parent.InteractionController)

local AbilitySwitchPanel = {}

local OPEN_KEY = Enum.KeyCode.T

local player = Players.LocalPlayer
local gui: ScreenGui
local slotsRow: Frame
local grid: ScrollingFrame
local inTraining = false
local activeSlot = 1

local function loadout(): { string }
	local l = DataController:Get("EquippedAbilities")
	return if type(l) == "table" then l else {}
end

local function owned(): { string }
	local o = DataController:Get("OwnedAbilities")
	return if type(o) == "table" then o else {}
end

local function refresh()
	if not gui.Enabled then
		return
	end
	local equipped = loadout()
	local width = math.clamp(#equipped, AbilitySlotConfig.DEFAULT_SLOTS, AbilitySlotConfig.MAX_SLOTS)
	activeSlot = math.clamp(activeSlot, 1, width)

	-- slot buttons (Q/E/R …)
	for _, c in slotsRow:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
	for i = 1, width do
		local id = equipped[i]
		local cfg = id and AbilityConfigs.get(id)
		local btn = Instance.new("TextButton")
		btn.Size = UDim2.fromOffset(96, 84)
		btn.BackgroundColor3 = if i == activeSlot then Color3.fromRGB(40, 48, 74) else Color3.fromRGB(22, 26, 40)
		btn.Text = ""
		btn.LayoutOrder = i
		btn.Parent = slotsRow
		Instance.new("UICorner").Parent = btn
		local stroke = Instance.new("UIStroke")
		stroke.Thickness = 2
		stroke.Color = if i == activeSlot then Color3.fromRGB(120, 220, 140) else Color3.fromRGB(60, 64, 90)
		stroke.Parent = btn
		local key = Instance.new("TextLabel")
		key.Size = UDim2.new(1, 0, 0, 18)
		key.BackgroundTransparency = 1
		key.Text = "[" .. (AbilitySlotConfig.LABELS[i] or tostring(i)) .. "]"
		key.TextColor3 = Color3.fromRGB(180, 186, 210)
		key.TextScaled = true
		key.Font = Enum.Font.GothamBold
		key.Parent = btn
		local icon = Instance.new("TextLabel")
		icon.Position = UDim2.fromScale(0, 0.22)
		icon.Size = UDim2.new(1, 0, 0.5, 0)
		icon.BackgroundTransparency = 1
		icon.Text = if cfg then cfg.Icon else "—"
		icon.TextScaled = true
		icon.Font = Enum.Font.GothamBold
		icon.Parent = btn
		local nm = Instance.new("TextLabel")
		nm.Position = UDim2.fromScale(0, 0.74)
		nm.Size = UDim2.new(1, -6, 0.24, 0)
		nm.BackgroundTransparency = 1
		nm.Text = if cfg then cfg.Name else "Empty"
		nm.TextColor3 = Color3.fromRGB(225, 225, 240)
		nm.TextScaled = true
		nm.Font = Enum.Font.GothamMedium
		nm.Parent = btn
		btn.Activated:Connect(function()
			activeSlot = i
			refresh()
		end)
	end

	-- owned ability grid
	for _, c in grid:GetChildren() do
		if c:IsA("TextButton") then
			c:Destroy()
		end
	end
	local equippedSet: { [string]: boolean } = {}
	for _, id in equipped do
		equippedSet[id] = true
	end
	for _, id in owned() do
		local cfg = AbilityConfigs.get(id)
		if not cfg or AbilityConfigs.isDisabled(id) or AbilityConfigs.isAdminOnly(id) then
			continue
		end
		local equippedHere = equipped[activeSlot] == id
		local tile = Instance.new("TextButton")
		tile.Size = UDim2.fromOffset(112, 116)
		tile.BackgroundColor3 = if equippedHere then Color3.fromRGB(40, 48, 74) else Color3.fromRGB(24, 28, 42)
		tile.Text = ""
		tile.Parent = grid
		Instance.new("UICorner").Parent = tile
		local stroke = Instance.new("UIStroke")
		stroke.Thickness = 2
		stroke.Color = if equippedSet[id] then Color3.fromRGB(120, 180, 240) else Color3.fromRGB(60, 64, 90)
		stroke.Parent = tile
		local icon = Instance.new("TextLabel")
		icon.Size = UDim2.new(1, 0, 0.52, 0)
		icon.Position = UDim2.fromScale(0, 0.06)
		icon.BackgroundTransparency = 1
		icon.Text = cfg.Icon
		icon.TextScaled = true
		icon.Font = Enum.Font.GothamBold
		icon.Parent = tile
		local nm = Instance.new("TextLabel")
		nm.Size = UDim2.new(1, -8, 0.3, 0)
		nm.Position = UDim2.fromScale(0, 0.62)
		nm.BackgroundTransparency = 1
		nm.Text = cfg.Name
		nm.TextColor3 = Color3.fromRGB(235, 235, 245)
		nm.TextScaled = true
		nm.Font = Enum.Font.GothamMedium
		nm.Parent = tile
		tile.Activated:Connect(function()
			Network:FireServer("AbilityEquipRequest", id, activeSlot)
		end)
	end
end

local function open()
	if gui.Enabled then
		return
	end
	gui.Enabled = true
	InteractionController.suppress()
	refresh()
end

local function close()
	if not gui.Enabled then
		return
	end
	gui.Enabled = false
	InteractionController.notifyClosed()
end

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "AbilitySwitchPanel"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.Enabled = false
	gui.Parent = player:WaitForChild("PlayerGui")

	local panel = Instance.new("Frame")
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	panel.Size = UDim2.fromOffset(540, 460)
	panel.BackgroundColor3 = Color3.fromRGB(14, 16, 24)
	panel.Parent = gui
	Instance.new("UICorner").Parent = panel

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, -40, 0, 44)
	title.Position = UDim2.fromOffset(20, 10)
	title.BackgroundTransparency = 1
	title.Text = "Change Ability"
	title.TextColor3 = Color3.fromRGB(255, 255, 255)
	title.TextScaled = true
	title.Font = Enum.Font.GothamBold
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Parent = panel

	local closeBtn = Instance.new("TextButton")
	closeBtn.AnchorPoint = Vector2.new(1, 0)
	closeBtn.Position = UDim2.new(1, -14, 0, 12)
	closeBtn.Size = UDim2.fromOffset(34, 34)
	closeBtn.BackgroundColor3 = Color3.fromRGB(225, 64, 64)
	closeBtn.Text = "✕"
	closeBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	closeBtn.TextScaled = true
	closeBtn.Font = Enum.Font.GothamBold
	closeBtn.Parent = panel
	Instance.new("UICorner").Parent = closeBtn
	closeBtn.Activated:Connect(close)

	slotsRow = Instance.new("Frame")
	slotsRow.Position = UDim2.fromOffset(0, 60)
	slotsRow.Size = UDim2.new(1, 0, 0, 92)
	slotsRow.BackgroundTransparency = 1
	slotsRow.Parent = panel
	local slotLayout = Instance.new("UIListLayout")
	slotLayout.FillDirection = Enum.FillDirection.Horizontal
	slotLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	slotLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	slotLayout.Padding = UDim.new(0, 12)
	slotLayout.SortOrder = Enum.SortOrder.LayoutOrder
	slotLayout.Parent = slotsRow

	local scroller = Instance.new("ScrollingFrame")
	scroller.Position = UDim2.fromOffset(0, 162)
	scroller.Size = UDim2.new(1, 0, 1, -174)
	scroller.BackgroundTransparency = 1
	scroller.BorderSizePixel = 0
	scroller.ScrollBarThickness = 6
	scroller.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroller.CanvasSize = UDim2.new()
	scroller.Parent = panel
	grid = scroller
	local g = Instance.new("UIGridLayout")
	g.CellSize = UDim2.fromOffset(112, 116)
	g.CellPadding = UDim2.fromOffset(12, 12)
	g.HorizontalAlignment = Enum.HorizontalAlignment.Center
	g.Parent = scroller
	local gpad = Instance.new("UIPadding")
	gpad.PaddingTop = UDim.new(0, 12)
	gpad.Parent = scroller
end

function AbilitySwitchPanel:Init()
	buildGui()
end

function AbilitySwitchPanel:Start()
	Network.OnClientEvent("TrainingState"):Connect(function(state)
		inTraining = state == true
		if not inTraining then
			close()
		end
	end)
	DataController:OnReady(function()
		DataController:OnChange("EquippedAbilities", refresh)
	end)
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or input.KeyCode ~= OPEN_KEY then
			return
		end
		if gui.Enabled then
			close()
		elseif inTraining then
			open()
		end
	end)
end

return AbilitySwitchPanel
