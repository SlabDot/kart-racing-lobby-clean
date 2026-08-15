--@title: BackpackController
--[[@description: Drives the authored StarterGui.LobbyUI.BackpackPanel: a grid of item slots filled
	from the replicated Inventory — filled slots wear their tier, show the icon, the name and xCount and
	act on click (open crate / use consumable / sell), the rest render as empty. The header search box
	filters by item name. Registered with MenuManager as "Backpack" in the "panel" group (hotbar, the X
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

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local ItemDetailController = require(script.Parent.ItemDetailController)
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local UI = require(SharedUI:WaitForChild("UI"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))

local BackpackController = {}

local MIN_SLOTS = 28 -- the authored grid is 7 wide; 4 full rows

-- HOVER MOVES THE ICON, NOT THE TILE. The grid cells all but touch (0.127 wide against 0.018 of
-- padding) and every slot is ZIndex 1, so a tile that grows is drawn over by the neighbour after it --
-- and in the top row it is cut off outright, because a ScrollingFrame clips its canvas whatever
-- ClipsDescendants says. The icon is authored at 0.82 of its tile, so at these numbers it still swells
-- and lifts inside its own slot without reaching either edge.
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

-- The tile carries TWO strokes: a black outline and, over it, the white one holding the gradient the
-- tier goes on. FindFirstChildWhichIsA answers with the black one, which is not the tier's.
local function rimStroke(tile: Frame): UIStroke?
	local plain: UIStroke? = nil
	for _, child in tile:GetChildren() do
		if child:IsA("UIStroke") then
			if child:FindFirstChildOfClass("UIGradient") then
				return child
			end
			plain = plain or child
		end
	end
	return plain
end

local EMPTY_FADE = 0.4 -- what an empty tile's rim loses; the art ships one state only

local function emptySlot(tile: Frame)
	local rim = rimStroke(tile)
	if rim then
		rim.Transparency = math.min(1, rim.Transparency + EMPTY_FADE)
	end
	local icon = tile:FindFirstChild("ItemIcon") :: ImageLabel?
	if icon then
		icon.Image = ""
		icon.ImageTransparency = 1
	end
	for _, name in { "Title", "Amount", "Shine" } do
		local part = tile:FindFirstChild(name)
		if part and part:IsA("GuiObject") then
			part.Visible = false
		end
	end
end

local function fillSlot(tile: Frame, itemId: string, item, qty: number)
	-- Real art where the item has some, the emoji where it doesn't -- so the authored ImageLabel is
	-- either the picture itself or the frame the glyph sits in, never both.
	local icon = tile:FindFirstChild("ItemIcon") :: ImageLabel?
	if icon then
		icon.Image = item.image or ""
		icon.ImageTransparency = if item.image then 0 else 1
		if not item.image then
			local glyph = Instance.new("TextLabel")
			glyph.Name = "Glyph"
			glyph.Size = UDim2.fromScale(1, 1)
			glyph.BackgroundTransparency = 1
			glyph.Text = item.icon
			glyph.TextScaled = true
			glyph.Font = Enum.Font.GothamBold
			glyph.Parent = icon
		end
	end

	ShadowText.set(tile:FindFirstChild("Title"), item.name)
	local amount = tile:FindFirstChild("Amount") :: TextLabel?
	if amount then
		ShadowText.set(amount, "x" .. qty)
		amount.Visible = qty > 1
	end

	local btn = tile:FindFirstChildWhichIsA("GuiButton")
	if not btn then
		return
	end
	UIAnim.bindButton(btn, {
		target = icon or tile,
		hover = ICON_HOVER,
		press = ICON_PRESS,
		lift = if icon then ICON_LIFT else nil,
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
		local tile = (slotTemplate :: Frame):Clone()
		tile.Name = "Slot"
		tile.LayoutOrder = i
		tile.Visible = true
		local e = list[i]
		if e then
			fillSlot(tile, e.id, e.item, e.qty)
		else
			emptySlot(tile)
		end
		tile.Parent = grid
	end
end

-- The header word is a LABEL INSIDE the `Title` frame, next to its icon; ShadowText writes whatever
-- text the frame holds, so this works whether or not the art keeps a shadow twin under it.
local function setTitle(text: string)
	ShadowText.set(pathTo(holder, "Header", "Title"), text)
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
	for _, child in (grid :: Instance):GetChildren() do
		if child.Name == "ItemTemplate" then
			child:Destroy() -- the art ships several sample tiles, not one
		end
	end
	HudScale.attach(holder :: Frame)

	local title = pathTo(holder, "Header", "Title")
	local label = if title then title:FindFirstChildWhichIsA("TextLabel", true) else nil
	titleHome = if label then label.Text elseif title and title:IsA("TextLabel") then title.Text else nil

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
