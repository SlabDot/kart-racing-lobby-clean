--!strict
--@title: ExclusiveShopController
--[[@description:
	Drives the redesigned shop at StarterGui.LobbyUI.Shop -- the "Exclusive Shop" screen with the
	category rail (Crates / Bundles / Volts / Codes / Daily) and a scrolling body. Replaces the older
	ShopPanel: it takes over the SAME MenuManager id ("Shop"), so the hotbar button, the X key and
	every grouped-panel rule keep working untouched, and ShopController stands down when this exists.

	Shop.Main is ONE authored page under a UIListLayout, not five swappable screens: the sections are
	stacked to be scrolled past. So nothing here shows or hides one -- what Studio ships visible is
	what the player sees, and the rail SCROLLS the body to a section instead of filtering to it.

	Volts sells ShopConfig.Products through MonetizationController; the rest of the page is authored
	art with no backend yet.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local PadHint = require(SharedUI:WaitForChild("PadHint"))
local Money = require(SharedUI:WaitForChild("Money"))
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))

local ExclusiveShopController = {}

local MENU_ID = "Shop"
local player = Players.LocalPlayer

-- Where each category sits on the page. Its heading, not its body: scrolling to "Volts" should put
-- the word Volts at the top of the window, not the first card under it. Bundles and Daily are drawn
-- on the rail with no section on the page, so they have nowhere to go and stay inert.
local TAB_ANCHOR: { [string]: string } = {
	Crates = "CratesText",
	Volts = "VoltsText",
	Codes = "CodesText",
}
local SECTION_NAMES = { "CratesText", "Crates", "VoltsText", "Volts", "CodesText", "Codes" }
-- Rail order, which is also the authored child order.
local TAB_ORDER = { "Crates", "Bundles", "Volts", "Codes", "Daily" }
local DEFAULT_TAB = "Volts" -- the one tab that actually sells something today

-- Motion. Everything here is spring-based through UIAnim (never raw TweenService) so it composes with
-- the scale the authored art already carries.
local CARD_MOTION = { hover = 1.06, press = 0.96, lift = 4, wobble = 5 }
local TAB_MOTION = { hover = 1.05, press = 0.95, wobble = 4 }
local CLOSE_MOTION = { hover = 1.1, press = 0.9, wobble = 7 }
local SECTION_GAP = 0.045 -- stagger between cards dealing into a tab
local TAB_PUNCH = 1.12
local GLOW_PULSE = 1.04
local GLOW_PERIOD = 2.4

local shop: Frame?
local body: ScrollingFrame?
local categories: { [string]: ImageButton } = {}
local sections: { [string]: GuiObject } = {}
local activeTab: string? = nil
local glowStops: { () -> () } = {}

-- The header carries TWO ImageLabels both named "Close"; they are told apart by their Title text
-- ("Close" vs "Restock Now"). Naming is the designer's, so match on the copy rather than on order,
-- which would silently swap the buttons the first time the layout is rearranged.
local function headerButton(header: Instance, titleText: string): (GuiObject?, GuiButton?)
	for _, child in header:GetChildren() do
		local title = child:FindFirstChild("Title")
		if title and title:IsA("TextLabel") and title.Text == titleText then
			local hit = child:FindFirstChildWhichIsA("GuiButton", true)
			return (if child:IsA("GuiObject") then child else nil), hit
		end
	end
	return nil, nil
end

-- Two-state authored art: each rail button ships its own `Selected` UIGradient alongside the resting
-- one, on the button AND on its Title. Selecting a tab enables one and disables the other rather than
-- recolouring anything by hand -- the look is the designer's in both states.
local function paintTab(name: string, selected: boolean)
	local btn = categories[name]
	if not btn then
		return
	end
	for _, node in { btn :: Instance, btn:FindFirstChild("Title") :: Instance? } do
		if node then
			local on = node:FindFirstChild("Selected")
			local off = node:FindFirstChild("UIGradient")
			if on and on:IsA("UIGradient") then
				on.Enabled = selected
			end
			-- Only when a Selected twin exists: the resting gradient IS the look on a button that
			-- never authored a selected state, and disabling it would leave it flat.
			if off and off:IsA("UIGradient") and on then
				off.Enabled = not selected
			end
		end
	end
end

local function stopGlows()
	for _, stop in glowStops do
		stop()
	end
	table.clear(glowStops)
end

-- pulse() runs a loop per node, so the whole set is started on open and dropped on close: leaving
-- them running would stack another set on every open.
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

-- The page deals in on open, one section after another. Top-level sections only: a section's children
-- are layout rows (Volts.Top / Volts.Bottom) that carry their own cards, and going a level deeper
-- would deal five cards in five different rhythms.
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

-- Where the section's heading sits in canvas space. AbsolutePosition is viewport space, so the
-- window's own offset comes off it and the canvas is already scrolled by CanvasPosition.
local function canvasTop(section: GuiObject): number
	local scroll = body :: ScrollingFrame
	return math.max(0, section.AbsolutePosition.Y - scroll.AbsolutePosition.Y + scroll.CanvasPosition.Y)
end

-- Selecting a category SCROLLS to it. Nothing is shown or hidden: the sections are one authored page,
-- and a rail that hid four fifths of it left the scroller with almost nothing to scroll.
local function selectTab(name: string)
	if activeTab == name then
		return
	end
	local anchorName = TAB_ANCHOR[name]
	local anchor = anchorName and sections[anchorName]
	-- Bundles and Daily are drawn on the rail with nothing on the page, and so is a section the design
	-- still has switched off. Nowhere to scroll, so the rail keeps its current selection rather than
	-- lighting a tab that changed nothing.
	if not (anchor and anchor.Visible and body) then
		return
	end
	activeTab = name

	for _, tabName in TAB_ORDER do
		paintTab(tabName, tabName == name)
	end

	UIAnim.springTo(body :: ScrollingFrame, { CanvasPosition = Vector2.new(0, canvasTop(anchor)) })
	UiSound.play(UiSound.TICK, 0.35)
	local btn = categories[name]
	if btn then
		UIAnim.punch(btn, TAB_PUNCH)
	end
end

-- VOLT PACKS ----------------------------------------------------------------
-- The art hand-lays five cards (three on Top, two on Bottom) but the roster is data: ShopConfig has
-- three visible packs today. Fill in order and hide the rest, which is the same "spare buttons hide"
-- rule the old rail used -- adding a fourth pack to the config lights the fourth card with no art work.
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

local function setText(parent: Instance, childName: string, text: string)
	local label = parent:FindFirstChild(childName)
	if label and label:IsA("TextLabel") then
		label.Text = text
	end
end

local function bindPacks(voltsSection: GuiObject)
	local slots = packSlots(voltsSection)
	local packs: { any } = {}
	for _, p in ShopConfig.Products do
		if not p.hidden then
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
			setText(card, "Amount", "+" .. tostring(volts))
		end

		local buy = card:FindFirstChild("Buy")
		if buy and buy:IsA("GuiButton") then
			buy.Active = true
			-- Price onto whatever text the Buy chip authored, if any. Prices come from the live
			-- storefront rather than config: a product's Robux price is set on the dashboard, so the
			-- number here has to be the one Roblox will actually charge.
			local priceLabel = buy:FindFirstChildWhichIsA("TextLabel", true)
			if priceLabel then
				local ok, store = pcall(Monetization.storefront)
				local entry = if ok and type(store) == "table" then (store :: any)[pack.product] else nil
				local robux = if type(entry) == "table" then entry.robux or entry.price else entry
				priceLabel.Text = if type(robux) == "number" then Money.robux(robux) else "…"
			end
			-- `card` as the motion target so the WHOLE card lifts on hover, not the little buy chip;
			-- `lights` breathes the authored glow up as you point at it.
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
		else
			warn(`[ExclusiveShop] pack card {card.Name} has no Buy button; it cannot be purchased`)
		end
	end

	if #packs > #slots then
		warn(string.format(
			"[ExclusiveShop] %d Volt packs configured but only %d authored cards — %d are unreachable",
			#packs, #slots, #packs - #slots))
	end
end

-- LIFECYCLE -----------------------------------------------------------------

local function setOpen(open: boolean)
	local frame = shop
	if not frame then
		return
	end
	if open then
		frame.Visible = true
		UIAnim.riseIn(frame, 34)
		-- The rail deals in behind the panel so the screen assembles rather than appearing whole.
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
		-- Re-deal the body too: selectTab early-outs when the tab has not changed, so drive the
		-- reveal directly rather than relying on a switch that will not happen.
		revealPage()
		startGlows()
		Telemetry.step("Purchase", "ShopOpened")
	else
		stopGlows()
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
	;(shop :: Frame).Visible = false

	local frame = shop :: Frame
	local header = frame:FindFirstChild("Header")
	if header then
		local closeArt, closeHit = headerButton(header, "Close")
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

		-- Restock is the stock shelf's own screen, which already exists as its own menu.
		local restockArt, restockHit = headerButton(header, "Restock Now")
		if restockHit then
			UIAnim.bindButton(restockHit, { target = restockArt or restockHit, hover = CLOSE_MOTION.hover,
				press = CLOSE_MOTION.press, wobble = CLOSE_MOTION.wobble })
			restockHit.Activated:Connect(function()
				-- TICK pitched up, which is how this codebase spells "click" — there is no CLICK cue.
				UiSound.play(UiSound.TICK, 0.45, 1.6)
				MenuManager.open("StockShop")
			end)
		end
	end

	local scroll = frame:FindFirstChild("Main")
	if scroll and scroll:IsA("ScrollingFrame") then
		body = scroll :: ScrollingFrame
		for _, name in SECTION_NAMES do
			local section = scroll:FindFirstChild(name)
			if section and section:IsA("GuiObject") then
				sections[name] = section
			end
		end
		local volts = sections.Volts
		if volts then
			bindPacks(volts)
		end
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

	-- The rail opens marked, not scrolled: a closed panel has no laid-out geometry to measure a canvas
	-- offset from, and the page starts at its top anyway.
	activeTab = DEFAULT_TAB
	for _, tabName in TAB_ORDER do
		paintTab(tabName, tabName == DEFAULT_TAB)
	end

	MenuManager.register(MENU_ID, {
		group = "panel",
		roots = { frame },
		modal = true,
		freeze = false, -- a lobby overlay: keep walking while you browse
		setOpen = setOpen,
	})
end

function ExclusiveShopController:Start() end

return ExclusiveShopController
