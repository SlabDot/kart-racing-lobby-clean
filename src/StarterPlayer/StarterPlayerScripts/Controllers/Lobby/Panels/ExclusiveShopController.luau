--!strict
--@title: ExclusiveShopController
--[[@description:
	Drives the redesigned shop -- the category rail (Wheels / Bundles / Volts / Codes) over a scrolling
	body. Replaces the older ShopPanel: it takes over the SAME MenuManager id ("Shop"), so the hotbar
	button, the X key and every grouped-panel rule keep working untouched, and ShopController stands
	down when this exists.

	Main is ONE authored page under a UIListLayout, not four swappable screens: the sections are
	stacked to be scrolled past. So nothing here shows or hides one -- the rail SCROLLS the body to a
	section, and scrolling by hand moves the rail's highlight back.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local PolicyConfig = require(ReplicatedStorage.Config.PolicyConfig)
local ItemShopConfig = require(ReplicatedStorage.Config.ItemShopConfig)
local Network = require(ReplicatedStorage.Scripts.Network)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local PlayerState = require(SharedUI:WaitForChild("PlayerState"))
local PadHint = require(SharedUI:WaitForChild("PadHint"))
local Money = require(SharedUI:WaitForChild("Money"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local RewardNotice = require(SharedUI:WaitForChild("RewardNotice"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local DataController = require(Controllers:WaitForChild("DataController"))
local ShopAudio = require(script.Parent:WaitForChild("ShopAudio"))
local ShopCodes = require(script.Parent:WaitForChild("ShopCodes"))
local ShopWheels = require(script.Parent:WaitForChild("ShopWheels"))
local ShopBundles = require(script.Parent:WaitForChild("ShopBundles"))
local ShopLimited = require(script.Parent:WaitForChild("ShopLimited"))
local ShopHourly = require(script.Parent:WaitForChild("ShopHourly"))
local ShopGift = require(script.Parent:WaitForChild("ShopGift"))

local ExclusiveShopController = {}

local MENU_ID = "Shop"
local player = Players.LocalPlayer

-- The fullscreen art supersedes the boxed panel; both ship in StarterGui, so prefer by order here
-- rather than by deleting one in Studio.
local PANEL_NAMES = { "FullscreenShop", "Shop" }
-- The fullscreen page has no chrome of its own: it is drawn over a backdrop that lives in its own
-- ScreenGui, below everything (DisplayOrder -1000), so the lobby chrome still reads on top of it.
local BACKDROP_SCREEN = "ModalBackgrounds"
local BACKDROP = "GreenBackground"

-- Where each category sits on the page: its HEADING, not its body, so scrolling to Volts puts the
-- word Volts at the top of the window rather than the first card under it.
local TAB_ANCHOR: { [string]: string } = {
	Wheels = "WheelsText",
	Bundles = "BundlesText",
	Volts = "VoltsText",
	Codes = "CodesText",
	Hourly = "HourlyText",
	-- Anchor only: Limited has no rail button (see TAB_ORDER). It is what an OpenTo("Limited") would
	-- scroll to -- nothing calls one today, and the shelf is reached by scrolling past the bundles.
	Limited = "LimitedText",
}
-- The bundles BODY is authored as "Bundle" (singular) while its tab and heading are "Bundles". Listed
-- rather than renamed in Studio: the art is the designer's, and a section this code cannot find is a
-- shelf that silently never binds -- which is exactly what happened to the bundle cards.
local BUNDLE_SECTION = "Bundle"
-- Rail order, which is also the authored child order. A tab whose section the art doesn't ship stays
-- hidden rather than lighting up and going nowhere.
-- The Limited shelf is deliberately NOT a tab: the authored rail is full (five tabs plus the gift and
-- close chips), so it is reached by scrolling past the bundles. Give it a rail button and it wants a
-- TAB_ANCHOR ("LimitedText") and its name here; nothing else changes.
local TAB_ORDER = { "Wheels", "Bundles", "Hourly", "Volts", "Codes" }
local SECTION_NAMES = {
	"WheelsText", "Wheels", "BundlesText", BUNDLE_SECTION, "LimitedText", "Limited",
	"HourlyText", "Hourly", "VoltsText", "Volts", "CodesText", "Codes",
}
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

-- THE ENTRANCE. A fullscreen page has no edges of its own to travel from, so sliding the whole thing
-- reads as a window being dragged rather than as a shop opening. Its two halves DO have edges: the rail
-- is pinned to the top and the page hangs off the bottom, so each arrives and leaves through the edge it
-- already touches.
--
-- The BACKDROP never moves. It is the ground the page stands on, and animating ground reads as a glitch
-- rather than as motion: it goes up before the halves arrive, holds still, and cuts out once they have
-- gone. Everything that moves here is the shop itself.
local RAIL_LIFT = 24 -- px past its own height, so the rail clears the top of the screen entirely
-- Entrance and exit are deliberately not mirrors. Arriving is a short rise -- the page is what you came
-- for, and flying it a whole screen makes you wait for it. LEAVING is the whole height: a page that
-- only sinks a little and dissolves reads as fading out where it stands, which is the flat close.
local PAGE_RISE = 0.18
local PAGE_DROP = 0.5
local PAGE_LAG = 0.05 -- the page follows the rail rather than moving with it: two parts, not one slab
-- How long the backdrop outlives the close. Deliberately a hair SHORT of the page's exit (which ends at
-- PAGE_LAG + UIAnim.EXIT_TIME): cutting while the last of the page is still fading makes the screen
-- leave as one event. Waiting for the page to be fully gone leaves a few frames of bare backdrop with
-- nothing on it, and that empty green -- not any animation of it -- is what reads as a flash.
local BACKDROP_HOLD = PAGE_LAG + UIAnim.EXIT_TIME - 0.04
-- The ramp itself. Slower than anything the page does on purpose -- the shop leaves, and the ground it
-- stood on is still going when it has gone, so the lobby comes back rather than snapping back.
local BACKDROP_FADE = 0.35
-- When the entrance is done: the page's own delay, plus the slowest thing still moving after it -- the
-- section stagger, one SECTION_GAP per section -- plus the last one's own travel.
local SETTLED = PAGE_LAG + (#SECTION_NAMES * SECTION_GAP) + 0.2

local shop: Frame?
local rail: GuiObject?
local railShadow: UIShadow?
local backdrop: GuiObject?
local backdropScreen: ScreenGui?
-- Every transparency in the backdrop as AUTHORED, read once before anything can have touched it. The
-- screen is shared and unmanaged, so a fade that ran over it can leave it parked part-way; restoring
-- from this on every open is what makes it look the same every time.
local backdropRest: { { inst: Instance, prop: string, value: number } } = {}
-- Held so a backdrop found after registration can still claim itself; MenuManager reads this table live.
local menuRoots: { Instance } = {}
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

-- Sections whose `Glow` is NOT a glow and must never be scaled. This sweep breathes anything named
-- Glow anywhere on the page, so a card whose art uses the name for something else has to say so here
-- -- there is nothing at the card's own end that can opt out of a descendant walk.
--   Volts   -- a full-card wash, not a halo behind an item; breathing it reads as the row flickering.
--   Bundle  -- the card's own silhouette one size up, sitting behind it, so only a thin ring shows.
--             Pulsing it just thickens and thins that ring.
-- Limited is a bundle card with two extra lines, so its Glow is the same silhouette.
local STILL_GLOWS = { "Volts", BUNDLE_SECTION, "Limited" }

local function glowIsStill(node: Instance): boolean
	for _, name in STILL_GLOWS do
		local section = sections[name]
		if section and node:IsDescendantOf(section) then
			return true
		end
	end
	return false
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
		if d:IsA("ImageLabel") and d.Name == "Glow" and not glowIsStill(d) then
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

-- Whether the payment result landing next is OURS. Every Robux path in the game reports through the
-- same signal, so without this the shop would congratulate you for a kart bought in the garage. Same
-- guard, and the same reason, as GarageActions.hookRobuxResult.
--
-- A pack is the one purchase on this page with nothing to watch for: a crate answers on ShopResult, a
-- bundle and an hourly skin both land in an owned-list the panel is already listening to -- but a pack
-- grants Volts, and the balance ticking up looks exactly like finishing a race. So it is reported here
-- or nowhere, which is why buying one used to be completely silent.
local packPending: string? = nil
local packHooked = false
-- The RESULT, never the prompt call: false covers a refusal AND the player closing the dialog, and
-- sounding "bought" at prompt time announces a purchase that never happened.
local PACK_ARM_TIMEOUT = 90

local function hookPackResult()
	if packHooked then
		return
	end
	packHooked = true
	Monetization.OnPaymentFinished:Connect(function(success)
		local product = packPending
		if not product then
			return
		end
		packPending = nil
		if not success then
			-- DELIBERATELY SILENT. The overwhelmingly common "false" here is the player closing the Robux
			-- dialog, which is a decision rather than a failure -- scolding them for changing their mind
			-- is worse than saying nothing, and there is no way to tell that apart from a real refusal.
			return
		end
		-- The CUE only. What was bought is said by the receipt itself (RewardGranted -> RewardNotice), which
		-- is the half that knows the grant actually landed; a second toast written here would announce a
		-- payout on a payment Roblox has confirmed but the server has not yet processed.
		ShopAudio.bought()
	end)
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

		table.insert(packCards, { card = card, product = pack.product })

		-- The whole card takes the press, not the chip inside it: the tile IS the product, and a card
		-- that lifts under the pointer but only buys from one corner reads as broken. `card` is also the
		-- motion target, so the lift is the whole thing rather than the little buy chip.
		local buy = card:FindFirstChild("Buy")
		local glow = card:FindFirstChild("Glow")
		local opts = table.clone(CARD_MOTION) :: any
		opts.target = card
		opts.card = if buy and buy:IsA("GuiObject") then buy else nil
		opts.lights = if glow and glow:IsA("GuiObject") then { glow } else nil
		local hit = UIAnim.cardHit(card)
		UIAnim.bindButton(hit, opts)
		hit.Activated:Connect(function()
			UIAnim.punch(card, 1.08)
			-- TICK pitched up, which is how this codebase spells "click" — there is no CLICK cue.
			UiSound.play(UiSound.TICK, 0.45, 1.6)
			Telemetry.step("Purchase", "ItemViewed", { itemId = pack.product })
			-- A pack is Robux either way, so gift mode changes only WHO the Volts land on. The cue and
			-- the toast below are for your own balance ticking up; a gift is answered by the gift path.
			local giftTo = ShopGift.to()
			if giftTo then
				Monetization:GiftProduct(giftTo.userId, pack.product)
				return
			end
			hookPackResult()
			packPending = pack.product
			-- A prompt the server never hears the end of must not leave the flag armed, or the next
			-- unrelated purchase anywhere in the game plays this panel's cue.
			task.delay(PACK_ARM_TIMEOUT, function()
				if packPending == pack.product then
					packPending = nil
				end
			end)
			Monetization:PromptProduct(pack.product)
		end)
	end

	if #packs > #slots then
		warn(string.format(
			"[ExclusiveShop] %d Volt packs configured but only %d authored cards — %d are unreachable",
			#packs, #slots, #packs - #slots))
	end
end

-- BACKDROP ------------------------------------------------------------------

local warnedBackdrop = false

local function missingBackdrop(what: string)
	if not warnedBackdrop then
		warnedBackdrop = true
		warn(`[ExclusiveShop] {what} missing; the shop opens with no backdrop behind it`)
	end
end

-- The backdrop screen ships disabled and holds one Frame per look, so its Enabled goes on for good and
-- the LOOK is what gets shown -- otherwise a second backdrop added later would come up behind every
-- panel that enabled the screen.
local function resolveBackdrop(): GuiObject?
	local screen = UI.get(BACKDROP_SCREEN)
	if not (screen and screen:IsA("ScreenGui")) then
		missingBackdrop(BACKDROP_SCREEN)
		return nil
	end
	local look = screen:FindFirstChild(BACKDROP)
	if not (look and look:IsA("GuiObject")) then
		missingBackdrop(`{BACKDROP_SCREEN}.{BACKDROP}`)
		return nil
	end
	for _, child in screen:GetChildren() do
		if child:IsA("GuiObject") then
			child.Visible = false
		end
	end
	backdropScreen = screen :: ScreenGui

	-- Read through pcall: an absent property THROWS on a Roblox instance rather than returning nil, so
	-- asking a Frame for ImageTransparency is an error, not an empty answer.
	local PROPS = { "BackgroundTransparency", "ImageTransparency", "TextTransparency" }
	local function record(inst: Instance)
		for _, prop in PROPS do
			local ok, value = pcall(function()
				return (inst :: any)[prop]
			end)
			if ok and type(value) == "number" then
				table.insert(backdropRest, { inst = inst, prop = prop, value = value })
			end
		end
	end
	record(look)
	for _, d in look:GetDescendants() do
		record(d)
	end
	return look :: GuiObject
end

-- Put the backdrop back exactly as authored, on every open. Its screen is not policy-managed, so
-- nothing else will, and one stray fade over it (or a fade memo taken while it was part-way) would
-- leave every later open starting from the wrong opacity -- which looks like a flicker, not a bug.
local function restBackdrop(look: GuiObject)
	UIAnim.clearFade(look)
	for _, entry in backdropRest do
		(entry.inst :: any)[entry.prop] = entry.value
	end
end

-- It NEVER moves or changes size -- that is what read as a glitch. Opening is a single write, so the
-- ground is simply there. Leaving is an opacity ramp and nothing else: the screen keeps its shape and
-- just stops being there, which is slow enough to feel like the shop closing rather than a cut.
local function showBackdrop(open: boolean, onDone: (() -> ())?)
	local look = backdrop
	if not look then
		if onDone then
			onDone()
		end
		return
	end
	if open then
		-- Enabled on every open, not once when it was found: the screen is shared and unmanaged, and
		-- something switching it off between opens must not cost the shop its backdrop for the session.
		if backdropScreen then
			(backdropScreen :: ScreenGui).Enabled = true
		end
		restBackdrop(look) -- also cancels a close fade still in flight, so a fast reopen is instant
		look.Visible = true
		return
	end
	if UIAnim.isReduced() then
		look.Visible = false
		if onDone then
			onDone()
		end
		return
	end
	UIAnim.fadeTree(look, 1, BACKDROP_FADE, function()
		-- Asked at the END: a reopen during the ramp already restored it, and hiding it here would take
		-- the ground out from under a shop that is back on screen.
		if not MenuManager.isOpen(MENU_ID) then
			look.Visible = false
		end
		if onDone then
			onDone()
		end
	end)
end

-- Off the node's own height, with the viewport as the fallback: AbsoluteSize is zero until the layout
-- has run once, and a first open that measured nothing would slide by a couple of pixels.
local function travel(node: GuiObject, fraction: number): number
	local height = node.AbsoluteSize.Y
	if height < 1 then
		local camera = workspace.CurrentCamera
		height = if camera then camera.ViewportSize.Y else 720
	end
	return math.round(height * fraction)
end

local function railTravel(node: GuiObject): Vector2
	return Vector2.new(0, -(travel(node, 1) + RAIL_LIFT))
end

-- Each half arrives through the edge it already touches. Both skip the tree fade: the tabs and the
-- sections run their own staggers, and two writers on one transparency leave it parked wherever the
-- loser stopped.
--
-- Which is why each half is CLEARED first. slideOut only restores transparency in its finish(), and
-- finish() stands down when a newer slideIn has taken the node -- so a reopen during a close leaves the
-- half at whatever alpha the close had reached, and skipFade means nothing here ever brings it back.
-- Spamming the shop open and shut is what surfaces it: the page comes back see-through, or not at all.
-- Before the slide, never after: clearFade writes the whole tree, and the entrance parks over it.
local function pageIn()
	if rail then
		local node = rail :: GuiObject
		UIAnim.clearFade(node)
		node.Visible = true
		UIAnim.slideIn(node, railTravel(node), { skipFade = true })
	end
	if body then
		local node = body :: ScrollingFrame
		UIAnim.clearFade(node)
		node.Visible = true
		UIAnim.slideIn(node, Vector2.new(0, travel(node, PAGE_RISE)), { skipFade = true, delay = PAGE_LAG })
	end
end

-- The rail's shadow is cast onto the page, so it is only true once the page is actually under it: while
-- the two are still flying in it hangs over the lobby, and a shadow with nothing to fall on reads as a
-- dark smear. It goes on when the entrance has settled and off the moment the shop starts leaving.
local shadowGen = 0

local function setRailShadow(on: boolean, after: number?)
	local shadow = railShadow
	if not shadow then
		return
	end
	shadowGen += 1
	local gen = shadowGen
	if not (after and after > 0) then
		shadow.Enabled = on
		return
	end
	shadow.Enabled = false
	task.delay(after, function()
		if gen == shadowGen and MenuManager.isOpen(MENU_ID) then
			shadow.Enabled = on
		end
	end)
end

-- The rail goes first and the page chases it, the same two beats as the entrance played backwards. The
-- page's travel is half its height rather than all of it: slideOut hides on the FADE (EXIT_TIME), not
-- on the spring settling, so a full-screen exit would be invisible for most of its flight -- which is
-- the dissolve-in-place this replaces.
local function pageOut()
	if rail then
		local node = rail :: GuiObject
		UIAnim.slideOut(node, railTravel(node))
	end
	if body then
		local node = body :: ScrollingFrame
		task.delay(PAGE_LAG, function()
			if MenuManager.isOpen(MENU_ID) then
				return -- reopened inside the lag; pageIn owns the page now
			end
			UIAnim.slideOut(node, Vector2.new(0, travel(node, PAGE_DROP)))
		end)
	end
end

-- Resolved on the first open rather than at Init: the backdrop is its own ScreenGui and can replicate
-- after the panel has been built, and the claim below only has to be in place before it is on screen.
local function setBackdrop(open: boolean, onDone: (() -> ())?)
	if not backdrop and open then
		backdrop = resolveBackdrop()
		if backdrop then
			table.insert(menuRoots, backdrop :: GuiObject)
			-- The claim register() makes for roots it saw at Init, made by hand for this late one.
			UI.own(backdrop, function()
				return MenuManager.isOpen(MENU_ID)
			end)
		end
	end
	showBackdrop(open, onDone)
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
	-- The art is sometimes the button itself (the fullscreen rail's CloseButton) and sometimes a frame
	-- with the hit target buried in it (the boxed header's Close).
	if art:IsA("GuiButton") then
		return art, art :: GuiButton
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

-- Open the shop parked on one category. The garage's spray strip is the caller that matters: a spray
-- comes out of a Wheel, so its BUY is a trip to that shelf rather than a price.
-- HELD, not selected here: MenuManager may still be closing the panel we were called from (the garage
-- leaves under a fade, and its close is async), and selectTab measures where a heading landed -- which
-- a page that has not been shown yet does not have.
local pendingTab: string? = nil

function ExclusiveShopController.OpenTo(tab: string?)
	-- ALREADY UP is its own case, not a smaller version of opening. MenuManager.open() returns early on
	-- a panel that is already open, so parking the request in pendingTab there does nothing now and then
	-- yanks the page to this tab the NEXT time the shop is opened from somewhere else entirely. The
	-- refusal jump lands here constantly (running out of Volts on the wheel shelf is a press inside this
	-- very panel), so it is the common path rather than the corner.
	if tab and MenuManager.isOpen(MENU_ID) then
		selectTab(tab)
		return
	end
	pendingTab = tab
	MenuManager.open(MENU_ID)
end

-- Named so a shelf that throws says WHICH shelf, instead of one anonymous stack in the middle of an
-- open. Never fatal: the panel is already on screen by the time any of these run.
local function paint(what: string, fn: () -> ())
	-- Stack included for the same reason MenuManager's setOpen carries one: these steps fail on art the
	-- designer changed under them, and the message names the instance without saying who touched it.
	local ok, err = xpcall(fn, function(e)
		return debug.traceback(tostring(e), 2)
	end)
	if not ok then
		warn(`[ExclusiveShop] {what} failed to paint: {err}`)
	end
end

-- THE PAGE IN GIFT MODE. Codes is the one section with nothing to send -- a code is redeemed by
-- whoever types it -- so it goes rather than sitting there as a shelf that refuses every press.
-- Everything else repaints where it stands: each shelf decides for itself which of its own prices
-- survive a Robux-only page.
local function applyGiftMode()
	local gifting = ShopGift.active()
	for _, name in { "CodesText", "Codes" } do
		local section = sections[name]
		if section then
			section.Visible = not gifting
		end
	end
	local codesTab = categories.Codes
	if codesTab then
		codesTab.Visible = not gifting
	end
	paint("prices", repaintPrices)
	paint("wheel prices", ShopWheels.refreshPrices)
	paint("bundle prices", ShopBundles.refreshPrices)
	paint("limited shelf", ShopLimited.refresh)
	paint("hourly shelf", ShopHourly.repaintOffers)
	-- Standing on a shelf that just went: the rail would keep a tab lit for a section the page no
	-- longer has, and pressing it scrolls nowhere.
	local shown = visibleTabs()
	if body and activeTab and not table.find(shown, activeTab) then
		markTab(shown[1] or DEFAULT_TAB)
		spyMutedUntil = os.clock() + SPY_MUTE
		;(body :: ScrollingFrame).CanvasPosition = Vector2.zero
	end
end

local function setOpen(open: boolean)
	local frame = shop
	if not frame then
		return
	end
	if open then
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
		-- PARK EVERYTHING, THEN SHOW. Each of these puts its node where the entrance starts from -- the
		-- halves off their edges, the tabs and sections scaled down and hidden -- and only then does the
		-- frame go up. Showing first and parking after leaves one frame where the whole page is drawn at
		-- rest, at full size: the flash on open.
		pageIn()
		local tabs: { GuiObject } = {}
		for _, name in TAB_ORDER do
			local btn = categories[name]
			if btn and btn.Visible then
				table.insert(tabs, btn)
			end
		end
		if #tabs > 0 then
			UIAnim.staggerIn(tabs, 0.04)
		end
		revealPage()
		setRailShadow(true, SETTLED)
		-- Backdrop before the frame, in the same breath: the ground is under the page from its first
		-- rendered frame. Showing the page first left it flying in over an un-covered lobby.
		paint("backdrop", function()
			setBackdrop(true)
		end)
		-- The frame itself never travels: it IS the screen, and moving it would carry the rail and the
		-- page along as one slab. Its halves do the entrance.
		frame.Visible = true
		-- After Visible, and deferred once more: the spray cans are framed off each pip's AbsoluteSize,
		-- which is still zero until the layout has run for a frame.
		task.defer(ShopWheels.mountSprays)
		task.defer(ShopHourly.mountSprays)

		-- PAINT LAST, AND SEPARATELY. Every one of these reads a shelf's own data and can throw on art
		-- or config it doesn't like; setOpen used to run them first, so one bad shelf meant the panel was
		-- never shown at all -- MenuManager had the menu open over a blank screen (its audit says so) and
		-- the close button was inside the thing that never rendered. A shelf that fails now fails alone.
		paint("prices", repaintPrices)
		paint("wheel prices", ShopWheels.refreshPrices)
		paint("bundle prices", ShopBundles.refreshPrices)
		paint("limited shelf", ShopLimited.refresh)
		paint("hourly shelf", ShopHourly.refresh)
		paint("glows", startGlows)
		paint("wheel motion", function()
			ShopWheels.setActive(true)
		end)
		paint("bundle motion", function()
			ShopBundles.setActive(true)
		end)
		paint("limited motion", function()
			ShopLimited.setActive(true)
		end)
		paint("hourly motion", function()
			ShopHourly.setActive(true)
		end)
		Telemetry.step("Purchase", "ShopOpened")
		local want = pendingTab
		pendingTab = nil
		if want then
			-- After the sections have been revealed, for the same reason the return breadcrumb defers:
			-- targetFor reads a heading's canvas position and the page is still being laid out here.
			task.defer(function()
				paint("deep link", function()
					selectTab(want)
				end)
			end)
		end
	else
		-- The errand is one visit long: a shop reopened later is shopping for YOU again, and a gift mode
		-- that survived the close is a page quietly spending your Robux on someone you picked minutes ago.
		ShopGift.reset()
		setRailShadow(false)
		-- Same reasoning as the open, one worse: a shelf that throws on the way out would leave the panel
		-- on screen with the registry sure it is shut, and nothing would reopen it.
		paint("glows", stopGlows)
		paint("wheel motion", function()
			ShopWheels.setActive(false)
		end)
		paint("bundle motion", function()
			ShopBundles.setActive(false)
		end)
		paint("limited motion", function()
			ShopLimited.setActive(false)
		end)
		paint("hourly motion", function()
			ShopHourly.setActive(false)
		end)
		pageOut()
		-- The ground starts leaving while the last of the page is still on it, and outlasts it: the page
		-- goes, then the lobby comes back up through where it was. Dropping the backdrop any earlier
		-- would show the lobby through a page still on its way out.
		task.delay(BACKDROP_HOLD, function()
			if MenuManager.isOpen(MENU_ID) then
				return -- reopened inside the hold; that open owns the backdrop now
			end
			paint("backdrop", function()
				setBackdrop(false)
			end)
			-- The empty frame comes down on the page's own clock, not the backdrop's: it has nothing left
			-- in it by then, and waiting for the ramp would hold the shop "open" for a third of a second
			-- after the last thing you can see of it has gone.
			task.delay(math.max(0, (PAGE_LAG + UIAnim.EXIT_TIME) - BACKDROP_HOLD), function()
				if not MenuManager.isOpen(MENU_ID) then
					frame.Visible = false
				end
			end)
		end)
	end
end

function ExclusiveShopController:Init()
	local lobbyUI = UI.get("LobbyUI") or player:WaitForChild("PlayerGui"):FindFirstChild("LobbyUI")
	-- DIRECT children: the hotbar tab inside LobbyHUD is also called "Shop", and a depth search could
	-- return either.
	local found: Instance? = nil
	for _, name in PANEL_NAMES do
		local candidate = lobbyUI and lobbyUI:FindFirstChild(name)
		if candidate and candidate:IsA("Frame") then
			-- The superseded art is still in StarterGui and nothing else owns its Visible now.
			if found then
				(candidate :: Frame).Visible = false
			else
				found = candidate
			end
		end
	end
	if not found then
		warn("[ExclusiveShop] no shop panel in LobbyUI; the redesigned shop is disabled (ShopController keeps the old panel)")
		return
	end
	shop = found :: Frame
	local frame = shop :: Frame
	frame.Visible = false
	table.insert(menuRoots, frame)

	-- The boxed art carries a Header; the fullscreen one folds the close button into the rail.
	local closeHost = frame:FindFirstChild("Header") or frame:FindFirstChild("Categories")
	if closeHost then
		local closeArt, closeHit = headerButton(closeHost, "Close", "Close")
		if not closeHit then
			closeArt, closeHit = headerButton(closeHost, "CloseButton", "Close")
		end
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
			warn("[ExclusiveShop] no Close button on the shop; the panel can only be closed from outside")
		end
	end

	local header = frame:FindFirstChild("Header")
	if header then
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
			-- No hooks: the drop pips are a readout of what is inside the wheel and lead nowhere, so
			-- there is no jump for this page to answer for.
			ShopWheels.bind(sections.Wheels)
		end
		if sections[BUNDLE_SECTION] then
			ShopBundles.bind(sections[BUNDLE_SECTION])
		end
		if sections.Limited then
			ShopLimited.bind(sections.Limited)
		end
		if sections.Hourly then
			ShopHourly.bind(sections.Hourly)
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

	local railFrame = frame:FindFirstChild("Categories")
	if railFrame and railFrame:IsA("GuiObject") then
		rail = railFrame :: GuiObject
		local shadow = railFrame:FindFirstChildOfClass("UIShadow")
		if shadow then
			railShadow = shadow
			shadow.Enabled = false -- down until the first entrance has settled
		end
		for _, name in TAB_ORDER do
			local btn = railFrame:FindFirstChild(name)
			if btn and btn:IsA("ImageButton") then
				categories[name] = btn
				btn.Active = true
				UIAnim.bindButton(btn, TAB_MOTION)
				btn.Activated:Connect(function()
					selectTab(name)
				end)
			elseif sections[TAB_ANCHOR[name]] then
				-- Only worth saying when the page HAS that section: a category neither art ships is a
				-- shop that simply doesn't sell it yet.
				warn(`[ExclusiveShop] category button {name} missing from the rail`)
			end
		end
		-- A tab the page has no section for goes DOWN rather than lighting up and scrolling nowhere.
		-- This is why the Hourly shelf was invisible for so long: the art was renamed Daily -> Hourly
		-- and the names here were not, so the button hid itself and the section never bound. A tab that
		-- disappears means the two names disagree, not that the art is missing.
		for _, child in railFrame:GetChildren() do
			local anchor = sections[TAB_ANCHOR[child.Name] or ""]
			if child:IsA("ImageButton") and TAB_ANCHOR[child.Name] and not anchor then
				child.Visible = false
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

	-- After the tab opacities are measured: the gift button sits in the same rail and steps back by the
	-- same amount when it is not the mode you are in.
	ShopGift.bind(frame, tabBg)
	ShopGift.onChange(applyGiftMode)

	-- The rail opens marked, not scrolled: a closed panel has no laid-out geometry to measure a canvas
	-- offset from, and the page starts at its top anyway.
	markTab(visibleTabs()[1] or DEFAULT_TAB)

	MenuManager.register(MENU_ID, {
		group = "panel",
		roots = menuRoots,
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
		ShopLimited.refresh()
	end)

	DataController:OnReady(function()
		repaintPrices()
		-- Watched as a SUBTREE, not as a field. Replica:OnSet is keyed by the exact path string, and a
		-- pass is written at OwnedGamepasses/<name>/owned -- so a listener on "OwnedGamepasses" is never
		-- called for the write that matters, and the shelf only caught up when the panel was reopened.
		-- The catch-all reports the path, so anything under that branch counts.
		local replica = DataController:GetReplica()
		if replica then
			-- Every owned-list the shop draws from, watched in one place. A Robux purchase is a dashboard
			-- product: the server grants it and the list replicates back with nothing to tell a panel it
			-- happened, so an hourly skin kept its buy chip until the shop was reopened.
			local WATCHED = {
				OwnedGamepasses = true,
				OwnedAbilitySkins = true,
				OwnedKartModelSkins = true,
				OwnedKartSkins = true,
			}
			replica:OnChange(function(_action, path)
				if not (path and WATCHED[path[1]]) then
					return
				end
				if path[1] == "OwnedGamepasses" then
					repaintPrices()
					ShopBundles.refreshPrices()
				end
				if path[1] == "OwnedKartModelSkins" then
					ShopLimited.refresh()
				end
				ShopHourly.refreshOwned()
			end)
		end
	end)

	-- Coming back from a deep-link. Deferred twice over: once so the garage's own close finishes its
	-- bookkeeping before another panel opens, and once more inside setOpen's paint so the canvas is
	-- restored after the page has been laid out rather than before it.
	MenuManager.observe(function(id, open, silent)
		if id ~= "Garage" or open or not returnMark then
			return
		end
		-- Only when the PLAYER closed the garage, and only where this shop belongs. Every teardown close
		-- is silent -- the zone change into training or a race runs closeAll, and the garage is also
		-- swapped out silently by whichever grouped panel is opening next -- so answering one of those
		-- reopens this shop over a screen that was just cleared for something else: accept a 1v1 from
		-- inside the garage and the shop you came from lands back on top of the race.
		-- The zone is asked as well as `silent` because the two say different things. `silent` is WHY the
		-- garage closed; the zone is whether there is anywhere for a shop to come back TO -- and this hook
		-- fires a frame later, by which time the answer can have changed under a close that was the
		-- player's own. The mark dies either way: the detour it belonged to is over.
		if silent or not PlayerState.isLobby() then
			returnMark = nil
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

	Network.onClient("ShopResult", function(action, ok, itemId, reason, qty)
		local label = ShopWheels.nameOf(itemId)
		if action ~= "buy" or not label then
			return -- someone else's listing; the backpack shop owns those toasts
		end
		local count = tonumber(qty) or 1
		if ok then
			ShopAudio.bought()
			-- Through the shared composer rather than a line written here: a wheel bought for Volts and
			-- the same wheel bought for Robux must say the same thing, and only one of those two is
			-- answered on this remote.
			RewardNotice.one("Items", itemId, count)
		elseif reason == "policy" then
			ShopAudio.denied()
			-- Its own toast, not "Can't buy <thing>": the answer is about the account, not the item, and
			-- naming the crate reads as "try a different one".
			Notice.fail(NoticeConfig.Text.PolicyBlocked, { icon = IconConfig.LOCK })
		elseif reason == "not-enough-volts" then
			ShopAudio.denied()
			-- The bulk TOTAL, which is what the press would have been charged and so what a pack has to
			-- cover: three wheels are discounted, and sizing off one of them offers a pack that is short.
			RewardNotice.shortOnVolts(ItemShopConfig.totalCostOf(itemId, tonumber(qty)))
		else
			ShopAudio.denied()
			Notice.fail(NoticeConfig.fill(NoticeConfig.Say.CantBuyItem, { name = label }), { icon = IconConfig.CRATE })
		end
	end)
end

return ExclusiveShopController
