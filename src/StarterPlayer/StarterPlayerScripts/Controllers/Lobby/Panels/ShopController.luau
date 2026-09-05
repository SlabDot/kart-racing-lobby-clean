--@title: ShopController
--[[@description:
	Drives the authored StarterGui.LobbyUI.ShopPanel: the category rail (SelectionHolder) and the
	card grid under it. Each tab is a ShopConfig.Tabs row and its cards come from that row's `source`.
	Only what the server says is on sale is drawn, so a tab whose products don't exist yet reads
	"coming soon" rather than showing buttons that prompt nothing. Registered with MenuManager as
	"Shop" in the "panel" group. Layout lives in Studio; this fills + wires it.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local NoticeConfig = require(Config.NoticeConfig)
local Network = require(Shared.Network)
local IconConfig = require(Config.IconConfig)
local ItemConfig = require(Config.ItemConfig)
local ItemShopConfig = require(Config.ItemShopConfig)
local ShopConfig = require(Config.ShopConfig)
local CatalogKinds = require(Config.CatalogKinds)
local CrateConfig = require(Config.CrateConfig)
local RarityConfig = require(Config.RarityConfig)
local StockText = require(Config.StockText)
local Log = require(Shared.Log)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
-- Ownership answers live with the garage's read helpers; asking there is what stops the shop and the
-- garage disagreeing about whether you already own what's on the card.
local GarageData = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("GarageData"))
local SharedUI = Controllers:WaitForChild("Shared")
local Money = require(SharedUI:WaitForChild("Money"))
local LimitedStock = require(SharedUI:WaitForChild("LimitedStock"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local UI = require(SharedUI:WaitForChild("UI"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local RewardNotice = require(SharedUI:WaitForChild("RewardNotice"))

local ShopController = {}

-- Why the server refused, in words. Keys are ShopService's `reason` codes.
local REFUSAL = NoticeConfig.Reason.Shop

local panel: Frame?
local grid: ScrollingFrame?
local cardTemplate: Frame?
local tabButtons: { GuiButton } = {}
local activeTab = ShopConfig.Tabs[1].id

local function ownsGamepass(name: string): boolean
	local owned = DataController:Get("OwnedGamepasses")
	local record = if type(owned) == "table" then owned[name] else nil
	return type(record) == "table" and record.owned == true
end

local function setText(holder: Instance?, value: string)
	if not holder then
		return
	end
	if holder:IsA("TextLabel") then
		(holder :: TextLabel).Text = value
	end
	for _, child in holder:GetChildren() do
		if child:IsA("TextLabel") then
			child.Text = value -- the label and its shadow share one name pattern (Foo / FooShadow)
		end
	end
end

local function clearGrid()
	if not grid then
		return
	end
	for _, child in grid:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
end

local function makeCard(opts: {
	title: string,
	price: string,
	rarity: string?,
	tag: string?,
	dim: boolean?, -- shown but not buyable (a pass you already own)
	onClick: (() -> ())?,
})
	local card = (cardTemplate :: Frame):Clone()
	card.Name = "Card"
	card.Visible = true
	local textHolder = card:FindFirstChild("TextHolder")
	if textHolder then
		setText(textHolder:FindFirstChild("Title"), opts.title)
		setText(textHolder:FindFirstChild("TitleShadow"), opts.title)
		setText(textHolder:FindFirstChild("Amount"), opts.price)
		setText(textHolder:FindFirstChild("AmountShadow"), opts.price)
	end
	-- Rarity rides the card's outer stroke, the same signal the garage tiles use.
	local stroke = card:FindFirstChild("OuterStroke")
	if stroke and stroke:IsA("UIStroke") and opts.rarity then
		stroke.Color = RarityConfig.color(opts.rarity)
	end
	if opts.tag then
		local flash = Instance.new("TextLabel")
		flash.Name = "Tag"
		flash.AnchorPoint = Vector2.new(0.5, 0)
		flash.Position = UDim2.fromScale(0.5, 0.02)
		flash.Size = UDim2.fromScale(0.8, 0.14)
		flash.BackgroundTransparency = 1
		flash.Text = opts.tag
		flash.TextColor3 = Color3.fromRGB(255, 226, 120)
		flash.TextScaled = true
		flash.Font = Enum.Font.GothamBold
		flash.ZIndex = 40
		flash.Parent = card
	end
	if opts.dim then
		card.BackgroundTransparency = math.min(1, card.BackgroundTransparency + 0.35)
	end
	if opts.onClick then
		local hit = Instance.new("TextButton")
		hit.Name = "Hit"
		hit.Size = UDim2.fromScale(1, 1)
		hit.BackgroundTransparency = 1
		hit.Text = ""
		hit.ZIndex = 50
		hit.Parent = card
		UIAnim.bindButton(hit)
		hit.Activated:Connect(opts.onClick)
	end
	card.Parent = grid
end

-- Takes a grid cell like a card would, so an empty tab reads as a placeholder in the row rather than
-- a stray line of text the layout has nowhere to put.
local function emptyNotice(text: string)
	local label = Instance.new("TextLabel")
	label.Name = "Empty"
	label.BackgroundTransparency = 1
	label.Text = text
	label.TextColor3 = Color3.fromRGB(170, 178, 196)
	label.TextSize = 15
	label.Font = Enum.Font.GothamMedium
	label.TextWrapped = true
	label.Parent = grid
end

local function tabById(id: string)
	for _, tab in ShopConfig.Tabs do
		if tab.id == id then
			return tab
		end
	end
	return ShopConfig.Tabs[1]
end

local function paintPacks(store: any)
	if #store.products == 0 then
		return emptyNotice("Volts packs are coming soon.")
	end
	for _, pack in store.products do
		if pack.shelf then
			continue -- sold on its own surface (the wheel cards), not as a Volt pack
		end
		makeCard({
			title = `{pack.icon or ""} {pack.title}`,
			price = Money.robux(pack.robux),
			rarity = pack.rarity,
			tag = pack.tag,
			onClick = function()
				Telemetry.step("Purchase", "ItemViewed", { itemId = pack.product })
				Monetization:PromptProduct(pack.product)
			end,
		})
	end
end

local function paintGamepasses(store: any)
	if #store.passes == 0 then
		return emptyNotice("Gamepasses are coming soon.")
	end
	for _, pass in store.passes do
		local owned = ownsGamepass(pass.name)
		makeCard({
			title = `{pass.icon or ""} {pass.title}`,
			price = if owned then "OWNED" else Money.robux(pass.robux),
			rarity = pass.rarity,
			tag = pass.tag,
			dim = owned,
			onClick = if owned then nil else function()
				Telemetry.step("Purchase", "ItemViewed", { itemId = pass.name })
				Monetization:PromptGamepass(pass.name)
			end,
		})
	end
end

-- Owned catalogue items are dropped rather than greyed out: this is a storefront, and everything on
-- it should be buyable. What is owned is the garage's story to tell.
local function paintCatalog(store: any, kinds: { string })
	-- Map order is not guaranteed in Luau, so the shelf is sorted rather than left to reshuffle on
	-- every repaint: cheapest first, within the tab's kinds in the order the tab named them.
	local rows = {}
	for index, kind in kinds do
		for id, robux in store.catalog[kind] or {} do
			if not GarageData.ownsOutright(kind, id) then
				table.insert(rows, { kind = kind, id = id, robux = robux, group = index })
			end
		end
	end
	table.sort(rows, function(a, b)
		if a.group ~= b.group then
			return a.group < b.group
		end
		if a.robux ~= b.robux then
			return a.robux < b.robux
		end
		return a.id < b.id
	end)

	if #rows == 0 then
		return emptyNotice("Nothing here yet. Check back soon.")
	end
	for _, row in rows do
		local look = CatalogKinds.look({ kind = row.kind, id = row.id })
		-- A sold-out limited item KEEPS its card, which is the one exception to the rule above: it was
		-- never dropped for being unbuyable but for being owned, and a shelf that quietly loses the item
		-- everyone was waiting for says nothing about what happened to it. The server refuses the prompt
		-- either way (Catalog.canBuy), so this is what the player is told instead.
		local soldOut = LimitedStock.isSoldOut(row.id)
		makeCard({
			title = `{look.icon} {look.name}`,
			price = if soldOut then StockText.SOLD_OUT else Money.robux(row.robux),
			dim = soldOut,
			rarity = look.rarity,
			onClick = if soldOut then nil else function()
				Telemetry.step("Purchase", "ItemViewed", { itemId = row.id })
				Monetization:PromptCatalog(row.kind, row.id)
			end,
		})
	end
end

-- `crates` splits the Volts item shop in two: the loot boxes get their own shelf (they are the
-- headline purchase and want room), everything else stays under Items.
local function paintItems(cratesOnly: boolean)
	local drawn = 0
	for _, listing in ItemShopConfig.Listings do
		local item = ItemConfig.get(listing.itemId)
		if item and CrateConfig.isCrate(listing.itemId) == cratesOnly then
			local affordable = GarageData.coins() >= listing.cost
			drawn += 1
			makeCard({
				title = `{item.icon} {item.name}`,
				price = `{listing.cost} ⚡`,
				rarity = item.rarity,
				-- NOT dimmed and NOT locked when it costs more than you have. A card you cannot afford is
				-- the one most worth pressing: it is how a player finds out they need Volts, and the press
				-- offers the pack that covers the gap. Greyed out and inert, it just looked broken.
				onClick = function()
					Telemetry.step("Purchase", "ItemViewed", { itemId = listing.itemId })
					if affordable then
						Network:FireServer("ShopBuyRequest", listing.itemId)
					else
						RewardNotice.shortOnVolts(listing.cost)
					end
				end,
			})
		end
	end
	if drawn == 0 then
		emptyNotice(if cratesOnly then "No crates on sale right now." else "Nothing on sale right now.")
	end
end

local function paint()
	if not (panel and grid and cardTemplate) then
		return
	end
	clearGrid()
	local tab = tabById(activeTab)
	local store = Monetization.storefront()
	local needsStore = tab.source == "packs" or tab.source == "gamepasses" or tab.source == "catalog"
	if needsStore and not store then
		return emptyNotice("Loading the shop…")
	end
	if tab.source == "packs" then
		paintPacks(store)
	elseif tab.source == "gamepasses" then
		paintGamepasses(store)
	elseif tab.source == "catalog" then
		paintCatalog(store, tab.kinds or {})
	else
		paintItems(tab.source == "crates")
	end
end

-- A single purchase moves several profile fields at once (Coins, then Inventory, then the owned
-- list), and each arrives as its own change. Painting on all of them tears down and re-clones every
-- card two or three times over for one buy, so they collapse into one paint at the end of the frame.
local repaintQueued = false
local function repaint()
	if repaintQueued or not ShopController.IsOpen() then
		return
	end
	repaintQueued = true
	task.defer(function()
		repaintQueued = false
		if ShopController.IsOpen() then
			paint()
		end
	end)
end

-- The rail's art ships ONE gradient rather than the enabled/disabled pair the rest of the UI uses for
-- two-state widgets, so the selected tab is signalled by opacity instead: the inactive ones sit back.
-- No colour is written, so the design still owns the look.
local function styleTabs()
	for index, button in tabButtons do
		local tab = ShopConfig.Tabs[index]
		local on = tab ~= nil and tab.id == activeTab
		local stroke = button:FindFirstChild("OuterStroke")
		if stroke and stroke:IsA("UIStroke") then
			stroke.Transparency = if on then 0 else 0.7
		end
		button.BackgroundTransparency = if on then 0 else 0.45
		local title = button:FindFirstChild("Title")
		if title and title:IsA("TextLabel") then
			title.TextTransparency = if on then 0 else 0.35
		end
	end
end

local function selectTab(id: string)
	if activeTab == id then
		return
	end
	activeTab = id
	styleTabs()
	paint()
end

-- Entry point for anything that wants a SPECIFIC shelf — the lobby Volts pill's + goes straight to
-- the Volts packs. The tab is set before opening so setOpen's paint already draws the right shelf;
-- repaint covers the panel being open on another tab already, where setOpen never fires.
function ShopController.openTab(id: string)
	if tabById(id) then
		activeTab = id
		styleTabs()
	end
	MenuManager.open("Shop")
	repaint()
end

-- The rail's buttons are copies of one template and all still carry its name, so they are taken in
-- layout order rather than by name. Spare buttons hide; extra tabs beyond the authored count are
-- dropped rather than silently unreachable, so the rail always matches what can be opened.
local function wireTabs(rail: ScrollingFrame)
	local buttons: { GuiButton } = {}
	for _, child in rail:GetChildren() do
		if child:IsA("GuiButton") then
			table.insert(buttons, child)
		end
	end
	for index, button in buttons do
		local tab = ShopConfig.Tabs[index]
		if not tab then
			button.Visible = false
			continue
		end
		button.Visible = true
		setText(button:FindFirstChild("Title"), tab.title)
		UIAnim.bindButton(button)
		button.Activated:Connect(function()
			selectTab(tab.id)
		end)
		table.insert(tabButtons, button)
	end
	if #buttons < #ShopConfig.Tabs then
		warn(`[Shop] the rail has {#buttons} buttons for {#ShopConfig.Tabs} tabs; the rest are unreachable`)
	end
end

function ShopController.IsOpen(): boolean
	return panel ~= nil and (panel :: Frame).Visible
end

function ShopController:Init()
	-- SUPERSEDED. LobbyUI.Shop is the redesigned shop and ExclusiveShopController drives it, taking over
	-- this controller's MenuManager id. Both registering "Shop" would mean the second silently replaces
	-- the first's def, leaving one controller convinced it still owns a panel it no longer opens — so
	-- this one stands down rather than racing for it.
	--
	-- Checked FIRST, before the UI.wait below. Once the old panel is deleted from the design that wait
	-- runs its full 10 seconds and stalls the whole client boot behind it, to decide something we
	-- already know. DIRECT child of LobbyUI: "Shop" also names the hotbar tab inside LobbyHUD.
	local lobbyUI = UI.get("LobbyUI")
	for _, name in { "FullscreenShop", "Shop" } do
		local redesign = lobbyUI and lobbyUI:FindFirstChild(name)
		if redesign and redesign:IsA("GuiObject") then
			return
		end
	end

	local found = UI.wait("ShopPanel", 10)
	if not (found and found:IsA("Frame")) then
		warn("[Shop] LobbyUI.ShopPanel missing; shop disabled")
		return
	end
	panel = found :: Frame
	panel.Visible = false

	local holder = panel
	local scroll = holder:WaitForChild("Main")
	if not (scroll and scroll:IsA("ScrollingFrame")) then
		warn("[Shop] ShopPanel layout incomplete (ShopHolder.MainShopHolder.ShopScroll); shop disabled")
		panel = nil
		return
	end
	grid = scroll :: ScrollingFrame

	-- The authored scroll is two hand-laid rows of pack cards. Keep one as the template and drive the
	-- rest from a grid: a tab's length is data, and a fixed five-slot layout can't hold a roster.
	local rowA = grid:FindFirstChild("FrameA")
	local source = (rowA and rowA:FindFirstChild("1stPack")) or grid:FindFirstChildWhichIsA("Frame")
	if not source then
		warn("[Shop] no pack card to use as a template; shop disabled")
		panel = nil
		return
	end
	cardTemplate = (source :: Frame):Clone()
	clearGrid()
	for _, child in grid:GetChildren() do
		if child:IsA("UIListLayout") then
			child:Destroy()
		end
	end
	local layout = Instance.new("UIGridLayout")
	layout.CellSize = UDim2.fromOffset(150, 150)
	layout.CellPadding = UDim2.fromOffset(14, 14)
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.Parent = grid
	grid.AutomaticCanvasSize = Enum.AutomaticSize.Y
	grid.CanvasSize = UDim2.new()

	local rail = holder and holder:FindFirstChild("SelectionHolder")
	local railScroll = rail and rail:FindFirstChild("SelectionScroll")
	if railScroll and railScroll:IsA("ScrollingFrame") then
		wireTabs(railScroll)
		styleTabs()
	else
		warn("[Shop] SelectionHolder.SelectionScroll missing; the shop opens on its first tab only")
	end

	local header = holder and holder:FindFirstChild("Header")
	local close = header and header:FindFirstChild("Close")
	if close and close:IsA("GuiButton") then
		UIAnim.bindButton(close)
		close.Activated:Connect(function()
			MenuManager.close("Shop")
		end)
	else
		warn("[Shop] Header.Close missing; the panel can only be closed from outside")
	end

	MenuManager.register("Shop", {
		group = "panel",
		roots = { panel :: Instance },
		modal = true,
		freeze = false, -- a lobby overlay: keep walking while you browse
		setOpen = function(on)
			if on then
				Telemetry.step("Purchase", "ShopOpened")
				-- Rebuild BEFORE riseIn: riseIn snapshots the tree to fade it in, so cards created
				-- afterwards miss the fade and snap in at full opacity over a fading panel.
				paint()
				UIAnim.riseIn(panel)
			else
				UIAnim.sinkOut(panel)
			end
		end,
	})
end

function ShopController:Start()
	if not panel then
		return
	end

	-- The storefront is a round trip; a shop opened before it lands shows "Loading" and needs telling.
	Monetization.onStorefront(repaint)
	LimitedStock.onChange(repaint)
	Monetization.OnPaymentFinished:Connect(repaint)

	-- The server sends WHY a Volts purchase was refused; repainting alone made a refusal look
	-- identical to a success minus the balance change.
	Network.onClient("ShopResult", function(action, ok, itemId, reason, qty)
		-- Crates are the WHEEL shelf's listings and it answers for them on this same remote. Both panels
		-- would otherwise raise a toast each for one press; this one owns everything that is not a wheel.
		if CrateConfig.isCrate(itemId) then
			return repaint()
		end
		if ok == false then
			Log.printf("[Shop] %s refused for %s: %s", tostring(action), tostring(itemId), tostring(reason))
			-- The warn goes to a console the player cannot see, so until now the comment above was only
			-- half true: the repaint was still the whole answer.
			if reason == "not-enough-volts" then
				-- The TOTAL, bulk tier included: the shortfall a pack has to cover is what the press would
				-- actually have been charged, not the price of one.
				RewardNotice.shortOnVolts(ItemShopConfig.totalCostOf(itemId, tonumber(qty)))
			else
				local refused = ItemConfig.get(itemId)
				Notice.fail(REFUSAL[reason] or `Couldn't {tostring(action)} that`, {
					icon = (refused and refused.image) or IconConfig.SHOP,
				})
			end
		elseif action == "buy" then
			RewardNotice.one("Items", itemId, tonumber(qty) or 1)
		end
		repaint()
	end)

	DataController:OnReady(function()
		repaint()
		for _, field in { "Coins", "Inventory", "OwnedGamepasses", "OwnedKarts", "OwnedAbilities",
			"OwnedKartSkins", "OwnedKartModelSkins", "OwnedAbilitySkins" } do
			DataController:OnChange(field, repaint)
		end
	end)
end

return ShopController
