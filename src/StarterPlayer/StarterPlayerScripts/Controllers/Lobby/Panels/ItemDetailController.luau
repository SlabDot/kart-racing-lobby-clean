--@title: ItemDetailController
--[[@description: The item close-up that opens when a BackpackController slot is clicked: a code-built
	modal showing the item's name, big icon + owned count, and its actions (Open/Use/Sell, plus a
	Contents view for crates that lists the drop table). Layers OVER the backpack rather than replacing
	it (its own MenuManager id, not the "panel" group), so closing it returns to the grid. Reads the
	owned count from DataController and acts over the same InventoryService/ShopService remotes the
	backpack used. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local ItemConfig = require(Config.ItemConfig)
local CrateConfig = require(Config.CrateConfig)
local CatalogKinds = require(Config.CatalogKinds)
local RarityConfig = require(Config.RarityConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))

local ItemDetailController = {}

local MENU_ID = "ItemDetail"

local player = Players.LocalPlayer

local gui: ScreenGui?
local holder: Frame?
local backdrop: TextButton?
local stroke: UIStroke?
local titleLabel: TextLabel?
local glyphLabel: TextLabel?
local countLabel: TextLabel?
local contentsFrame: ScrollingFrame?

local actionBtn: TextButton?
local actionCaption: TextLabel?
local actionValue: TextLabel?
local contentsBtn: TextButton?

local currentId: string? -- the item being shown; nil while closed

local function countOf(itemId: string): number
	local inv = DataController:Get("Inventory")
	return if type(inv) == "table" then tonumber(inv[itemId]) or 0 else 0
end

-- BUILD ---------------------------------------------------------------------

local function corner(inst: Instance, r: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, r)
	c.Parent = inst
end

-- A rounded action pill: a stacked small caption over a big value, both centered. Returns the hit
-- button plus the two labels so the opener can relabel it per item kind.
local function makeActionButton(name: string, color: Color3): (TextButton, TextLabel, TextLabel)
	local btn = Instance.new("TextButton")
	btn.Name = name
	btn.Size = UDim2.fromOffset(158, 74)
	btn.BackgroundColor3 = color
	btn.AutoButtonColor = false
	btn.Text = ""
	corner(btn, 14)
	local st = Instance.new("UIStroke")
	st.Color = Color3.new(0, 0, 0)
	st.Transparency = 0.7
	st.Thickness = 2
	st.Parent = btn

	local caption = Instance.new("TextLabel")
	caption.Name = "Caption"
	caption.BackgroundTransparency = 1
	caption.Position = UDim2.fromScale(0, 0.12)
	caption.Size = UDim2.fromScale(1, 0.34)
	caption.Font = Enum.Font.GothamBold
	caption.TextColor3 = Color3.new(1, 1, 1)
	caption.TextTransparency = 0.2
	caption.TextScaled = true
	caption.Parent = btn

	local value = Instance.new("TextLabel")
	value.Name = "Value"
	value.BackgroundTransparency = 1
	value.Position = UDim2.fromScale(0, 0.42)
	value.Size = UDim2.fromScale(1, 0.48)
	value.Font = Enum.Font.GothamBlack
	value.TextColor3 = Color3.new(1, 1, 1)
	value.TextScaled = true
	value.Parent = btn
	local vstroke = Instance.new("UIStroke")
	vstroke.Color = Color3.new(0, 0, 0)
	vstroke.Transparency = 0.55
	vstroke.Thickness = 2
	vstroke.Parent = value

	return btn, caption, value
end

local function build()
	local pg = player:WaitForChild("PlayerGui")
	local g = Instance.new("ScreenGui")
	g.Name = "ItemDetailUI"
	g.ResetOnSpawn = false
	g.IgnoreGuiInset = true
	g.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	g.DisplayOrder = 44 -- above the lobby panels (LobbyUI), below the crate reveal (RewardLayer, 50)
	g.Enabled = false
	g.Parent = pg
	gui = g

	local bd = Instance.new("TextButton")
	bd.Name = "Backdrop"
	bd.Size = UDim2.fromScale(1, 1)
	bd.BackgroundColor3 = Color3.new(0, 0, 0)
	bd.BackgroundTransparency = 0.5
	bd.AutoButtonColor = false
	bd.Text = ""
	bd.Parent = g
	backdrop = bd

	local h = Instance.new("Frame")
	h.Name = "Holder"
	h.AnchorPoint = Vector2.new(0.5, 0.5)
	h.Position = UDim2.fromScale(0.5, 0.5)
	h.Size = UDim2.fromOffset(640, 380)
	h.BackgroundColor3 = Color3.fromRGB(14, 15, 21)
	h.Parent = g
	corner(h, 18)
	local hs = Instance.new("UIStroke")
	hs.Thickness = 3
	hs.Parent = h
	stroke = hs
	holder = h

	-- Header: title left, close right.
	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.Position = UDim2.fromOffset(28, 18)
	title.Size = UDim2.new(1, -140, 0, 52)
	title.Font = Enum.Font.GothamBlack
	title.TextColor3 = Color3.new(1, 1, 1)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextYAlignment = Enum.TextYAlignment.Center
	title.TextScaled = true
	title.Parent = h
	titleLabel = title

	local close = Instance.new("TextButton")
	close.Name = "Close"
	close.AnchorPoint = Vector2.new(1, 0)
	close.Position = UDim2.new(1, -18, 0, 18)
	close.Size = UDim2.fromOffset(64, 52)
	close.BackgroundColor3 = Color3.fromRGB(210, 55, 55)
	close.AutoButtonColor = false
	close.Font = Enum.Font.GothamBlack
	close.Text = "✖"
	close.TextColor3 = Color3.new(1, 1, 1)
	close.TextSize = 26
	close.Parent = h
	corner(close, 12)
	local cst = Instance.new("UIStroke")
	cst.Color = Color3.fromRGB(120, 20, 20)
	cst.Thickness = 2
	cst.Parent = close
	UIAnim.bindButton(close)
	close.Activated:Connect(function()
		MenuManager.close(MENU_ID)
	end)

	-- Icon area (center) — the big glyph + owned count.
	local icon = Instance.new("Frame")
	icon.Name = "IconFrame"
	icon.BackgroundTransparency = 1
	icon.AnchorPoint = Vector2.new(0.5, 0)
	icon.Position = UDim2.fromScale(0.5, 0.2)
	icon.Size = UDim2.fromOffset(180, 180)
	icon.Parent = h

	local glyph = Instance.new("TextLabel")
	glyph.Name = "Glyph"
	glyph.BackgroundTransparency = 1
	glyph.Size = UDim2.fromScale(1, 1)
	glyph.Font = Enum.Font.GothamBold
	glyph.TextScaled = true
	glyph.Text = ""
	glyph.Parent = icon
	glyphLabel = glyph

	local count = Instance.new("TextLabel")
	count.Name = "Count"
	count.AnchorPoint = Vector2.new(0.5, 1)
	count.Position = UDim2.fromScale(0.5, 1)
	count.Size = UDim2.fromScale(0.6, 0.34)
	count.BackgroundTransparency = 1
	count.Font = Enum.Font.GothamBlack
	count.TextColor3 = Color3.new(1, 1, 1)
	count.TextScaled = true
	count.Text = ""
	count.Parent = icon
	local nstroke = Instance.new("UIStroke")
	nstroke.Color = Color3.new(0, 0, 0)
	nstroke.Thickness = 3
	nstroke.Parent = count
	countLabel = count

	-- Contents list (crates) — sits over the icon area, hidden until VIEW is pressed.
	local contents = Instance.new("ScrollingFrame")
	contents.Name = "Contents"
	contents.AnchorPoint = Vector2.new(0.5, 0)
	contents.Position = UDim2.fromScale(0.5, 0.19)
	contents.Size = UDim2.new(1, -56, 0, 200)
	contents.BackgroundColor3 = Color3.fromRGB(9, 10, 14)
	contents.BackgroundTransparency = 0.25
	contents.BorderSizePixel = 0
	contents.ScrollBarThickness = 5
	contents.CanvasSize = UDim2.new()
	contents.AutomaticCanvasSize = Enum.AutomaticSize.Y
	contents.Visible = false
	contents.Parent = h
	corner(contents, 12)
	local clist = Instance.new("UIListLayout")
	clist.Padding = UDim.new(0, 6)
	clist.SortOrder = Enum.SortOrder.LayoutOrder
	clist.Parent = contents
	local cpad = Instance.new("UIPadding")
	cpad.PaddingTop = UDim.new(0, 8)
	cpad.PaddingBottom = UDim.new(0, 8)
	cpad.PaddingLeft = UDim.new(0, 8)
	cpad.PaddingRight = UDim.new(0, 8)
	cpad.Parent = contents
	contentsFrame = contents

	-- Action row (bottom).
	local row = Instance.new("Frame")
	row.Name = "Actions"
	row.BackgroundTransparency = 1
	row.AnchorPoint = Vector2.new(0.5, 1)
	row.Position = UDim2.new(0.5, 0, 1, -22)
	row.Size = UDim2.fromOffset(340, 74)
	row.Parent = h
	local rlist = Instance.new("UIListLayout")
	rlist.FillDirection = Enum.FillDirection.Horizontal
	rlist.HorizontalAlignment = Enum.HorizontalAlignment.Center
	rlist.VerticalAlignment = Enum.VerticalAlignment.Center
	rlist.Padding = UDim.new(0, 16)
	rlist.SortOrder = Enum.SortOrder.LayoutOrder
	rlist.Parent = row

	local cbtn, ccap, cval = makeActionButton("Contents", Color3.fromRGB(52, 140, 235))
	cbtn.LayoutOrder = 1
	cbtn.Parent = row
	ccap.Text = "Contents"
	cval.Text = "VIEW"
	UIAnim.bindButton(cbtn)
	cbtn.Activated:Connect(function()
		if contentsFrame then
			contentsFrame.Visible = not contentsFrame.Visible
		end
	end)
	contentsBtn = cbtn

	local abtn, acap, aval = makeActionButton("Action", Color3.fromRGB(120, 205, 60))
	abtn.LayoutOrder = 2
	abtn.Parent = row
	UIAnim.bindButton(abtn)
	abtn.Activated:Connect(function()
		local id = currentId
		if not id then
			return
		end
		local item = ItemConfig.get(id)
		if not item then
			return
		end
		if item.kind == "crate" then
			Network:FireServer("CrateOpenRequest", id)
		elseif item.kind == "consumable" then
			Network:FireServer("ItemUseRequest", id)
		else
			Network:FireServer("ShopSellRequest", id)
		end
	end)
	actionBtn, actionCaption, actionValue = abtn, acap, aval

	HudScale.attach(h)
end

-- FILL ----------------------------------------------------------------------

-- A drop can hand over several things at once ("a skin AND 250 Volts"), so the row names them all.
local function dropLabel(drop): (string, string, Color3)
	local rewards = CatalogKinds.rewardsOf(drop)
	if #rewards == 0 then
		return "❔", "?", Color3.fromRGB(200, 200, 200)
	end
	local first = CatalogKinds.look(rewards[1])
	local names = { first.name }
	for i = 2, #rewards do
		table.insert(names, CatalogKinds.look(rewards[i]).name)
	end
	return first.icon, table.concat(names, " + "), RarityConfig.color(first.rarity)
end

local function paintContents(itemId: string)
	local contents = contentsFrame
	if not contents then
		return
	end
	for _, c in contents:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
	local drops = CrateConfig.dropsFor(itemId)
	if not drops then
		return
	end
	local total = 0
	for _, d in drops do
		total += d.weight
	end
	for i, d in drops do
		local icon, name, color = dropLabel(d)
		local pct = if total > 0 then math.floor((d.weight / total) * 100 + 0.5) else 0
		local rowFrame = Instance.new("Frame")
		rowFrame.Name = "Drop"
		rowFrame.LayoutOrder = i
		rowFrame.Size = UDim2.new(1, 0, 0, 34)
		rowFrame.BackgroundColor3 = Color3.fromRGB(24, 26, 34)
		rowFrame.BorderSizePixel = 0
		corner(rowFrame, 8)
		local rst = Instance.new("UIStroke")
		rst.Color = color
		rst.Thickness = 1.5
		rst.Transparency = 0.3
		rst.Parent = rowFrame

		local ic = Instance.new("TextLabel")
		ic.BackgroundTransparency = 1
		ic.Position = UDim2.fromOffset(6, 0)
		ic.Size = UDim2.fromOffset(30, 34)
		ic.Font = Enum.Font.GothamBold
		ic.TextScaled = true
		ic.Text = icon
		ic.Parent = rowFrame

		local nm = Instance.new("TextLabel")
		nm.BackgroundTransparency = 1
		nm.Position = UDim2.fromOffset(42, 0)
		nm.Size = UDim2.new(1, -110, 1, 0)
		nm.Font = Enum.Font.GothamMedium
		nm.TextColor3 = Color3.new(1, 1, 1)
		nm.TextXAlignment = Enum.TextXAlignment.Left
		nm.TextSize = 15
		nm.Text = name
		nm.Parent = rowFrame

		local wt = Instance.new("TextLabel")
		wt.AnchorPoint = Vector2.new(1, 0)
		wt.Position = UDim2.new(1, -8, 0, 0)
		wt.Size = UDim2.fromOffset(56, 34)
		wt.BackgroundTransparency = 1
		wt.Font = Enum.Font.GothamBold
		wt.TextColor3 = color
		wt.TextXAlignment = Enum.TextXAlignment.Right
		wt.TextSize = 14
		wt.Text = `{pct}%`
		wt.Parent = rowFrame

		rowFrame.Parent = contents
	end
end

-- Refresh every label from the current item + owned count. Called on open and whenever the count
-- changes while open.
local function refresh()
	local id = currentId
	if not (id and holder) then
		return
	end
	local item = ItemConfig.get(id)
	if not item then
		return
	end
	local qty = countOf(id)

	if titleLabel then
		titleLabel.Text = item.name
	end
	if glyphLabel then
		glyphLabel.Text = item.icon
	end
	if countLabel then
		countLabel.Text = "×" .. qty
		countLabel.Visible = qty > 1
	end
	if stroke then
		stroke.Color = ItemConfig.rarityColor(item.rarity)
	end

	local isCrate = item.kind == "crate"
	if contentsBtn then
		contentsBtn.Visible = isCrate
	end
	if not isCrate and contentsFrame then
		contentsFrame.Visible = false
	end
	if isCrate then
		paintContents(id)
	end

	if actionCaption and actionValue and actionBtn then
		if item.kind == "crate" then
			actionCaption.Text = "Open"
			actionValue.Text = "×1"
			actionBtn.BackgroundColor3 = Color3.fromRGB(120, 205, 60)
		elseif item.kind == "consumable" then
			actionCaption.Text = "Use"
			actionValue.Text = "×1"
			actionBtn.BackgroundColor3 = Color3.fromRGB(120, 205, 60)
		else
			actionCaption.Text = "Sell"
			actionValue.Text = `+{item.value}⚡`
			actionBtn.BackgroundColor3 = Color3.fromRGB(235, 175, 55)
		end
	end
end

-- PUBLIC --------------------------------------------------------------------

function ItemDetailController.Open(itemId: string)
	if not ItemConfig.get(itemId) then
		return
	end
	currentId = itemId
	MenuManager.open(MENU_ID)
end

function ItemDetailController:Init()
	build()
	if not (gui and holder) then
		warn("[ItemDetail] failed to build; item detail disabled")
		return
	end

	if backdrop then
		backdrop.Activated:Connect(function()
			MenuManager.close(MENU_ID)
		end)
	end

	-- Own MenuManager id (NOT the "panel" group) so it layers over the backpack instead of closing it.
	MenuManager.register(MENU_ID, {
		modal = true,
		setOpen = function(on)
			local g, h = gui, holder
			if not (g and h) then
				return
			end
			if on then
				if contentsFrame then
					contentsFrame.Visible = false
				end
				refresh()
				g.Enabled = true
				UIAnim.riseIn(h)
			else
				UIAnim.sinkOut(h, nil, function()
					if not MenuManager.isOpen(MENU_ID) then
						g.Enabled = false
						currentId = nil
					end
				end)
			end
		end,
	})
end

function ItemDetailController:Start()
	if not gui then
		return
	end
	local function onInvChange()
		if not MenuManager.isOpen(MENU_ID) or not currentId then
			return
		end
		-- Selling/using down to zero leaves nothing to show — bounce back to the backpack.
		if countOf(currentId) <= 0 then
			MenuManager.close(MENU_ID)
		else
			refresh()
		end
	end
	Network.OnClientEvent("InventoryResult"):Connect(onInvChange)
	DataController:OnReady(function()
		DataController:OnChange("Inventory", onInvChange)
	end)
end

return ItemDetailController
