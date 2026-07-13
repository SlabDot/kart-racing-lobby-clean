--@title: BackpackController
--[[@description: Code-built backpack panel: a floating header strip (🎒 + blurb) over a grid of
	dark item slots — filled slots show the item icon + ×count and act on click (open crate / use
	consumable / sell), the rest render as empty slots. Replaces the old shop-grid backpack view.
	Opened by the lobby hotbar's Backpack button; reads the replicated Inventory via DataController and
	talks to ShopService/InventoryService over the existing remotes. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local ItemConfig = require(Config.ItemConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local InteractionController = require(Controllers.InteractionController)
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))

local BackpackController = {}

local player = Players.LocalPlayer

local SLOT = 150
local PAD = 16
local COLS = 6
local MIN_SLOTS = 12

local PANEL_BG = Color3.fromRGB(8, 10, 16)
local SLOT_BG = Color3.fromRGB(14, 17, 27)

local screen: ScreenGui
local container: Frame
local grid: ScrollingFrame

local function clearGrid()
	for _, c in grid:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
end

local function actFor(itemId: string, item)
	if item.kind == "crate" then
		Network:FireServer("CrateOpenRequest", itemId)
	elseif item.kind == "consumable" then
		Network:FireServer("ItemUseRequest", itemId)
	else
		Network:FireServer("ShopSellRequest", itemId)
	end
end

local function makeSlot(): Frame
	local slot = Instance.new("Frame")
	slot.Name = "Slot"
	slot.BackgroundColor3 = SLOT_BG
	slot.BackgroundTransparency = 0.25
	slot.BorderSizePixel = 0
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 16)
	corner.Parent = slot
	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(255, 255, 255)
	stroke.Transparency = 0.9
	stroke.Thickness = 1
	stroke.Parent = slot
	return slot
end

local function fillSlot(slot: Frame, itemId: string, item, qty: number)
	local stroke = slot:FindFirstChildWhichIsA("UIStroke")
	if stroke then
		stroke.Color = ItemConfig.rarityColor(item.rarity)
		stroke.Transparency = 0.25
		stroke.Thickness = 2
	end

	local icon = Instance.new("TextLabel")
	icon.Name = "Icon"
	icon.AnchorPoint = Vector2.new(0.5, 0.5)
	icon.Position = UDim2.fromScale(0.5, 0.44)
	icon.Size = UDim2.fromScale(0.66, 0.66)
	icon.BackgroundTransparency = 1
	icon.Text = item.icon
	icon.TextScaled = true
	icon.Font = Enum.Font.GothamBold
	icon.Parent = slot

	local count = Instance.new("TextLabel")
	count.Name = "Count"
	count.AnchorPoint = Vector2.new(0.5, 1)
	count.Position = UDim2.fromScale(0.5, 0.97)
	count.Size = UDim2.fromScale(0.7, 0.26)
	count.BackgroundTransparency = 1
	count.Text = "×" .. qty
	count.TextColor3 = Color3.fromRGB(255, 255, 255)
	count.TextScaled = true
	count.Font = Enum.Font.GothamBold
	count.Parent = slot
	local cstroke = Instance.new("UIStroke")
	cstroke.Color = Color3.fromRGB(0, 0, 0)
	cstroke.Thickness = 2
	cstroke.Transparency = 0.35
	cstroke.Parent = count

	local hit = Instance.new("TextButton")
	hit.Name = "Hit"
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.ZIndex = 5
	hit.Parent = slot
	UIAnim.bindButton(hit)
	hit.Activated:Connect(function()
		actFor(itemId, item)
	end)
end

local function paint()
	clearGrid()
	local inv = DataController:Get("Inventory")
	if type(inv) ~= "table" then
		inv = {}
	end

	local entries: { { id: string, item: any, qty: number } } = {}
	for itemId, qty in inv do
		local item = ItemConfig.get(itemId)
		if item and qty > 0 then
			table.insert(entries, { id = itemId, item = item, qty = qty })
		end
	end
	table.sort(entries, function(a, b)
		local ra = (ItemConfig.Rarities[a.item.rarity] or {}).order or 0
		local rb = (ItemConfig.Rarities[b.item.rarity] or {}).order or 0
		if ra ~= rb then
			return ra > rb
		end
		return a.item.name < b.item.name
	end)

	local total = math.max(MIN_SLOTS, math.ceil(#entries / COLS) * COLS)
	for i = 1, total do
		local slot = makeSlot()
		local e = entries[i]
		if e then
			fillSlot(slot, e.id, e.item, e.qty)
		end
		slot.Parent = grid
	end
end

local function buildGui()
	screen = Instance.new("ScreenGui")
	screen.Name = "BackpackUI"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.DisplayOrder = 3
	screen.Enabled = false
	screen.Parent = player:WaitForChild("PlayerGui")

	-- Click-outside-to-close backdrop.
	local backdrop = Instance.new("TextButton")
	backdrop.Name = "Backdrop"
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.BackgroundTransparency = 1
	backdrop.Text = ""
	backdrop.Parent = screen
	backdrop.Activated:Connect(function()
		BackpackController.Close()
	end)

	local width = COLS * SLOT + (COLS - 1) * PAD
	container = Instance.new("Frame")
	container.Name = "Container"
	container.AnchorPoint = Vector2.new(0.5, 0.5)
	container.Position = UDim2.fromScale(0.5, 0.46)
	container.Size = UDim2.fromOffset(width, 470)
	container.BackgroundTransparency = 1
	container.Parent = screen

	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Position = UDim2.fromOffset(0, 0)
	header.Size = UDim2.new(1, -120, 0, 110)
	header.BackgroundColor3 = PANEL_BG
	header.BackgroundTransparency = 0.2
	header.Parent = container
	local hc = Instance.new("UICorner")
	hc.CornerRadius = UDim.new(0, 18)
	hc.Parent = header

	local emoji = Instance.new("TextLabel")
	emoji.Size = UDim2.fromOffset(64, 64)
	emoji.Position = UDim2.fromOffset(22, 22)
	emoji.BackgroundTransparency = 1
	emoji.Text = "🎒"
	emoji.TextScaled = true
	emoji.Font = Enum.Font.GothamBold
	emoji.Parent = header

	local title = Instance.new("TextLabel")
	title.Position = UDim2.fromOffset(96, 16)
	title.Size = UDim2.new(1, -110, 0, 46)
	title.BackgroundTransparency = 1
	title.Text = "Backpack"
	title.TextColor3 = Color3.fromRGB(255, 255, 255)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextScaled = true
	title.Font = Enum.Font.GothamBold
	title.Parent = header

	local sub = Instance.new("TextLabel")
	sub.Position = UDim2.fromOffset(96, 62)
	sub.Size = UDim2.new(1, -110, 0, 34)
	sub.BackgroundTransparency = 1
	sub.Text = "All your extra loot lives here — open crates and cash in cosmetics for Volts."
	sub.TextColor3 = Color3.fromRGB(170, 178, 198)
	sub.TextXAlignment = Enum.TextXAlignment.Left
	sub.TextYAlignment = Enum.TextYAlignment.Top
	sub.TextWrapped = true
	sub.TextScaled = true
	sub.Font = Enum.Font.GothamMedium
	sub.Parent = header

	local close = Instance.new("TextButton")
	close.Name = "Close"
	close.AnchorPoint = Vector2.new(1, 0)
	close.Position = UDim2.new(1, 0, 0, 14)
	close.Size = UDim2.fromOffset(96, 64)
	close.BackgroundColor3 = Color3.fromRGB(225, 64, 64)
	close.Text = "✕"
	close.TextColor3 = Color3.fromRGB(255, 255, 255)
	close.TextScaled = true
	close.Font = Enum.Font.GothamBold
	close.Parent = container
	local cc = Instance.new("UICorner")
	cc.CornerRadius = UDim.new(0, 14)
	cc.Parent = close
	local cpad = Instance.new("UIPadding")
	cpad.PaddingTop = UDim.new(0, 16)
	cpad.PaddingBottom = UDim.new(0, 16)
	cpad.Parent = close
	UIAnim.bindButton(close)
	close.Activated:Connect(function()
		BackpackController.Close()
	end)

	grid = Instance.new("ScrollingFrame")
	grid.Name = "Grid"
	grid.Position = UDim2.fromOffset(0, 134)
	grid.Size = UDim2.new(1, 0, 1, -134)
	grid.BackgroundTransparency = 1
	grid.BorderSizePixel = 0
	grid.ScrollBarThickness = 6
	grid.ScrollBarImageTransparency = 0.4
	grid.AutomaticCanvasSize = Enum.AutomaticSize.Y
	grid.CanvasSize = UDim2.new()
	grid.Parent = container
	local layout = Instance.new("UIGridLayout")
	layout.CellSize = UDim2.fromOffset(SLOT, SLOT)
	layout.CellPadding = UDim2.fromOffset(PAD, PAD)
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Left
	layout.Parent = grid
end

-- PUBLIC

function BackpackController.IsOpen(): boolean
	return screen ~= nil and screen.Enabled
end

function BackpackController.Open()
	if not screen then
		return
	end
	paint()
	screen.Enabled = true
	UIAnim.riseIn(container)
	InteractionController.suppress()
end

function BackpackController.Close()
	if not screen or not screen.Enabled then
		return
	end
	InteractionController.notifyClosed()
	-- Sink the panel out, then disable the screen once it settles (a re-open cancels the hide).
	UIAnim.sinkOut(container, nil, function()
		if screen then
			screen.Enabled = false
		end
	end)
end

function BackpackController:Init()
	buildGui()
	UI.register("BackpackUI", "manual") -- force-hidden when a karting context starts
end

function BackpackController:Start()
	Network.OnClientEvent("InventoryResult"):Connect(function()
		if BackpackController.IsOpen() then
			paint()
		end
	end)
	DataController:OnReady(function()
		DataController:OnChange("Inventory", function()
			if BackpackController.IsOpen() then
				paint()
			end
		end)
	end)
end

return BackpackController
