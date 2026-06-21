--@title: LobbyShopController
--[[@description: Lobby Shop + Inventory (one tabbed panel). Shop tab: buy listed items/
	crates for Volts. Inventory tab: your owned items with rarity + value; open crates,
	use consumables, sell for Volts. Opened by HUD buttons (next to Quests) or the Q prompt
	at a shop kiosk (InteractionController actions "shop"/"inventory"). Reads the replicated
	Inventory + Coins via DataController; crate opens play a reveal. Code-built UI. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local ItemConfig = require(Config.ItemConfig)
local ItemShopConfig = require(Config.ItemShopConfig)

local DataController = require(script.Parent.DataController)
local InteractionController = require(script.Parent.InteractionController)

local LobbyShopController = {}

local player = Players.LocalPlayer
local gui: ScreenGui
local grid: ScrollingFrame
local voltsLabel: TextLabel
local shopTabBtn: TextButton
local invTabBtn: TextButton
local currentTab = "shop"

local ACCENT = Color3.fromRGB(120, 90, 255)
local GOLD = Color3.fromRGB(240, 210, 90)

local function volts(): number
	return tonumber(DataController:Get("Coins")) or 0
end

-- One item card: icon, name, rarity stroke, a value/qty line, and up to two action buttons.
local function makeTile(itemId: string, item, sub: string, actions: { { text: string, color: Color3, enabled: boolean, fn: () -> () } })
	local tile = Instance.new("Frame")
	tile.Size = UDim2.fromOffset(150, 180)
	tile.BackgroundColor3 = Color3.fromRGB(24, 28, 42)
	tile.BorderSizePixel = 0
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = tile
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 2
	stroke.Color = ItemConfig.rarityColor(item.rarity)
	stroke.Parent = tile

	local icon = Instance.new("TextLabel")
	icon.Size = UDim2.new(1, 0, 0, 54)
	icon.Position = UDim2.fromOffset(0, 8)
	icon.BackgroundTransparency = 1
	icon.Text = item.icon
	icon.TextScaled = true
	icon.Parent = tile

	local name = Instance.new("TextLabel")
	name.Size = UDim2.new(1, -12, 0, 20)
	name.Position = UDim2.fromOffset(6, 62)
	name.BackgroundTransparency = 1
	name.Text = item.name
	name.TextColor3 = Color3.fromRGB(235, 235, 245)
	name.TextScaled = true
	name.Font = Enum.Font.GothamBold
	name.Parent = tile

	local subLabel = Instance.new("TextLabel")
	subLabel.Size = UDim2.new(1, -12, 0, 16)
	subLabel.Position = UDim2.fromOffset(6, 84)
	subLabel.BackgroundTransparency = 1
	subLabel.Text = sub
	subLabel.TextColor3 = GOLD
	subLabel.TextScaled = true
	subLabel.Font = Enum.Font.Gotham
	subLabel.Parent = tile

	for i, a in actions do
		local btn = Instance.new("TextButton")
		btn.Size = UDim2.new(1, -16, 0, 30)
		btn.Position = UDim2.new(0, 8, 1, -8 - (#actions - i + 1) * 34)
		btn.BackgroundColor3 = if a.enabled then a.color else Color3.fromRGB(60, 64, 78)
		btn.AutoButtonColor = a.enabled
		btn.Active = a.enabled
		btn.Text = a.text
		btn.TextColor3 = Color3.fromRGB(255, 255, 255)
		btn.TextScaled = true
		btn.Font = Enum.Font.GothamBold
		btn.Parent = tile
		local bc = Instance.new("UICorner")
		bc.CornerRadius = UDim.new(0, 7)
		bc.Parent = btn
		local pad = Instance.new("UIPadding")
		pad.PaddingTop = UDim.new(0, 6)
		pad.PaddingBottom = UDim.new(0, 6)
		pad.Parent = btn
		if a.enabled then
			btn.Activated:Connect(a.fn)
		end
	end

	tile.Parent = grid
end

local function clearGrid()
	-- Destroy tiles + the empty-state label, but keep the UIGridLayout / UIPadding
	-- (not GuiObjects, so excluded).
	for _, c in grid:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
end

local function populateShop()
	for _, listing in ItemShopConfig.Listings do
		local item = ItemConfig.get(listing.itemId)
		if item then
			local canAfford = volts() >= listing.cost
			makeTile(listing.itemId, item, `{listing.cost} ⚡`, {
				{
					text = if canAfford then "Buy" else "Need ⚡",
					color = ACCENT,
					enabled = canAfford,
					fn = function()
						Network:FireServer("ShopBuyRequest", listing.itemId)
					end,
				},
			})
		end
	end
end

local function populateInventory()
	local inv = DataController:Get("Inventory")
	if type(inv) ~= "table" then
		inv = {}
	end
	local any = false
	for itemId, qty in inv do
		local item = ItemConfig.get(itemId)
		if item and qty > 0 then
			any = true
			local actions = {}
			if item.kind == "crate" then
				table.insert(actions, {
					text = "Open",
					color = GOLD,
					enabled = true,
					fn = function()
						Network:FireServer("CrateOpenRequest", itemId)
					end,
				})
			elseif item.kind == "consumable" then
				table.insert(actions, {
					text = "Use",
					color = Color3.fromRGB(80, 180, 120),
					enabled = true,
					fn = function()
						Network:FireServer("ItemUseRequest", itemId)
					end,
				})
			end
			if item.value > 0 then
				local payout = math.floor(item.value * ItemShopConfig.SellRate)
				table.insert(actions, {
					text = `Sell {payout}⚡`,
					color = Color3.fromRGB(200, 90, 90),
					enabled = true,
					fn = function()
						Network:FireServer("ShopSellRequest", itemId)
					end,
				})
			end
			makeTile(itemId, item, `x{qty}  •  {item.rarity}`, actions)
		end
	end
	if not any then
		local empty = Instance.new("TextLabel")
		empty.Size = UDim2.fromOffset(300, 40)
		empty.BackgroundTransparency = 1
		empty.Text = "Empty — buy a crate in the Shop!"
		empty.TextColor3 = Color3.fromRGB(170, 175, 190)
		empty.TextScaled = true
		empty.Font = Enum.Font.Gotham
		empty.Parent = grid
	end
end

local function populate()
	if not gui.Enabled then
		return
	end
	voltsLabel.Text = `⚡ {volts()}`
	clearGrid()
	shopTabBtn.BackgroundColor3 = if currentTab == "shop" then ACCENT else Color3.fromRGB(34, 38, 56)
	invTabBtn.BackgroundColor3 = if currentTab == "inventory" then ACCENT else Color3.fromRGB(34, 38, 56)
	if currentTab == "shop" then
		populateShop()
	else
		populateInventory()
	end
end

local function openTab(tab: string)
	currentTab = tab
	gui.Enabled = true
	populate()
end

local function close()
	gui.Enabled = false
	InteractionController.notifyClosed()
end

-- Centered reveal when a crate is opened.
local function revealItem(itemId: string, qty: number)
	local item = ItemConfig.get(itemId)
	if not item then
		return
	end
	local overlay = Instance.new("Frame")
	overlay.Size = UDim2.fromScale(1, 1)
	overlay.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	overlay.BackgroundTransparency = 0.4
	overlay.ZIndex = 10
	overlay.Parent = gui
	local card = Instance.new("Frame")
	card.AnchorPoint = Vector2.new(0.5, 0.5)
	card.Position = UDim2.fromScale(0.5, 0.5)
	card.Size = UDim2.fromOffset(240, 260)
	card.BackgroundColor3 = Color3.fromRGB(20, 24, 36)
	card.ZIndex = 11
	card.Parent = overlay
	local cc = Instance.new("UICorner")
	cc.CornerRadius = UDim.new(0, 16)
	cc.Parent = card
	local cs = Instance.new("UIStroke")
	cs.Thickness = 3
	cs.Color = ItemConfig.rarityColor(item.rarity)
	cs.Parent = card
	local function lbl(text, y, h, color, font)
		local l = Instance.new("TextLabel")
		l.Size = UDim2.new(1, -20, 0, h)
		l.Position = UDim2.fromOffset(10, y)
		l.BackgroundTransparency = 1
		l.Text = text
		l.TextColor3 = color
		l.TextScaled = true
		l.Font = font
		l.ZIndex = 12
		l.Parent = card
		return l
	end
	lbl("You got", 16, 20, Color3.fromRGB(190, 195, 210), Enum.Font.Gotham)
	lbl(item.icon, 44, 90, Color3.fromRGB(255, 255, 255), Enum.Font.GothamBold)
	lbl(`{item.name}{if qty > 1 then ` x{qty}` else ""}`, 144, 26, Color3.fromRGB(255, 255, 255), Enum.Font.GothamBold)
	lbl(item.rarity, 176, 18, ItemConfig.rarityColor(item.rarity), Enum.Font.GothamMedium)
	local ok = Instance.new("TextButton")
	ok.AnchorPoint = Vector2.new(0.5, 1)
	ok.Position = UDim2.new(0.5, 0, 1, -14)
	ok.Size = UDim2.fromOffset(180, 38)
	ok.BackgroundColor3 = ACCENT
	ok.Text = "Nice!"
	ok.TextColor3 = Color3.fromRGB(255, 255, 255)
	ok.TextScaled = true
	ok.Font = Enum.Font.GothamBold
	ok.ZIndex = 12
	ok.Parent = card
	local oc = Instance.new("UICorner")
	oc.CornerRadius = UDim.new(0, 8)
	oc.Parent = ok
	ok.Activated:Connect(function()
		overlay:Destroy()
	end)
	task.delay(4, function()
		if overlay.Parent then
			overlay:Destroy()
		end
	end)
end

local function buildGui()
	gui = Instance.new("ScreenGui")
	gui.Name = "LobbyShop"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.Enabled = false
	gui.Parent = player:WaitForChild("PlayerGui")

	local panel = Instance.new("Frame")
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	panel.Size = UDim2.fromOffset(620, 460)
	panel.BackgroundColor3 = Color3.fromRGB(14, 16, 24)
	panel.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 16)
	corner.Parent = panel

	voltsLabel = Instance.new("TextLabel")
	voltsLabel.Position = UDim2.fromOffset(20, 14)
	voltsLabel.Size = UDim2.fromOffset(160, 28)
	voltsLabel.BackgroundTransparency = 1
	voltsLabel.Text = "⚡ 0"
	voltsLabel.TextColor3 = GOLD
	voltsLabel.TextXAlignment = Enum.TextXAlignment.Left
	voltsLabel.TextScaled = true
	voltsLabel.Font = Enum.Font.GothamBold
	voltsLabel.Parent = panel

	local function tab(text: string, x: number, id: string): TextButton
		local b = Instance.new("TextButton")
		b.AnchorPoint = Vector2.new(0.5, 0)
		b.Position = UDim2.new(0.5, x, 0, 12)
		b.Size = UDim2.fromOffset(130, 32)
		b.BackgroundColor3 = Color3.fromRGB(34, 38, 56)
		b.Text = text
		b.TextColor3 = Color3.fromRGB(255, 255, 255)
		b.TextScaled = true
		b.Font = Enum.Font.GothamBold
		b.Parent = panel
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 8)
		c.Parent = b
		b.Activated:Connect(function()
			openTab(id)
		end)
		return b
	end
	shopTabBtn = tab("🛒 Shop", -70, "shop")
	invTabBtn = tab("🎒 Inventory", 72, "inventory")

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
	local cc = Instance.new("UICorner")
	cc.CornerRadius = UDim.new(0, 8)
	cc.Parent = closeBtn
	closeBtn.Activated:Connect(close)

	grid = Instance.new("ScrollingFrame")
	grid.Position = UDim2.fromOffset(0, 56)
	grid.Size = UDim2.new(1, 0, 1, -56)
	grid.BackgroundTransparency = 1
	grid.BorderSizePixel = 0
	grid.ScrollBarThickness = 6
	grid.AutomaticCanvasSize = Enum.AutomaticSize.Y
	grid.CanvasSize = UDim2.new()
	grid.Parent = panel
	local layout = Instance.new("UIGridLayout")
	layout.CellSize = UDim2.fromOffset(150, 180)
	layout.CellPadding = UDim2.fromOffset(16, 16)
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.Parent = grid
	local gpad = Instance.new("UIPadding")
	gpad.PaddingTop = UDim.new(0, 14)
	gpad.PaddingBottom = UDim.new(0, 14)
	gpad.Parent = grid
end

local function buildHud()
	local hud = Instance.new("ScreenGui")
	hud.Name = "ShopButtons"
	hud.ResetOnSpawn = false
	hud.Parent = player:WaitForChild("PlayerGui")
	local function button(text: string, x: number, id: string)
		local b = Instance.new("TextButton")
		b.AnchorPoint = Vector2.new(0, 1)
		b.Position = UDim2.new(0, x, 1, -18)
		b.Size = UDim2.fromOffset(132, 40)
		b.BackgroundColor3 = Color3.fromRGB(26, 30, 46)
		b.Text = text
		b.TextColor3 = Color3.fromRGB(235, 235, 245)
		b.TextScaled = true
		b.Font = Enum.Font.GothamBold
		b.Parent = hud
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 10)
		c.Parent = b
		local p = Instance.new("UIPadding")
		p.PaddingTop = UDim.new(0, 8)
		p.PaddingBottom = UDim.new(0, 8)
		p.Parent = b
		b.Activated:Connect(function()
			if gui.Enabled and currentTab == id then
				close()
			else
				openTab(id)
			end
		end)
	end
	-- To the right of the Quests button (which sits at x=18, width 132).
	button("🛒 Shop", 160, "shop")
	button("🎒 Items", 302, "inventory")
end

function LobbyShopController:Init()
	buildGui()
	buildHud()
	InteractionController.registerPanel("shop", function()
		openTab("shop")
	end)
	InteractionController.registerPanel("inventory", function()
		openTab("inventory")
	end)
end

function LobbyShopController:Start()
	Network.OnClientEvent("InventoryResult"):Connect(function(action, ok, _reason, extra)
		if ok and action == "open" and type(extra) == "table" and extra.itemId then
			revealItem(extra.itemId, extra.qty or 1)
		end
		populate()
	end)
	Network.OnClientEvent("ShopResult"):Connect(function()
		populate()
	end)
	DataController:OnReady(function()
		DataController:OnChange("Inventory", populate)
		DataController:OnChange("Coins", populate)
	end)
end

return LobbyShopController
