--@title: BackpackController
--[[@description: Drives the authored StarterGui.LobbyUI.BackpackPanel: a grid of item slots filled
	from the replicated Inventory — ONE tile per item you own, wearing its tier, the icon, the name and
	xCount, acting on click (open crate / use consumable / sell). The header search box filters by item
	name and the Categories row narrows to abilities / skins / wheels. Registered with MenuManager as
	"Backpack" in the "panel" group (hotbar, the X key, or a sibling panel opening all drive it). Reads via DataController and talks to ShopService/
	InventoryService over the existing remotes. Layout lives in Studio; this fills + wires it.

	`OpenForGift` is the same grid as an item picker for one player (their Send Gift): only what can be
	sent is shown, the header says who it's for, and a slot leads to the confirm card. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local NoticeConfig = require(Config.NoticeConfig)
local Network = require(Shared.Network)
local IconConfig = require(Config.IconConfig)
local ItemConfig = require(Config.ItemConfig)
local TokenConfig = require(Config.TokenConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local ItemDetailController = require(script.Parent.ItemDetailController)
local SprayPreview = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("SprayPreview"))
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UI = require(SharedUI:WaitForChild("UI"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local RarityPaint = require(SharedUI:WaitForChild("RarityPaint"))
local RentalBadge = require(SharedUI:WaitForChild("RentalBadge"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))

local BackpackController = {}

-- HOVER MOVES THE ICON, NOT THE TILE. The grid cells all but touch (0.127 wide against 0.018 of
-- padding) and every slot is ZIndex 1, so a tile that grows is drawn over by the neighbour after it --
-- and in the top row it is cut off outright, because a ScrollingFrame clips its canvas whatever
-- ClipsDescendants says. The icon is authored at 0.82 of its tile, so at these numbers it still swells
-- and lifts inside its own slot without reaching either edge.
local ICON_HOVER, ICON_PRESS, ICON_LIFT = 1.1, 0.94, 3

local panel: Frame? -- LobbyUI.BackpackPanel; the shared ScreenGui stays Enabled, this drives Visible
local holder: Frame?
local grid: ScrollingFrame?
local emptyLabel: TextLabel?
local emptyHome: string? = nil
local slotTemplate: Frame?
local searchBox: TextBox?
local filter = ""
-- Holder.Categories: All / Abilities / Skins / Wheels, narrowing the same grid the search box does.
local CATEGORIES = { "All", "Abilities", "Skins", "Wheels" }
local SKIN_KINDS = { Paints = true, ModelSkins = true, AbilitySkins = true }
local category = "All"
local catButtons: { [string]: GuiObject } = {}
-- The tab's two looks are one authored property apart (a lit fill against a black one), so they are
-- read off the art at bind time instead of being spelled here.
local catOn: Color3?
local catOff: Color3?
local catHover: string? = nil
-- Scale alone reads as nothing on a wide flat tab, so the fill answers too: under the pointer an
-- unselected tab travels part of the way to the selected look, which is also what pressing it will do.
local TAB_HOVER, TAB_PRESS, TAB_TINT = 1.09, 0.9, 0.4
local TAB_SPRING = { 0.6, 14 }
local popNextPaint = false
local POP_TILES = 18
-- Gift mode: opened from a player rather than from the hotbar (their card's Send Gift), so the grid
-- is narrowed to what can actually be sent and a slot leads to the confirm card instead of the
-- item's own actions. Cleared on every close, including one caused by another panel opening.
local giftTo: { userId: number, name: string }? = nil
local titleHome: string? = nil

-- Our own close buttons route through MenuManager, not Close() directly, or its open-state
-- bookkeeping (and the prompt suppression derived from it) would think we're still up.
local closeSelf: () -> ()
-- Where each item's tile ended up on the last paint, for the onboarding guide's click icon
-- (LobbyGuideController). Rebuilt with the grid, so it can never point at a destroyed slot.
local tiles: { [string]: GuiObject } = {}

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

-- The tile body's own gradient, authored NAMED for a tier (the sheet ships one sample tile per tier,
-- so the clone carries whichever name that tile had). It is the tier's, whatever it says.
local function tierGradient(tile: Frame): UIGradient?
	for _, child in tile:GetChildren() do
		if child:IsA("UIGradient") and ItemConfig.Rarities[child.Name] then
			return child
		end
	end
	return nil
end

local function fillSlot(tile: Frame, itemId: string, item, qty: number)
	RarityPaint.ramp(tierGradient(tile), item.rarity, { keepAngle = true })

	-- Real art where the item has some, the emoji where it doesn't -- so the authored ImageLabel is
	-- either the picture itself or the frame the glyph sits in, never both. A spray is neither: it goes
	-- in as the CAN, the same SprayPreview viewport the garage tiles and the shop mount.
	local token = TokenConfig.parse(itemId)
	local spray = if token and token.kind == "Paints" then token.id else nil
	local icon = tile:FindFirstChild("ItemIcon") :: ImageLabel?
	if icon and spray then
		icon.ImageTransparency = 1
		SprayPreview.mount(icon, spray)
	elseif icon then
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
	-- Every spare wears the badge -- the length on a rental, PERM on a permanent unlock -- so the two
	-- read apart from the grid without opening either. It is the PICKER's clock, the one the selector
	-- and the race HUD wear, not a second drawing of the same idea: the tile's authored `Timer` is left
	-- hidden under it.
	local seconds = if token then token.seconds else nil
	local timer = tile:FindFirstChild("Timer")
	if timer and timer:IsA("GuiObject") then
		timer.Visible = false
	end
	if icon then
		RentalBadge.apply(icon, if token then seconds or RentalBadge.PERM else nil, "Left")
	end

	ShadowText.set(tile:FindFirstChild("Title"), TokenConfig.untimed(item.name, seconds))
	local amount = tile:FindFirstChild("Amount") :: TextLabel?
	if amount then
		ShadowText.set(amount, "x" .. qty)
		amount.Visible = qty > 1
	end

	local btn = tile:FindFirstChildWhichIsA("GuiButton")
	if not btn then
		return
	end
	tiles[itemId] = btn
	UIAnim.bindButton(btn, {
		target = icon or tile,
		hover = ICON_HOVER,
		press = ICON_PRESS,
		lift = if icon then ICON_LIFT else nil,
	})
	if icon and spray then
		-- GuiState, not MouseEnter/Leave: the grid scrolls under the pointer and the pair miss the edges.
		btn:GetPropertyChangedSignal("GuiState"):Connect(function()
			local state = btn.GuiState
			SprayPreview.setSpin(icon, state ~= Enum.GuiState.Idle and state ~= Enum.GuiState.NonInteractable)
		end)
	end
	btn.Activated:Connect(function()
		local to = giftTo
		if to then
			ItemDetailController.OpenForGift(itemId, to.userId, to.name, closeSelf)
		else
			ItemDetailController.Open(itemId)
		end
	end)
end

-- A tab reads the ITEM, not a stored category: a spare and a rental of the same ability both belong
-- under Abilities, and neither carries a field saying so.
local function inCategory(itemId: string, item: any): boolean
	if category == "All" then
		return true
	end
	local token = TokenConfig.parse(itemId)
	if category == "Abilities" then
		return token ~= nil and token.kind == "Abilities"
	elseif category == "Skins" then
		return token ~= nil and SKIN_KINDS[token.kind] == true
	end
	return item.kind == "crate" -- Wheels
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
		if matches and item and not inCategory(itemId, item) then
			matches = false
		end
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
	table.clear(tiles)
	for _, c in grid:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end

	local list = entries()
	local fresh: { GuiObject } = {}
	for i, e in list do
		local tile = (slotTemplate :: Frame):Clone()
		tile.Name = "Slot"
		tile.LayoutOrder = i
		tile.Visible = true
		fillSlot(tile, e.id, e.item, e.qty)
		tile.Parent = grid
		if popNextPaint and i <= POP_TILES then
			table.insert(fresh, tile)
		end
	end
	-- Only the first screenful is dealt: past that the stagger is running behind rows nobody is
	-- looking at, and the last of them would still be arriving seconds after the click.
	if popNextPaint then
		popNextPaint = false
		UIAnim.staggerIn(fresh, 0.022, { scale = 0.86 })
	end

	if emptyLabel then
		emptyLabel.Visible = #list == 0
		emptyLabel.Text = if filter ~= ""
			then "No items match your search"
			elseif category ~= "All" then `No {string.lower(category)} yet`
			else emptyHome or ""
	end
end

local function styleCats(instant: boolean?)
	local on, off = catOn, catOff
	if not (on and off) then
		return
	end
	for name, btn in catButtons do
		local goal = if name == category
			then on :: Color3
			elseif name == catHover then (off :: Color3):Lerp(on :: Color3, TAB_TINT)
			else off :: Color3
		if instant then
			UIAnim.reseat(btn, "BackgroundColor3")
			btn.BackgroundColor3 = goal
		else
			UIAnim.springTo(btn, { BackgroundColor3 = goal }, TAB_SPRING)
		end
	end
end

local function setCategory(name: string)
	if category == name then
		return
	end
	category = name
	styleCats()
	-- The LABEL takes the pop, not the tile: the tile's UIScale is the one bindButton is holding at
	-- hover scale, and punching it would settle the tab back to rest under the pointer.
	local btn = catButtons[name]
	local word = btn and btn:FindFirstChild("Title")
	if word and word:IsA("GuiObject") then
		UIAnim.punch(word, 1.18)
	end
	popNextPaint = true -- the grid it just swapped is the answer to the click; deal it in
	paint()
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

-- ONE ITEM'S TILE, for the onboarding guide: it walks its click icon from the hotbar onto the wheel
-- the beat is about once the grid is up. nil while the panel is closed or the item is not in it (a
-- search that filters it out, a stack spent), which the guide reads as "point at the button instead".
function BackpackController.tileFor(itemId: string): GuiObject?
	if not BackpackController.IsOpen() then
		return nil
	end
	local tile = tiles[itemId]
	return if tile and tile.Parent then tile else nil
end

-- The header X, for the same caller: the way out once the beat is answered.
function BackpackController.closeNode(): GuiObject?
	if not BackpackController.IsOpen() then
		return nil
	end
	local close = pathTo(holder, "Header", "Close") :: GuiObject?
	local hit = close and (close:FindFirstChildWhichIsA("GuiButton") or (if close:IsA("GuiButton") then close else nil))
	return (hit or close) :: GuiObject?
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
	category = "All"
	catHover = nil
	styleCats(true)
	if searchBox then
		(searchBox :: TextBox).Text = "" -- a search left over from the last visit hides half the list
	end
	if #entries() == 0 then
		giftTo = nil
		Notice.fail(NoticeConfig.Text.NothingToGift, { icon = IconConfig.GIFT })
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
	category = "All"
	catHover = nil
	styleCats(true)
	-- sinkOut hides `holder`; drop the panel with it, since a Visible full-bleed frame still takes
	-- the hover even with nothing drawn in it.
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
	emptyLabel = pathTo(holder, "ScrollHolder", "NoItems")
	emptyHome = if emptyLabel then (emptyLabel :: TextLabel).Text else nil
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

	-- The row ships every tab at LayoutOrder 1, which leaves a UIListLayout sorting them by name --
	-- Abilities would come first. The reading order is the one listed here.
	local cats = pathTo(holder, "Categories")
	for i, name in CATEGORIES do
		local btn = cats and cats:FindFirstChild(name) :: GuiObject?
		if not btn then
			warn(`[Backpack] Categories.{name} missing; that tab is unavailable`)
			continue
		end
		btn.LayoutOrder = i
		catButtons[name] = btn
		if name == category then
			catOn = btn.BackgroundColor3
		else
			catOff = catOff or btn.BackgroundColor3
		end
		-- The tile is drawn art with a transparent `Main` over it; older art is the button itself.
		local main = btn:FindFirstChild("Main")
		local hit = (if main and main:IsA("GuiButton")
			then main
			elseif btn:IsA("GuiButton") then btn
			else btn:FindFirstChildWhichIsA("GuiButton")) :: GuiButton?
		if hit then
			UIAnim.bindButton(hit, { target = btn, hover = TAB_HOVER, press = TAB_PRESS })
			-- GuiState, not MouseEnter/Leave: the pair miss the edges between two tabs a padding
			-- apart, and this covers the press (and a touch tap, which has no hover at all) too.
			hit:GetPropertyChangedSignal("GuiState"):Connect(function()
				local state = hit.GuiState
				local on = state == Enum.GuiState.Hover or state == Enum.GuiState.Press
				if on then
					catHover = name
				elseif catHover == name then
					catHover = nil
				end
				styleCats()
			end)
			hit.Activated:Connect(function()
				setCategory(name)
			end)
		end
	end
	styleCats(true)

	Network.onClient("InventoryResult", function()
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
