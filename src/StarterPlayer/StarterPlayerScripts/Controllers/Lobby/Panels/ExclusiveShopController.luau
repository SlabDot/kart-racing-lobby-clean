--!strict
--@title: ExclusiveShopController
--[[@description:
	Drives the redesigned shop at StarterGui.LobbyUI.Shop -- the category rail (Wheels / Bundles /
	Volts / Codes) over a scrolling body. Replaces the older ShopPanel: it takes over the SAME
	MenuManager id ("Shop"), so the hotbar button, the X key and every grouped-panel rule keep working
	untouched, and ShopController stands down when this exists.

	Shop.Main is ONE authored page under a UIListLayout, not four swappable screens: the sections are
	stacked to be scrolled past. So nothing here shows or hides one -- the rail SCROLLS the body to a
	section, and scrolling by hand moves the rail's highlight back.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)
local PolicyConfig = require(ReplicatedStorage.Config.PolicyConfig)
local Network = require(ReplicatedStorage.Scripts.Network)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local PadHint = require(SharedUI:WaitForChild("PadHint"))
local Money = require(SharedUI:WaitForChild("Money"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local DataController = require(Controllers:WaitForChild("DataController"))
local ShopCodes = require(script.Parent:WaitForChild("ShopCodes"))
local ShopWheels = require(script.Parent:WaitForChild("ShopWheels"))
local ShopBundles = require(script.Parent:WaitForChild("ShopBundles"))

local ExclusiveShopController = {}

local MENU_ID = "Shop"
local player = Players.LocalPlayer

-- Where each category sits on the page: its HEADING, not its body, so scrolling to Volts puts the
-- word Volts at the top of the window rather than the first card under it.
local TAB_ANCHOR: { [string]: string } = {
	Wheels = "WheelsText",
	Bundles = "BundlesText",
	Volts = "VoltsText",
	Codes = "CodesText",
}
-- The bundles BODY is authored as "Bundles1" while every other section is named after its tab. Listed
-- rather than renamed in Studio: the art is the designer's, and a section this code cannot find is a
-- shelf that silently never binds -- which is exactly what happened to the bundle cards.
local BUNDLE_SECTION = "Bundles1"
-- Rail order, which is also the authored child order. Daily is authored on the rail with no section
-- on the page; it stays hidden until one exists rather than lighting up and going nowhere.
local TAB_ORDER = { "Wheels", "Bundles", "Volts", "Codes" }
local SECTION_NAMES = { "WheelsText", "Wheels", "BundlesText", BUNDLE_SECTION, "VoltsText", "Volts", "CodesText", "Codes" }
local DEFAULT_TAB = "Wheels"

local CARD_MOTION = { hover = 1.06, press = 0.96, lift = 4, wobble = 5 }
local TAB_MOTION = { hover = 1.05, press = 0.95, wobble = 4 }
local CLOSE_MOTION = { hover = 1.1, press = 0.9, wobble = 7 }
local SECTION_GAP = 0.045
local TAB_PUNCH = 1.12
local GLOW_PULSE = 1.04
local GLOW_PERIOD = 2.4
-- A programmatic scroll takes about half a second to settle, and every frame of it fires the same
-- CanvasPosition signal the scroll-spy listens to. Without this the spy would fight the spring.
local SPY_MUTE = 0.65
-- How long a tab keeps re-measuring where its heading ended up. Longer than the spring on purpose: it
-- has to outlast revealPage's stagger (8 sections at SECTION_GAP, plus each one's own travel), which
-- is the window where a heading is still moving under the target we took.
local AIM_HOLD = 1.1

local shop: Frame?
local body: ScrollingFrame?
local categories: { [string]: ImageButton } = {}
local sections: { [string]: GuiObject } = {}
local packCards: { { card: Frame, product: string } } = {}
local activeTab: string? = nil
local glowStops: { () -> () } = {}
local spyMutedUntil = 0
-- Selection is TWO authored differences, not one: the gradient swap below and an opacity step on the
-- button itself. Read off the art at Init -- the rail ships one tab already selected, so both states
-- are on screen to measure rather than numbers to invent here.
local tabBg = { selected = 0, resting = 0.5 }

-- Sections were once authored with duplicate names (two "Codes", two "Wheels"), and FindFirstChild
-- silently returned whichever came first -- an invisible leftover, in the case that mattered. Prefer
-- the visible one and say so, because the failure is otherwise a tab that does nothing.
local function findSection(scroll: Instance, name: string): GuiObject?
	local hit: GuiObject?
	local seen = 0
	for _, child in scroll:GetChildren() do
		if child.Name == name and child:IsA("GuiObject") then
			seen += 1
			if child.Visible or not hit then
				hit = child
			end
		end
	end
	if seen > 1 then
		warn(`[ExclusiveShop] Shop.Main has {seen} children named {name}; using the visible one`)
	end
	return hit
end

local function setText(parent: Instance, childName: string, text: string)
	local label = parent:FindFirstChild(childName)
	if label and label:IsA("TextLabel") then
		label.Text = text
	end
end

-- Two-state authored art: each rail button ships a `Selected` UIGradient alongside its resting one, on
-- the button AND on its Title. Selecting enables one and disables the other rather than recolouring
-- anything by hand -- the look is the designer's in both states.
local function paintTab(name: string, selected: boolean)
	local btn = categories[name]
	if not btn then
		return
	end
	local alpha = if selected then tabBg.selected else tabBg.resting
	btn.BackgroundTransparency = alpha
	-- UIAnim.fadeTree memoises the FIRST transparency it ever sees as the authored one and restores to
	-- it, permanently. Without this a tab that changed state after that memo would snap back to the old
	-- opacity the next time the panel fades in.
	btn:SetAttribute("_uiFadeBaseBackgroundTransparency", alpha)

	for _, node in { btn :: Instance, btn:FindFirstChild("Title") :: Instance? } do
		if node then
			local on = node:FindFirstChild("Selected")
			local off = node:FindFirstChild("UIGradient")
			if on and on:IsA("UIGradient") then
				on.Enabled = selected
			end
			-- Only when a Selected twin exists: the resting gradient IS the look on a button that never
			-- authored a selected state, and disabling it would leave it flat.
			if off and off:IsA("UIGradient") and on then
				off.Enabled = not selected
			end
		end
	end
end

local function markTab(name: string)
	if activeTab == name then
		return
	end
	activeTab = name
	for _, tabName in TAB_ORDER do
		paintTab(tabName, tabName == name)
	end
end

-- Where the section's heading sits in canvas space. AbsolutePosition is viewport space, so the
-- window's own offset comes off it and the canvas is already scrolled by CanvasPosition.
local function canvasTop(section: GuiObject): number
	local scroll = body :: ScrollingFrame
	return math.max(0, section.AbsolutePosition.Y - scroll.AbsolutePosition.Y + scroll.CanvasPosition.Y)
end

-- The rail can be short: a section the art doesn't ship has no tab to press. Read live rather than
-- cached so anything that hides a shelf is reflected without telling this list about it.
local function visibleTabs(): { string }
	local out: { string } = {}
	for _, name in TAB_ORDER do
		local btn = categories[name]
		local anchor = sections[TAB_ANCHOR[name] or ""]
		if (not btn or btn.Visible) and anchor and anchor.Visible then
			table.insert(out, name)
		end
	end
	return out
end

local function maxScroll(): number
	local scroll = body :: ScrollingFrame
	return math.max(0, scroll.AbsoluteCanvasSize.Y - scroll.AbsoluteWindowSize.Y)
end

-- Where a tab parks the page. The two ENDS of the rail go to the ends of the page rather than to their
-- heading: the first tab's heading sits under a PaddingTop spacer, so aiming at it leaves a sliver of
-- page above and reads as not quite having got there, and the last tab's heading cannot reach the top
-- at all -- there is less than a window of page below it. Everything in between is its heading.
local function targetFor(name: string, anchor: GuiObject): number
	local shown = visibleTabs()
	if name == shown[1] then
		return 0
	elseif name == shown[#shown] then
		return maxScroll()
	end
	return canvasTop(anchor)
end

local scrollGen = 0

-- Aim the page, and KEEP aiming while it settles. One measurement is not enough: the sections are
-- still flying in for the first moments after the panel opens, and Main sizes its own canvas from its
-- content, so a shelf that finishes binding late moves both the headings below it and the bottom of
-- the page. Re-measuring per frame is a no-op once the page holds still, and the difference test keeps
-- the spring from being re-goaled for nothing.
local function scrollTo(name: string, anchor: GuiObject)
	local scroll = body :: ScrollingFrame
	scrollGen += 1
	local gen = scrollGen
	-- Drop the spring's remembered position before aiming it. It survives between presses, so after the
	-- player drags the page by hand -- or after the engine clamps a target that ran past the end of the
	-- canvas -- it holds a position the canvas is no longer at, and the next press yanks there before it
	-- starts moving.
	UIAnim.reseat(scroll, "CanvasPosition")
	local target = targetFor(name, anchor)
	UIAnim.springTo(scroll, { CanvasPosition = Vector2.new(0, target) })
	task.spawn(function()
		local deadline = os.clock() + AIM_HOLD
		while os.clock() < deadline and gen == scrollGen and body do
			RunService.RenderStepped:Wait()
			local want = targetFor(name, anchor)
			if math.abs(want - target) > 1 then
				target = want
				spyMutedUntil = os.clock() + SPY_MUTE
				UIAnim.springTo(scroll, { CanvasPosition = Vector2.new(0, target) })
			end
		end
	end)
end

local function selectTab(name: string)
	local anchor = sections[TAB_ANCHOR[name] or ""]
	if not (anchor and anchor.Visible and body) then
		return
	end
	local changed = activeTab ~= name
	markTab(name)
	spyMutedUntil = os.clock() + SPY_MUTE
	scrollTo(name, anchor)
	if changed then
		UiSound.play(UiSound.TICK, 0.35)
		local btn = categories[name]
		if btn then
			UIAnim.punch(btn, TAB_PUNCH)
		end
	end
end

-- Scrolling by hand moves the highlight: the rail is a map of one page, so it has to agree with where
-- the page actually is. The lowest heading still at or above the window top wins.
local function syncTabToScroll()
	if os.clock() < spyMutedUntil or not body then
		return
	end
	local scroll = body :: ScrollingFrame
	local top = scroll.CanvasPosition.Y
	local best, bestY = nil, -math.huge
	for _, name in TAB_ORDER do
		local anchor = sections[TAB_ANCHOR[name] or ""]
		if anchor and anchor.Visible then
			local y = canvasTop(anchor)
			if y <= top + 4 and y > bestY then
				best, bestY = name, y
			end
		end
	end
	-- The two ENDS of the page belong to the two ends of the rail, matching where targetFor parks them.
	-- The bottom is the case that matters: every heading within one window of it is unreachable (the
	-- engine clamps the canvas first), so without this the last tab scrolls as far as it can and the
	-- highlight then drops back to the section above, which reads as the press not having worked.
	local limit = maxScroll()
	local shown = visibleTabs()
	if top <= 4 then
		best = shown[1]
	elseif limit > 0 and top >= limit - 4 then
		best = shown[#shown]
	end
	if best then
		markTab(best)
	end
end

local function stopGlows()
	for _, stop in glowStops do
		stop()
	end
	table.clear(glowStops)
end

-- pulse() runs a loop per node, so the whole set is started on open and dropped on close: leaving them
-- running would stack another set on every open.
local function startGlows()
	stopGlows()
	local scroll = body
	if not scroll then
		return
	end
	for _, d in scroll:GetDescendants() do
		if d:IsA("ImageLabel") and d.Name == "Glow" then
			table.insert(glowStops, UIAnim.pulse(d, GLOW_PULSE, GLOW_PERIOD))
		end
	end
end

local function revealPage()
	local shown: { GuiObject } = {}
	for _, name in SECTION_NAMES do
		local section = sections[name]
		if section and section.Visible then
			table.insert(shown, section)
		end
	end
	if #shown > 0 then
		UIAnim.staggerIn(shown, SECTION_GAP)
	end
end

-- VOLT PACKS ----------------------------------------------------------------

local function packSlots(voltsSection: GuiObject): { Frame }
	local slots: { Frame } = {}
	for _, rowName in { "Top", "Bottom" } do
		local row = voltsSection:FindFirstChild(rowName)
		if row then
			for _, card in row:GetChildren() do
				if card:IsA("Frame") then
					table.insert(slots, card)
				end
			end
		end
	end
	return slots
end

-- Prices come from the live storefront, never from config: a product's Robux price is set on the
-- dashboard, so the number here has to be the one Roblox will actually charge. Split out of bindPacks
-- so it can run again when the storefront lands or moves.
local function repaintPrices()
	local store = Monetization.storefront()
	local byProduct = {}
	if type(store) == "table" and type(store.products) == "table" then
		for _, row in store.products do
			byProduct[row.product] = row.robux
		end
	end
	for _, slot in packCards do
		local buy = slot.card:FindFirstChild("Buy")
		local label = buy and buy:FindFirstChildWhichIsA("TextLabel", true)
		if label then
			local robux = byProduct[slot.product]
			label.Text = if type(robux) == "number" then Money.robux(robux) else "…"
		end
	end
end

-- The art hand-lays five cards (three on Top, two on Bottom) but the roster is data. Fill in order and
-- hide the rest, so adding a pack to the config lights a card with no art work.
local function bindPacks(voltsSection: GuiObject)
	local slots = packSlots(voltsSection)
	local packs: { any } = {}
	for _, p in ShopConfig.Products do
		-- `shelf` rows are products sold somewhere else on this page (the Exclusive Wheel's bulk tiers);
		-- they price off the same storefront but they are not Volt packs.
		if not (p.hidden or p.shelf) then
			table.insert(packs, p)
		end
	end

	for i, card in slots do
		local pack = packs[i]
		if not pack then
			card.Visible = false
			continue
		end
		card.Visible = true
		setText(card, "Title", pack.title or pack.product)
		local volts = pack.grant and pack.grant.volts
		if volts then
			setText(card, "Amount", "+" .. Money.comma(volts))
		end

		local buy = card:FindFirstChild("Buy")
		if not (buy and buy:IsA("GuiButton")) then
			warn(`[ExclusiveShop] pack card {card.Name} has no Buy button; it cannot be purchased`)
			continue
		end
		buy.Active = true
		table.insert(packCards, { card = card, product = pack.product })

		-- `card` as the motion target so the WHOLE card lifts on hover, not the little buy chip.
		local glow = card:FindFirstChild("Glow")
		local opts = table.clone(CARD_MOTION) :: any
		opts.target = card
		opts.lights = if glow and glow:IsA("GuiObject") then { glow } else nil
		UIAnim.bindButton(buy, opts)
		buy.Activated:Connect(function()
			UIAnim.punch(card, 1.08)
			-- TICK pitched up, which is how this codebase spells "click" — there is no CLICK cue.
			UiSound.play(UiSound.TICK, 0.45, 1.6)
			Telemetry.step("Purchase", "ItemViewed", { itemId = pack.product })
			Monetization:PromptProduct(pack.product)
		end)
	end

	if #packs > #slots then
		warn(string.format(
			"[ExclusiveShop] %d Volt packs configured but only %d authored cards — %d are unreachable",
			#packs, #slots, #packs - #slots))
	end
end

-- HEADER --------------------------------------------------------------------

-- Match on the instance name, with the authored Title copy as a fallback. Copy is the designer's and
-- moves ("Restock Now" became "Refresh Now"); the name is the contract.
local function headerButton(header: Instance, name: string, titleText: string): (GuiObject?, GuiButton?)
	local art = header:FindFirstChild(name)
	if not art then
		for _, child in header:GetChildren() do
			local title = child:FindFirstChild("Title")
			if title and title:IsA("TextLabel") and title.Text == titleText then
				art = child
				break
			end
		end
	end
	if not (art and art:IsA("GuiObject")) then
		return nil, nil
	end
	return art, art:FindFirstChildWhichIsA("GuiButton", true)
end

-- LIFECYCLE -----------------------------------------------------------------

-- Where the page was when a card sent the player off to the garage. Leaving the garage puts them back
-- on the same shelf: they went to LOOK at a drop, and coming back to the top of the shop reads as
-- having lost their place rather than as having finished.
local returnMark: { canvas: Vector2, tab: string? }? = nil

function ExclusiveShopController.armReturn()
	if not body then
		return
	end
	returnMark = { canvas = (body :: ScrollingFrame).CanvasPosition, tab = activeTab }
end

local function setOpen(open: boolean)
	local frame = shop
	if not frame then
		return
	end
	if open then
		repaintPrices()
		ShopWheels.refreshPrices()
		ShopBundles.refreshPrices()
		ShopWheels.refresh(tonumber(DataController:Get("Coins")) or 0)
		-- Init marks the default tab but cannot scroll (a closed panel has no geometry to measure), so
		-- the page has to actually BE at the top for that mark to be true. Without this the shop reopens
		-- wherever it was left -- parked on Codes under a rail lit for Wheels. The return breadcrumb
		-- restores its own position after this, on a later defer, so it still wins.
		if body then
			UIAnim.reseat(body :: ScrollingFrame, "CanvasPosition")
			;(body :: ScrollingFrame).CanvasPosition = Vector2.zero
			spyMutedUntil = os.clock() + SPY_MUTE
			markTab(DEFAULT_TAB)
		end
		frame.Visible = true
		-- After Visible, and deferred once more: the spray cans are framed off each pip's AbsoluteSize,
		-- which is still zero until the layout has run for a frame.
		task.defer(ShopWheels.mountSprays)
		UIAnim.riseIn(frame, 34)
		local rail: { GuiObject } = {}
		for _, name in TAB_ORDER do
			local btn = categories[name]
			if btn then
				table.insert(rail, btn)
			end
		end
		if #rail > 0 then
			UIAnim.staggerIn(rail, 0.04)
		end
		revealPage()
		startGlows()
		ShopWheels.setActive(true)
		ShopBundles.setActive(true)
		Telemetry.step("Purchase", "ShopOpened")
	else
		stopGlows()
		ShopWheels.setActive(false)
		ShopBundles.setActive(false)
		UIAnim.sinkOut(frame, 28, function()
			if not MenuManager.isOpen(MENU_ID) then
				frame.Visible = false
			end
		end)
	end
end

function ExclusiveShopController:Init()
	local lobbyUI = UI.get("LobbyUI") or player:WaitForChild("PlayerGui"):FindFirstChild("LobbyUI")
	-- DIRECT child: the hotbar tab inside LobbyHUD is also called "Shop", and a depth search could
	-- return either.
	local found = lobbyUI and lobbyUI:FindFirstChild("Shop")
	if not (found and found:IsA("Frame")) then
		warn("[ExclusiveShop] LobbyUI.Shop missing; the redesigned shop is disabled (ShopController keeps the old panel)")
		return
	end
	shop = found :: Frame
	local frame = shop :: Frame
	frame.Visible = false

	local header = frame:FindFirstChild("Header")
	if header then
		local closeArt, closeHit = headerButton(header, "Close", "Close")
		if closeHit then
			UIAnim.bindButton(closeHit, { target = closeArt or closeHit, hover = CLOSE_MOTION.hover,
				press = CLOSE_MOTION.press, wobble = CLOSE_MOTION.wobble })
			closeHit.Activated:Connect(function()
				MenuManager.close(MENU_ID)
			end)
			if closeArt then
				-- Circle already closes the top menu (MenuManager's BACK_PAD); badge only, or the press
				-- would run the close twice.
				PadHint.attach(closeArt, PadHint.BACK, { scale = 0.55 })
			end
		else
			warn("[ExclusiveShop] Header 'Close' button missing; the panel can only be closed from outside")
		end

		-- Refresh is the stock shelf's own screen, which already exists as its own menu.
		local restockArt, restockHit = headerButton(header, "RestockNow", "Refresh Now")
		if restockHit then
			UIAnim.bindButton(restockHit, { target = restockArt or restockHit, hover = CLOSE_MOTION.hover,
				press = CLOSE_MOTION.press, wobble = CLOSE_MOTION.wobble })
			restockHit.Activated:Connect(function()
				UiSound.play(UiSound.TICK, 0.45, 1.6)
				MenuManager.open("StockShop")
			end)
		else
			warn("[ExclusiveShop] Header 'RestockNow' button missing; the shelf can only be opened with U")
		end
	end

	local scroll = frame:FindFirstChild("Main")
	if scroll and scroll:IsA("ScrollingFrame") then
		body = scroll :: ScrollingFrame
		for _, name in SECTION_NAMES do
			local section = findSection(scroll, name)
			if section then
				sections[name] = section
			end
		end
		if sections.Wheels then
			-- The crate previews deep-link into the garage on their own; Volts is the one drop with no
			-- home out there, so it comes back to the packs further down this same page.
			ShopWheels.bind(sections.Wheels, {
				toVolts = function()
					selectTab("Volts")
				end,
				armReturn = ExclusiveShopController.armReturn,
			})
		end
		if sections[BUNDLE_SECTION] then
			ShopBundles.bind(sections[BUNDLE_SECTION])
		end
		if sections.Volts then
			bindPacks(sections.Volts)
		end
		if sections.Codes then
			ShopCodes.bind(sections.Codes)
		end
		scroll:GetPropertyChangedSignal("CanvasPosition"):Connect(syncTabToScroll)
	else
		warn("[ExclusiveShop] Shop.Main scroll missing; the shop body is empty")
	end

	local rail = frame:FindFirstChild("Categories")
	if rail then
		for _, name in TAB_ORDER do
			local btn = rail:FindFirstChild(name)
			if btn and btn:IsA("ImageButton") then
				categories[name] = btn
				btn.Active = true
				UIAnim.bindButton(btn, TAB_MOTION)
				btn.Activated:Connect(function()
					selectTab(name)
				end)
			else
				warn(`[ExclusiveShop] category button {name} missing from the rail`)
			end
		end
	else
		warn("[ExclusiveShop] Categories rail missing; the shop opens on one tab only")
	end

	-- Read both opacity states off the art BEFORE anything repaints one of them away.
	for _, name in TAB_ORDER do
		local btn = categories[name]
		local sel = btn and btn:FindFirstChild("Selected")
		if btn and sel and sel:IsA("UIGradient") then
			if sel.Enabled then
				tabBg.selected = btn.BackgroundTransparency
			else
				tabBg.resting = btn.BackgroundTransparency
			end
		end
	end

	-- The rail opens marked, not scrolled: a closed panel has no laid-out geometry to measure a canvas
	-- offset from, and the page starts at its top anyway.
	markTab(visibleTabs()[1] or DEFAULT_TAB)

	MenuManager.register(MENU_ID, {
		group = "panel",
		roots = { frame },
		modal = true,
		freeze = false, -- a lobby overlay: keep walking while you browse
		setOpen = setOpen,
	})
end

function ExclusiveShopController:Start()
	if not shop then
		return
	end

	-- The policy lookup is a web call the server makes on join, so the answer routinely lands after this
	-- panel is built and can land while it is open. Only the wheels repaint off it: the shelf stays where
	-- it is and its cards say they can't be bought.
	player:GetAttributeChangedSignal(PolicyConfig.ATTR):Connect(ShopWheels.refreshPrices)

	-- Prices land after Init: the storefront is a round trip, and a panel painted once at boot shows
	-- "…" forever on a slow join.
	Monetization.onStorefront(function()
		repaintPrices()
		ShopWheels.refreshPrices()
		ShopBundles.refreshPrices()
	end)

	DataController:OnReady(function()
		ShopWheels.refresh(tonumber(DataController:Get("Coins")) or 0)
		repaintPrices()
		DataController:OnChange("Coins", function(new)
			ShopWheels.refresh(tonumber(new) or 0)
		end)
		DataController:OnChange("OwnedGamepasses", function()
			repaintPrices()
			ShopBundles.refreshPrices()
		end)
	end)

	-- Coming back from a deep-link. Deferred twice over: once so the garage's own close finishes its
	-- bookkeeping before another panel opens, and once more inside setOpen's paint so the canvas is
	-- restored after the page has been laid out rather than before it.
	MenuManager.observe(function(id, open)
		if id ~= "Garage" or open or not returnMark then
			return
		end
		local mark = returnMark
		returnMark = nil
		task.defer(function()
			MenuManager.open(MENU_ID)
			task.defer(function()
				if not body then
					return
				end
				spyMutedUntil = os.clock() + SPY_MUTE -- the jump is ours; don't let the scroll-spy fight it
				UIAnim.reseat(body :: ScrollingFrame, "CanvasPosition") -- a hand-set canvas the spring must not undo
				;(body :: ScrollingFrame).CanvasPosition = mark.canvas
				if mark.tab then
					markTab(mark.tab)
				end
			end)
		end)
	end)

	Network.OnClientEvent("ShopResult"):Connect(function(action, ok, itemId, reason, qty)
		local label = ShopWheels.nameOf(itemId)
		if action ~= "buy" or not label then
			return -- someone else's listing; the backpack shop owns those toasts
		end
		local count = tonumber(qty) or 1
		if ok then
			UiSound.play(UiSound.REWARD, 0.55, nil, true)
			Notice.ok("Purchased", if count > 1 then `{label} ×{count}` else label)
		elseif reason == "policy" then
			-- Its own toast, not "Can't buy <thing>": the answer is about the account, not the item, and
			-- naming the crate reads as "try a different one".
			Notice.fail(PolicyConfig.REFUSAL_TITLE, PolicyConfig.REFUSAL_BODY)
		else
			Notice.fail("Can't buy", if reason == "not-enough-volts" then "Not enough Volts." else label)
		end
	end)
end

return ExclusiveShopController
