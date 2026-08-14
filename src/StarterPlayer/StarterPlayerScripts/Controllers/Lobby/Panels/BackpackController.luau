--@title: BackpackController
--[[@description: Drives the authored StarterGui.LobbyUI.BackpackPanel: a grid of item slots filled
	from the replicated Inventory — filled slots show the item icon + ×count and act on click (open
	crate / use consumable / sell), the rest render as empty. The header search box filters by item
	name. Registered with MenuManager as "Backpack" in the "panel" group (hotbar button, the X close
	key, or a sibling panel opening all drive it). Reads via DataController and talks to ShopService/
	InventoryService over the existing remotes. Layout lives in Studio; this fills + wires it.

	`OpenForGift` is the same grid as an item picker for one player (their Send Gift): only what can be
	sent is shown, the header says who it's for, and a slot leads to the confirm card. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local IconConfig = require(Config.IconConfig)
local ItemConfig = require(Config.ItemConfig)
local RarityConfig = require(Config.RarityConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local ItemDetailController = require(script.Parent.ItemDetailController)
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local RarityPaint = require(SharedUI:WaitForChild("RarityPaint"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local UI = require(SharedUI:WaitForChild("UI"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local Notice = require(SharedUI:WaitForChild("Notice"))

local BackpackController = {}

local MIN_SLOTS = 28 -- the authored grid is 7 wide; 4 full rows

-- The item art sits at 0.67 of its tile, which leaves more ring than picture. Grown as a MULTIPLE of
-- the authored size rather than a fixed one, so the designer still owns the icon's shape (it is not
-- quite square) and this only says "more of it".
local ICON_REST = 1.2

-- HOVER MOVES THE ICON, NOT THE TILE. The grid cells all but touch (0.127 wide against 0.018 of
-- padding) and every slot is ZIndex 1, so a tile that grows is drawn over by the neighbour after it --
-- and in the top row it is cut off outright, because a ScrollingFrame clips its canvas whatever
-- ClipsDescendants says. The icon has a third of the tile spare around it, so it can lift and swell
-- inside its own slot and never touch either edge.
local ICON_HOVER, ICON_PRESS, ICON_LIFT = 1.1, 0.94, 3

local panel: Frame? -- LobbyUI.BackpackPanel; the shared ScreenGui stays Enabled, this drives Visible
local holder: Frame?
local grid: ScrollingFrame?
local slotTemplate: Frame?
local searchBox: TextBox?
local filter = ""
-- Gift mode: opened from a player rather than from the hotbar (their card's Send Gift), so the grid
-- is narrowed to what can actually be sent and a slot leads to the confirm card instead of the
-- item's own actions. Cleared on every close, including one caused by another panel opening.
local giftTo: { userId: number, name: string }? = nil
local titleHome: string? = nil

-- Our own close buttons route through MenuManager, not Close() directly, or its open-state
-- bookkeeping (and the prompt suppression derived from it) would think we're still up.
local closeSelf: () -> ()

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

-- The slot MAY ship two states differing only in stroke brightness: Selected reads as a lit slot (a
-- held item), Unselected as a dim empty one. Flattened art has neither and is its own face — asking
-- for a state that was never drawn is what the panel used to die on.
local FLAT_EMPTY_FADE = 0.35 -- what an empty slot loses, standing in for the Unselected state

local function stateFrame(slot: Frame, filled: boolean): Frame
	local on = slot:FindFirstChild(if filled then "Selected" else "Unselected") :: Frame?
	local off = slot:FindFirstChild(if filled then "Unselected" else "Selected") :: Frame?
	if not (on and off) then
		local stroke = slot:FindFirstChildWhichIsA("UIStroke")
		if stroke and not filled then
			stroke.Transparency = math.min(1, stroke.Transparency + FLAT_EMPTY_FADE)
		end
		return slot
	end
	on.Visible = true
	off.Visible = false
	return on
end

local function fillSlot(face: Frame, itemId: string, item, qty: number)
	-- The authored Selected/Unselected states already carry the ring (Selected opaque, Unselected
	-- dimmed); this only dresses it for rarity and leaves its authored ScaledSize thickness alone.
	--
	-- The ring wears the TIER'S RAMP, the same `CardArt[tier].rim` at the same angle an ability card's
	-- stroke wears, rather than one flat rarity colour -- a Legendary wheel in the bag should read as
	-- the same Legendary the garage and the crate preview show. Colour goes to white underneath: a
	-- UIGradient multiplies it, so a tint left on there darkens every stop it passes under.
	-- Still, unlike the same ramp on a word or a row: a bag of eight slots all crawling at once reads as
	-- the grid being alive rather than as eight tiers.
	RarityPaint.ramp(face:FindFirstChildWhichIsA("UIStroke"), item.rarity, {
		rotation = RarityConfig.CARD_ROTATION,
		ensure = true,
		scroll = false,
	})

	-- Real art where the item has some, the emoji where it doesn't -- so the authored ImageLabel is
	-- either the picture itself or the frame the glyph sits in, never both.
	local iconSlot = face:FindFirstChild("ItemIcon") :: ImageLabel?
	if iconSlot then
		local authored = iconSlot.Size
		iconSlot.Size = UDim2.fromScale(authored.X.Scale * ICON_REST, authored.Y.Scale * ICON_REST)
	end
	if item.image and iconSlot then
		iconSlot.Image = item.image
		iconSlot.ImageTransparency = 0
	elseif iconSlot then
		iconSlot.ImageTransparency = 1
		local glyph = Instance.new("TextLabel")
		glyph.Name = "Glyph"
		glyph.Size = UDim2.fromScale(1, 1)
		glyph.BackgroundTransparency = 1
		glyph.Text = item.icon
		glyph.TextScaled = true
		glyph.Font = Enum.Font.GothamBold
		glyph.Parent = iconSlot
	end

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
	UIAnim.bindButton(btn, {
		target = iconSlot or face,
		hover = ICON_HOVER,
		press = ICON_PRESS,
		lift = if iconSlot then ICON_LIFT else nil,
	})
	btn.Activated:Connect(function()
		local to = giftTo
		if to then
			ItemDetailController.OpenForGift(itemId, to.userId, to.name, closeSelf)
		else
			ItemDetailController.Open(itemId)
		end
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
		if giftTo and not ItemConfig.giftable(itemId) then
			matches = false -- a slot you can't send is a dead slot while gifting
		end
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
		local icon = face:FindFirstChild("ItemIcon") :: ImageLabel?
		if icon then
			icon.Image = ""
		end
		if e then
			fillSlot(face, e.id, e.item, e.qty)
		end
		slot.Parent = grid
	end
end

-- The header string is drawn twice (Title over TitleShadow), so both are written or the shadow keeps
-- the word underneath the new one.
local function setTitle(text: string)
	local header = pathTo(holder, "Header")
	for _, name in { "Title", "TitleShadow" } do
		local label = header and header:FindFirstChild(name)
		if label and label:IsA("TextLabel") then
			label.Text = text
		end
	end
end

-- PUBLIC

function BackpackController.IsOpen(): boolean
	return panel ~= nil and panel.Visible
end

-- Whose grid this is: the whole inventory, or one player's gift list.
local function applyMode()
	paint()
	setTitle(if giftTo then `Gift to {(giftTo :: any).name}` else titleHome or "")
end

function BackpackController.Open()
	if not (panel and holder) then
		return
	end
	applyMode()
	panel.Visible = true
	UIAnim.riseIn(holder)
end

-- Recipient first: their card asked to send something, so the grid becomes the item picker. Refused
-- up front when there is nothing sendable — an empty grid under "Gift to X" reads as a broken panel.
function BackpackController.OpenForGift(userId: number, name: string)
	if not (panel and holder) then
		return
	end
	giftTo = { userId = userId, name = name }
	filter = ""
	if searchBox then
		(searchBox :: TextBox).Text = "" -- a search left over from the last visit hides half the list
	end
	if #entries() == 0 then
		giftTo = nil
		Notice.fail("Nothing to gift yet", "Crates, consumables and materials can be sent", { icon = IconConfig.GIFT })
		return
	end
	if BackpackController.IsOpen() then
		applyMode() -- already up (opened from the hotbar): switch it over rather than re-entering
	else
		MenuManager.open("Backpack")
	end
end

function BackpackController.Close()
	if not panel or not panel.Visible then
		return
	end
	giftTo = nil -- a gift errand ends with the panel, however it was closed
	if titleHome then
		setTitle(titleHome :: string)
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

function closeSelf()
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

	local title = pathTo(holder, "Header", "Title")
	titleHome = if title and title:IsA("TextLabel") then title.Text else nil

	-- "panel" group: opening any other panel closes this one (and X closes it).
	MenuManager.register("Backpack", {
		group = "panel",
		roots = { panel :: Instance }, -- so an exclusive can't hand it back after we've closed it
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

	-- The X is drawn art with a transparent hit button laid over it, so the button drives and the
	-- plate is what reacts. Close itself is only clickable on the older art where it IS the button.
	local close = pathTo(holder, "Header", "Close") :: GuiObject?
	local closeHit = close and (close:FindFirstChildWhichIsA("GuiButton")
		or (if close:IsA("GuiButton") then close else nil))
	if close and closeHit then
		UIAnim.bindButton(closeHit, { target = close })
		closeHit.Activated:Connect(closeSelf)
	else
		warn("[Backpack] Header.Close missing; panel can only be closed from outside")
	end

	-- The backdrop stays a button so it SWALLOWS clicks aimed at the lobby behind it, but it does not
	-- close: a stray click beside the grid must not throw the panel away. The X is the way out.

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
