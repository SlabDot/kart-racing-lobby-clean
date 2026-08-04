--@title: BackpackController
--[[@description: Drives the authored StarterGui.LobbyUI.BackpackPanel: a grid of item slots filled
	from the replicated Inventory — filled slots show the item icon + ×count and act on click (open
	crate / use consumable / sell), the rest render as empty. The header search box filters by item
	name. Registered with MenuManager as "Backpack" in the "panel" group (hotbar button, the X close
	key, or a sibling panel opening all drive it). Reads via DataController and talks to ShopService/
	InventoryService over the existing remotes. Layout lives in Studio; this fills + wires it. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local ItemConfig = require(Config.ItemConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local ItemDetailController = require(script.Parent.ItemDetailController)
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local UI = require(SharedUI:WaitForChild("UI"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))

local BackpackController = {}

local MIN_SLOTS = 28 -- the authored grid is 7 wide; 4 full rows

local panel: Frame? -- LobbyUI.BackpackPanel; the shared ScreenGui stays Enabled, this drives Visible
local holder: Frame?
local grid: ScrollingFrame?
local slotTemplate: Frame?
local searchBox: TextBox?
local filter = ""

local function pathTo(root: Instance?, ...): any
	local node: any = root
	for _, name in { ... } do
		if not node then
			return nil
		end
		node = node:FindFirstChild(name)
	end
	return node
end

-- The authored slot ships two states differing only in stroke brightness: Selected reads as a lit
-- slot (a held item), Unselected as a dim empty one.
local function stateFrame(slot: Frame, filled: boolean): Frame
	local on = slot:FindFirstChild(if filled then "Selected" else "Unselected") :: Frame
	local off = slot:FindFirstChild(if filled then "Unselected" else "Selected") :: Frame
	on.Visible = true
	off.Visible = false
	return on
end

local function fillSlot(face: Frame, itemId: string, item, qty: number)
	-- The authored Selected/Unselected states already carry the ring (Selected opaque, Unselected
	-- dimmed); just tint it for rarity and leave its authored ScaledSize thickness alone.
	local stroke = face:FindFirstChildWhichIsA("UIStroke")
	if stroke then
		stroke.Color = ItemConfig.rarityColor(item.rarity)
	end

	-- Items carry emoji icons, not asset ids, so the authored ImageLabel becomes the emoji's frame.
	local glyph = Instance.new("TextLabel")
	glyph.Name = "Glyph"
	glyph.Size = UDim2.fromScale(1, 1)
	glyph.BackgroundTransparency = 1
	glyph.Text = item.icon
	glyph.TextScaled = true
	glyph.Font = Enum.Font.GothamBold
	glyph.Parent = face:FindFirstChild("ItemIcon")

	local count = Instance.new("TextLabel")
	count.Name = "Count"
	count.AnchorPoint = Vector2.new(0.5, 1)
	count.Position = UDim2.fromScale(0.5, 0.97)
	count.Size = UDim2.fromScale(0.7, 0.24)
	count.BackgroundTransparency = 1
	count.Text = "×" .. qty
	count.TextColor3 = Color3.fromRGB(255, 255, 255)
	count.TextScaled = true
	count.Font = Enum.Font.GothamBold
	count.ZIndex = 4
	count.Visible = qty > 1
	count.Parent = face
	local cstroke = Instance.new("UIStroke")
	cstroke.Color = Color3.fromRGB(0, 0, 0)
	cstroke.Thickness = 2
	cstroke.Transparency = 0.35
	cstroke.Parent = count

	local btn = face:FindFirstChild("Button") :: ImageButton
	btn.ZIndex = 5
	UIAnim.bindButton(btn, { target = face, lift = 8 })
	btn.Activated:Connect(function()
		ItemDetailController.Open(itemId)
	end)
end

local function entries(): { { id: string, item: any, qty: number } }
	local inv = DataController:Get("Inventory")
	if type(inv) ~= "table" then
		inv = {}
	end
	local list = {}
	for itemId, qty in inv do
		local item = ItemConfig.get(itemId)
		local matches = filter == "" or string.find(string.lower(item and item.name or ""), filter, 1, true) ~= nil
		if item and qty > 0 and matches then
			table.insert(list, { id = itemId, item = item, qty = qty })
		end
	end
	table.sort(list, function(a, b)
		local ra = (ItemConfig.Rarities[a.item.rarity] or {}).order or 0
		local rb = (ItemConfig.Rarities[b.item.rarity] or {}).order or 0
		if ra ~= rb then
			return ra > rb
		end
		return a.item.name < b.item.name
	end)
	return list
end

local function paint()
	if not (grid and slotTemplate) then
		return
	end
	for _, c in grid:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end

	local list = entries()
	for i = 1, math.max(MIN_SLOTS, #list) do
		local slot = (slotTemplate :: Frame):Clone()
		slot.Name = "Slot"
		slot.LayoutOrder = i
		slot.Visible = true
		local e = list[i]
		local face = stateFrame(slot, e ~= nil)
		local icon = face:FindFirstChild("ItemIcon") :: ImageLabel
		icon.Image = ""
		if e then
			fillSlot(face, e.id, e.item, e.qty)
		end
		slot.Parent = grid
	end
end

-- PUBLIC

function BackpackController.IsOpen(): boolean
	return panel ~= nil and panel.Visible
end

function BackpackController.Open()
	if not (panel and holder) then
		return
	end
	paint()
	panel.Visible = true
	UIAnim.riseIn(holder)
end

function BackpackController.Close()
	if not panel or not panel.Visible then
		return
	end
	if searchBox then
		searchBox.Text = ""
	end
	-- sinkOut hides `holder`; drop the panel with it so its backdrop stops eating clicks.
	UIAnim.sinkOut(holder, nil, function()
		if panel then
			panel.Visible = false
		end
	end)
end

-- Our own close buttons route through MenuManager, not Close() directly, or its open-state
-- bookkeeping (and the prompt suppression derived from it) would think we're still up.
local function closeSelf()
	MenuManager.close("Backpack")
end

function BackpackController:Init()
	local found = UI.wait("BackpackPanel", 10)
	if not (found and found:IsA("Frame")) then
		warn("[Backpack] LobbyUI.BackpackPanel missing; backpack panel disabled")
		return
	end
	panel = found :: Frame
	panel.Visible = false

	holder = pathTo(panel, "Holder")
	grid = pathTo(holder, "ScrollHolder", "ScrollingFrame")
	local template = pathTo(grid, "ItemTemplate")
	if not (holder and grid and template) then
		warn("[Backpack] BackpackPanel layout incomplete (Holder/ScrollingFrame/ItemTemplate); panel disabled")
		panel = nil
		return
	end
	slotTemplate = (template :: Frame):Clone()
	template:Destroy()
	HudScale.attach(holder :: Frame)

	-- "panel" group: opening any other panel closes this one (and X closes it).
	MenuManager.register("Backpack", {
		group = "panel",
		roots = { panel :: GuiObject }, -- so an exclusive can't hand it back after we've closed it
		modal = true,
		freeze = false, -- a lobby overlay: keep walking while you read it
		setOpen = function(on)
			if on then
				BackpackController.Open()
			else
				BackpackController.Close()
			end
		end,
	})
end

function BackpackController:Start()
	if not panel then
		return
	end

	local close = pathTo(holder, "Header", "Close") :: GuiButton?
	if close then
		UIAnim.bindButton(close)
		close.Activated:Connect(closeSelf)
	else
		warn("[Backpack] Header.Close missing; panel can only be closed from outside")
	end

	local backdrop = pathTo(panel, "Backdrop") :: GuiButton?
	if backdrop then
		backdrop.Activated:Connect(closeSelf)
	end

	searchBox = pathTo(holder, "SearchBar", "TextBox")
	if searchBox then
		local box = searchBox :: TextBox
		box.Text = ""
		box.PlaceholderText = "Search..."
		box:GetPropertyChangedSignal("Text"):Connect(function()
			filter = string.lower(box.Text)
			if BackpackController.IsOpen() then
				paint()
			end
		end)
	end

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
