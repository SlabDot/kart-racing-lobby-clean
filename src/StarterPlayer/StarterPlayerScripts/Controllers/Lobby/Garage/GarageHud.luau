--!nonstrict
--@title: GarageHud
--[[@description:
	Binds the garage's HUD refs on GarageState to the authored StarterGui.KartsGarage design, code-builds
	the chrome the art lacks (currency, close, side rail, arrows, Buy/Equip CTA), and owns the open /
	close fade plus the ability-preview clean-view.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local IconConfig = require(ReplicatedStorage.Config.IconConfig)
local NoticeConfig = require(ReplicatedStorage.Config.NoticeConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local AbilityIcon = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityIcon"))
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local PadHint = require(Controllers:WaitForChild("Shared"):WaitForChild("PadHint"))
local Notice = require(Controllers:WaitForChild("Shared"):WaitForChild("Notice"))
local GarageShowroom = require(script.Parent:WaitForChild("GarageShowroom"))
local GarageAudio = require(script.Parent:WaitForChild("GarageAudio"))
local GarageStats = require(script.Parent:WaitForChild("GarageStats"))
local S = require(script.Parent:WaitForChild("GarageState"))

local GarageHud = {}

-- Filled by build(); see applyPreviewChrome.
local previewChrome: { GuiObject } = {}

-- The garage opened to LOOK at one item -- a shop card press -- rather than to browse: the rail, the
-- tabs, the CTA cluster, the level bar and the stat sheet all stand down, leaving the item's own line
-- (name, tier, description) and the way out.
--
-- Re-applied at the END of every refresh rather than once on entry, because refresh writes its own
-- answer into two of these: the level bar follows the tab and the stock line follows the CTA, so both
-- would put themselves back the moment anything moved.
function GarageHud.applyPreviewChrome()
	local previewing = S.previewOnly
	for _, frame in previewChrome do
		frame.Visible = not previewing
	end
	if not previewing then
		return
	end
	-- Only ever forced DOWN, never back up: these belong to the refresh (the level bar follows the tab,
	-- the stock line follows the CTA), and putting them back here would overrule it -- the level card
	-- would reappear on the ability tab, where it describes nothing on screen.
	local function hide(part: Instance?)
		if part and part:IsA("GuiObject") then
			part.Visible = false
		end
	end
	for _, bit in S.card.bits do
		hide(bit)
	end
	-- The InfoHolder stays, but only the three lines that describe the item: the shelf answer and the
	-- wallet are the browsing surface, and they read as a price tag on a screen with nothing to press.
	for _, name in { "Stock", "RestockTimer", "VoltPill" } do
		hide(S.infoHolder and S.infoHolder:FindFirstChild(name))
	end
end

function GarageHud.setDual(labelInst: TextLabel?, shadowInst: TextLabel?, text: string)
	if labelInst then labelInst.Text = text end
	if shadowInst then shadowInst.Text = text end
end

-- The imported art inverts the old nesting: the shadow is the PARENT label and the lit copy is its
-- child, so both must be written to keep the drop-shadow in register. Returns (visible, shadow).
function GarageHud.dual(shadow: Instance?, textName: string): (TextLabel?, TextLabel?)
	if not (shadow and shadow:IsA("TextLabel")) then
		return nil, nil
	end
	return shadow:FindFirstChild(textName) :: TextLabel?, shadow :: TextLabel
end

-- Authored art nests a visible label beside a "Shadow" twin; grab the visible one to bind values to.
function GarageHud.firstLabelExcept(parent: Instance?, exceptName: string): TextLabel?
	if not parent then
		return nil
	end
	for _, c in parent:GetChildren() do
		if c:IsA("TextLabel") and c.Name ~= exceptName then
			return c :: TextLabel
		end
	end
	return nil
end

-- THE RAIL'S CANVAS. AutomaticCanvasSize measures a canvas far SHORTER than the content when the
-- children carry a UIAspectRatioConstraint, which the authored SlotHolder does: measured at 13 karts,
-- 2562px of canvas for 5174px of tiles, so the last third of the roster could not be scrolled to at all.
-- It is a measurement bug and not a layout one -- the tile lays out at the same 334px with the
-- constraint stripped, only the canvas changes -- so the constraint is left exactly as authored.
--
-- The canvas is therefore written by hand. Driving CanvasSize was tried before and ran away, for a real
-- reason: once CanvasSize is set, a child sized in SCALE resolves against the CANVAS, so the tiles grew,
-- the content grew, and the canvas chased it. That loop is cut by resolving every horizontal metric in
-- the rail -- tile widths, the list padding, the frame padding, the trailing spacer -- against the
-- WINDOW, as offsets. With nothing horizontal scale-based, the content size cannot depend on the canvas.
--
-- Nothing is switched over until the window has a real width: pinning against 0 would zero every tile,
-- and a half-pinned rail under a manual canvas is exactly the runaway above.
local function bindCanvas(scroll: ScrollingFrame)
	local layout = scroll:FindFirstChildOfClass("UIListLayout")
	if not layout then
		return
	end
	local padding = scroll:FindFirstChildOfClass("UIPadding")
	-- Captured BEFORE anything is rewritten: the rewrite overwrites the very scale a later resize has
	-- to re-resolve. Weak keys so a torn-down rail's tiles are not held alive by this.
	local listPad, padL, padR = layout.Padding, padding and padding.PaddingLeft, padding and padding.PaddingRight
	local authored: { [GuiObject]: UDim } = setmetatable({}, { __mode = "k" }) :: any
	local pinned = false

	local function pin(child: GuiObject, width: number)
		local was = authored[child]
		if not was then
			was = child.Size.X
			authored[child] = was
		end
		child.Size = UDim2.new(0, was.Scale * width + was.Offset, child.Size.Y.Scale, child.Size.Y.Offset)
	end

	local function resolve(): boolean
		local width = scroll.AbsoluteWindowSize.X
		if width <= 0 then
			return false
		end
		layout.Padding = UDim.new(0, listPad.Scale * width + listPad.Offset)
		if padding and padL and padR then
			padding.PaddingLeft = UDim.new(0, padL.Scale * width + padL.Offset)
			padding.PaddingRight = UDim.new(0, padR.Scale * width + padR.Offset)
		end
		for _, c in scroll:GetChildren() do
			if c:IsA("GuiObject") then
				pin(c, width)
			end
		end
		pinned = true
		scroll.AutomaticCanvasSize = Enum.AutomaticSize.None
		return true
	end

	local function sync()
		if pinned then
			scroll.CanvasSize = UDim2.fromOffset(layout.AbsoluteContentSize.X, 0)
		end
	end

	resolve()
	sync()
	scroll.ChildAdded:Connect(function(child)
		if not child:IsA("GuiObject") then
			return
		end
		if pinned then
			pin(child, scroll.AbsoluteWindowSize.X)
		else
			resolve()
		end
	end)
	layout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(sync)
	-- Rotating a phone re-resolves every pinned width against the new window.
	scroll:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		resolve()
		sync()
	end)
end

-- Bind the HUD refs to the authored StarterGui.KartsGarage (the 2D garage design). Its three art
-- frames (TitleHolder / BottomHolder / RightHolder) are reparented under one CarFrame so the whole HUD
-- fades + rises as a unit and the 3D podium reads through the empty centre. The art carries
-- name/desc/level/picker; the chrome it lacks (currency, close, arrows, Buy/Equip CTA) is code-built
-- here and parented in — same in-code pattern as the stage buttons.
function GarageHud.build()
	-- Lazy: GarageNav requires GarageRefresh, which requires this module. Only the button bindings
	-- below need them, and by then every module is loaded.
	local Nav = require(script.Parent:WaitForChild("GarageNav"))
	local Actions = require(script.Parent:WaitForChild("GarageActions"))
	-- Same lazy reason: GarageRefresh requires THIS module, so it can only be taken once everything is
	-- loaded. Data and GarageStock are leaves and come along for the ride rather than a second pattern.
	local Refresh = require(script.Parent:WaitForChild("GarageRefresh"))
	local Data = require(script.Parent:WaitForChild("GarageData"))
	local Stock = require(script.Parent:WaitForChild("GarageStock"))

	-- SKINS and SPRAYS stay on the row for a locked item and refuse on press. The refusal points at the
	-- thing that fixes it: the BUY widget flinches, so the eye goes to the button that would unlock it
	-- rather than to the door that just said no.
	--
	-- NOT the wallet. "You don't own this" is not a money problem -- the balance may be perfectly fine --
	-- and flashing the Volts pill for it answers a question nobody asked. The BUY button is the fix, so
	-- the BUY button is what lights (flashBuy picks the half that can actually be pressed).
	local function refuseLocked(): boolean
		if S.mode == "abilities" then
			local id = S.currentAbility()
			if id and Data.ownedAbilitySet()[id] == true then
				return false
			end
			GarageAudio.denied()
			Refresh.flashBuy()
			Notice.fail(NoticeConfig.Text.DontOwnAbility, {
				icon = AbilityIcon.image(id) or IconConfig.ABILITY,
			})
			return true
		end
		local desc = S.currentKart()
		if desc and Data.ownedKartSet()[desc.Id] == true then
			return false
		end
		GarageAudio.denied()
		if desc and not Stock.inStock(desc.Id) then
			Refresh.denyStock()
			Notice.fail(NoticeConfig.Text.KartOutOfStock, { icon = IconConfig.HOURGLASS })
		else
			Refresh.flashBuy()
			Notice.fail(NoticeConfig.Text.DontOwnKart, { icon = IconConfig.KART })
		end
		return true
	end

	local kg = UI.wait("KartsGarage", 12) :: ScreenGui?
	if not (kg and kg:IsA("ScreenGui")) then
		warn("[KartShowcase] KartsGarage not found — garage HUD disabled")
		return
	end
	S.screen = kg
	S.screen.DisplayOrder = 8
	S.screen.Enabled = false

	local bottomHolder = kg:WaitForChild("BottomHolder") :: Frame
	local rightPanel = kg:WaitForChild("RightHolder") :: Frame

	local carFrame = Instance.new("Frame")
	S.carFrame = carFrame
	carFrame.Name = "CarFrame"
	carFrame.Size = UDim2.fromScale(1, 1)
	carFrame.BackgroundTransparency = 1
	-- Move every authored frame (art + any authored chrome buttons) under one CarFrame so the whole HUD
	-- fades/rises as a unit and the 3D podium reads through the empty centre. The unlock payoff's two
	-- nodes stay OUT of it: they are not chrome, and inside the group they would fly in with the panels
	-- on open and be faded away by an ability preview's clean-view — which is exactly when the card most
	-- needs to be readable (GarageUnlock).
	-- StatsPanel joins them for the same reason: it layers OVER the garage, so folding it into the
	-- group would fade it out with the chrome it is sitting on top of.
	local OUTSIDE_GROUP = { UnlockCard = true, UnlockFlash = true, StatsPanel = true }
	for _, ch in kg:GetChildren() do
		if ch:IsA("GuiObject") and not OUTSIDE_GROUP[ch.Name] then
			ch.Parent = carFrame
		end
	end

	-- A plain Frame, NOT a CanvasGroup. A group this size rasterises the entire HUD into one texture
	-- capped well under a modern viewport and stretches it back up — every label and stroke in the
	-- garage rendered soft, worst on the high-DPI phones. The fades that wanted the group (open/close,
	-- setCinematic) run as tree fades instead; UIAnim.fadeTree exists for exactly this.
	local group = Instance.new("Frame")
	S.group = group
	group.Name = "ShowcaseGroup"
	group.Size = UDim2.fromScale(1, 1)
	group.BackgroundTransparency = 1
	group.Parent = S.screen
	carFrame.Parent = group
	carFrame.Visible = true

	local info = rightPanel:WaitForChild("InfoHolder")
	S.infoHolder = info :: any -- GarageRefresh replays an entrance over it whenever the focus changes
	S.infoBg = info:FindFirstChild("BG") :: any -- tinted to the focused item's rarity accent
	-- The imported panel shipped shadowed PAIRS (Name[Shadow] wrapping Name[Text]); the current design
	-- is flat single labels (Title / Rarity / Description) with the shadow baked into a UIStroke. Take
	-- whichever this build authored: binding only the old names left every one of these nil, and the
	-- first unguarded write into them aborted the garage half-way through opening.
	local function infoLabel(shadowName: string, textName: string, flatName: string): (TextLabel?, TextLabel?)
		local shadow = info:FindFirstChild(shadowName)
		if shadow and shadow:IsA("TextLabel") then
			return GarageHud.dual(shadow, textName)
		end
		local flat = info:FindFirstChild(flatName)
		return (if flat and flat:IsA("TextLabel") then flat else nil), nil
	end
	S.nameLabel, S.nameShadow = infoLabel("Name[Shadow]", "Name[Text]", "Title")
	S.descLabel, S.descShadow = infoLabel("Desc[Shadow]", "Desc[Text]", "Description")
	S.rarityText, S.rarityShadow = infoLabel("Rarity[Shadow]", "Rarity[Text]", "Rarity")
	if not S.rarityText then
		warn("[KartShowcase] InfoHolder has no rarity label (Rarity[Shadow] or Rarity); the card will open unstyled")
	end
	-- No icon slot: the InfoHolder's imported CheckButton (which used to double as one) is gone, so
	-- S.iconLabel / S.cardGlow stay nil — every reader already guards for that.

	local levelHolder = rightPanel:WaitForChild("LevelProgressHolder")
	local barHolder = levelHolder:WaitForChild("BarHolder")
	-- Same shadowed-pair -> flat rename the InfoHolder had: the imported bar wrapped its number in
	-- Name[Shadow]/Name[Text], the current one is a single `Level` label. Binding only the old names
	-- left the badge nil, so the kart's level silently never updated from the authored placeholder.
	S.card.levelBadge, S.card.levelShadow = GarageHud.dual(barHolder:FindFirstChild("Name[Shadow]"), "Name[Text]")
	if not S.card.levelBadge then
		local flat = barHolder:FindFirstChild("Level")
		S.card.levelBadge = if flat and flat:IsA("TextLabel") then flat else nil
	end
	S.card.xpFill = barHolder:FindFirstChild("Filler")
	-- NextReward is authored copy, never written from here. The right end of that same row, authored as
	-- a placeholder "x2" (there is no XP multiplier) and shipped misspelt, carries the payout.
	local rewardVolts = levelHolder:FindFirstChild("Muliplier") or levelHolder:FindFirstChild("Multiplier")
	S.card.rewardVolts = if rewardVolts and rewardVolts:IsA("TextLabel") then rewardVolts else nil
	S.card.bits = { levelHolder } -- hidden in the ABILITIES mode by setMode

	-- Everything that stands down in preview-only mode (applyPreviewChrome). The InfoHolder and the
	-- CloseButton are what is left, so neither is here.
	table.clear(previewChrome)
	local function standsDown(frame: Instance?)
		if frame and frame:IsA("GuiObject") then
			table.insert(previewChrome, frame)
		end
	end
	standsDown(bottomHolder)
	standsDown(carFrame:FindFirstChild("LeftButtons"))
	standsDown(rightPanel:FindFirstChild("Buttons"))
	standsDown(rightPanel:FindFirstChild("StatsButtonHolder"))

	-- Stat rows are dropped: the imported design ships no rows, and setStat no-ops on an empty statBars.
	S.kartParts = {}

	-- KART PICKER (imported BottomHolder rail): one authored SlotHolder is the template for every tab;
	-- locked vs owned is the same slot with its LockedIcon toggled, not two separate tiles.
	local kartScroll = bottomHolder:WaitForChild("ContentHolder"):WaitForChild("ScrollingFrame") :: ScrollingFrame
	S.kartScroll = kartScroll
	S.kartListPanel = bottomHolder
	-- Make the strip actually scroll: a horizontal list needs Active + clipping, and the mouse wheel is
	-- routed to it explicitly in Start (a vertical wheel doesn't drive an X-only ScrollingFrame by default).
	kartScroll.Active = true
	kartScroll.ScrollingEnabled = true
	kartScroll.ClipsDescendants = true
	kartScroll.ScrollingDirection = Enum.ScrollingDirection.X
	-- The rail ships SEVERAL authored SlotHolders as sample tiles, and they are not identical: only some
	-- carry the newer parts (the Equipped tick). FindFirstChild returns whichever comes first, so the
	-- template was a coin flip — land on an older sample and every tile silently loses whatever the
	-- newer one had. Prefer the most complete slot instead of the first one.
	local slot: Instance? = nil
	local slotScore = -1
	for _, c in kartScroll:GetChildren() do
		if c:IsA("GuiObject") and c.Name == "SlotHolder" then
			local score = #c:GetChildren()
			if c:FindFirstChild("Equipped") then
				score += 100 -- the tick is the part that matters; never take a slot without it if one exists
			end
			if c:FindFirstChild("Notification") then
				score += 100 -- same rule for the "new" dot: a template without it can never badge
			end
			if score > slotScore then
				slot, slotScore = c, score
			end
		end
	end

	-- Scoring picks the most complete sample, but the samples are re-authored ONE AT A TIME, so the
	-- newest part is regularly on a slot that loses: the Equipped tick landed on one and the "*in stock*"
	-- word on another, and whichever lost took its part to the bin with the rest of the samples. Adopt
	-- every marker the winner is missing from whoever does have it, so a part only has to be authored
	-- once, on any slot.
	if slot then
		local base = slot :: Instance
		for _, marker in { "Equipped", "Notification", "InStock" } do
			if base:FindFirstChild(marker) then
				continue
			end
			for _, c in kartScroll:GetChildren() do
				if c ~= base and c.Name == "SlotHolder" then
					local part = c:FindFirstChild(marker)
					if part then
						part:Clone().Parent = base
						break
					end
				end
			end
		end
		local function templateWithLock(showLock: boolean): Instance
			local copy = slot:Clone()
			local lockIcon = copy:FindFirstChild("LockedIcon", true)
			if lockIcon then
				(lockIcon :: GuiObject).Visible = showLock
			end
			return copy
		end
		S.chooserTemplate = templateWithLock(false)
		S.chooserTemplateLocked = templateWithLock(true)
	end
	-- PaddingBefore/PaddingAfter are authored spacers and stay; only the sample slots are cleared.
	for _, c in kartScroll:GetChildren() do
		if c:IsA("GuiObject") and c.Name == "SlotHolder" then
			c:Destroy()
		end
	end
	if not S.chooserTemplate then
		warn("[KartShowcase] no SlotHolder template in the rail — the chooser will be empty")
	end
	-- Before the first rebuild, so every tile is pinned as it arrives rather than in a sweep afterwards.
	bindCanvas(kartScroll)

	-- Tiles are the garage's core and depend only on scroll + template + roster, so they are built
	-- BEFORE the chrome below. The chrome is all optional and nil-guarded; binding it first meant one
	-- bad lookup in it aborted build() and silently left the rail with zero tiles.
	Nav.rebuildChooser()

	-- AUTHORED CHROME — layout lives in Studio; this only binds it. Every lookup is nil-guarded so a
	-- not-yet-authored control never crashes the garage. Expected authored nodes under KartsGarage:
	--   CloseButton · PrevButton · NextButton
	--   CTA{ EquipButton, BuyButton, PriceLabel, CustomiseBtn, BackBtn }
	-- Every garage control presses through here or through bindWidget below, so the click cue is bound
	-- in these two places rather than repeated at each call site — a button added later gets it free.
	local function bindBtn(b: Instance?, fn: () -> ())
		if b and b:IsA("GuiButton") then
			b.Active = true
			UIAnim.bindButton(b)
			b.Activated:Connect(function()
				GarageAudio.click()
				fn()
			end)
		end
	end

	-- RETIRED. The garage had a wallet of its own, which meant two currency readouts with two designs,
	-- two icon sources and two "can't afford" flashes. The lobby Volts pill is the wallet everywhere now
	-- and re-docks itself top-right while the garage is up (CurrencyHudController), so the authored
	-- widget is hidden rather than deleted — the design keeps its slot.
	local currency = carFrame:FindFirstChild("CurrencyDisplay", true)
	if currency and currency:IsA("GuiObject") then
		currency.Visible = false
	end
	-- CloseButton is now the authored X widget (same art as the settings panel's ExitButton): a FRAME
	-- whose `Main` is the actual ImageButton, so binding the frame would silently do nothing.
	-- Scale only. NO `wobble`: the X is a big square glyph, so a press tilt read as the art coming
	-- loose rather than as a poke. NO `lights` either: bindButton dims a light node the moment it binds
	-- (+0.45 transparency, so a hover has something to brighten toward), and on this widget the Effects
	-- glow is enough of the art that dimming it read as the whole X going see-through.
	local closeWidget = carFrame:FindFirstChild("CloseButton", true)
	local closeHit = closeWidget and (closeWidget:FindFirstChild("Main") or closeWidget)
	if closeHit and closeHit:IsA("GuiButton") then
		closeHit.Active = true
		UIAnim.bindButton(closeHit, {
			target = if closeWidget:IsA("GuiObject") then closeWidget else nil,
		})
		closeHit.Activated:Connect(function()
			MenuManager.close("Garage")
		end)
		-- Badge only, no bind: the back button already closes the top menu (MenuManager's BACK_PAD), and
		-- binding it here as well would run the close twice.
		PadHint.attach(closeWidget :: GuiObject, PadHint.BACK, { scale = 0.62 })
	else
		warn("[KartShowcase] CloseButton has no bindable button; the garage cannot be closed by the X")
	end
	-- Cycling goes on the TRIGGERS, the other "previous / next page" pair on console, leaving the face
	-- cluster for the CTAs. Not the shoulders any more: L1 is the back button (PadHint.BACK), so a press
	-- meant for the previous kart also shut the garage behind it. Not the D-pad either — the gamepad
	-- cursor moves on it. The kart is parked while the showroom is up (InputGather.showroomOpen), so L2
	-- being the brake costs nothing here.
	local prevBtn = carFrame:FindFirstChild("PrevButton", true)
	local nextBtn = carFrame:FindFirstChild("NextButton", true)
	bindBtn(prevBtn, function()
		Nav.cycle(-1)
	end)
	bindBtn(nextBtn, function()
		Nav.cycle(1)
	end)
	if prevBtn and prevBtn:IsA("GuiObject") then
		PadHint.bind(prevBtn, Enum.KeyCode.ButtonL2, function()
			Nav.cycle(-1)
		end, { scale = 0.62 })
	end
	if nextBtn and nextBtn:IsA("GuiObject") then
		PadHint.bind(nextBtn, Enum.KeyCode.ButtonR2, function()
			Nav.cycle(1)
		end, { scale = 0.62 })
	end

	-- The stock pair. Both ship their two looks as authored gradients, so binding them is all this
	-- does; GarageRefresh.paintStock picks the half to show.
	S.stockLabel = carFrame:FindFirstChild("Stock", true) :: TextLabel?
	-- The authored RestockTimer is hidden rather than removed from the design: "No Stock!" is the
	-- whole message here, and a clock counting down beside it only invited someone to wait instead of
	-- looking at the rest of the roster. The shelf itself is unchanged.
	local restock = carFrame:FindFirstChild("RestockTimer", true)
	if restock and restock:IsA("GuiObject") then
		restock.Visible = false
	end
	require(script.Parent:WaitForChild("GarageStock")).start()
	-- NAME-MATCHING ALONE IS A TRAP HERE, and it cost the EQUIP button twice over. The two-state art
	-- convention ships each look as a UIGradient NAMED FOR ITS STATE, so a roster tile's
	-- `Tile1.InStock.Equip` gradient answers a recursive search for "Equip" from carFrame — and the
	-- IsA(GuiObject) guard then threw that answer away rather than looking further, leaving
	-- S.equipWidget NIL. Both of the button's symptoms fall straight out of that: setCta could no
	-- longer hide it (so EQUIP showed on karts the player doesn't own) and bindWidget had nothing to
	-- bind (so pressing it did nothing at all).
	--
	-- So: search for a GUI OBJECT of that name, and prefer the CTA cluster the button actually lives
	-- in. Same reasoning the Shop lookup already carried, generalised to its neighbours.
	local function guiNamed(root: Instance, name: string): GuiObject?
		local direct = root:FindFirstChild(name)
		if direct and direct:IsA("GuiObject") then
			return direct :: GuiObject
		end
		for _, d in root:GetDescendants() do
			if d.Name == name and d:IsA("GuiObject") then
				return d :: GuiObject
			end
		end
		return nil
	end
	local buyWidget = guiNamed(carFrame, "Buy")
	-- The row Buy sits in: every other CTA is its sibling, which is a far tighter question than "is
	-- there anything called this anywhere in the garage".
	local cluster = if buyWidget then buyWidget.Parent else nil
	local function ctaWidget(name: string): GuiObject?
		local sibling = if cluster then cluster:FindFirstChild(name) else nil
		if sibling and sibling:IsA("GuiObject") then
			return sibling :: GuiObject
		end
		return guiNamed(carFrame, name)
	end
	S.buyWidget = buyWidget
	S.buyRobuxWidget = ctaWidget("BuyRobux")
	S.equipWidget = ctaWidget("Equip")
	S.previewWidget = ctaWidget("Preview")
	S.shopWidget = ctaWidget("Shop")
	-- Retired chip, still authored: looked up only so setCta can keep it hidden. Never bound.
	S.ownedWidget = ctaWidget("Owned")
	-- Said out loud, because the failure is otherwise mute: an unresolved CTA is a button that can
	-- never be shown, hidden or pressed, and every symptom of that reads as a gameplay bug.
	for _, pair in {
		{ "Buy", S.buyWidget }, { "BuyRobux", S.buyRobuxWidget }, { "Equip", S.equipWidget },
		{ "Preview", S.previewWidget }, { "Shop", S.shopWidget },
	} do
		if not pair[2] then
			warn(string.format("[Garage] CTA %q not found under CarFrame — that button will never show or respond",
				tostring(pair[1])))
		end
	end

	-- These are authored as FRAMES whose `Main` is the actual ImageButton (same shape as CloseButton),
	-- so binding the frame would silently do nothing.
	-- Pad button per CTA. Buy and Equip share Cross because setCta only ever shows ONE of them, and
	-- PadHint.bind scopes a press to the node actually being on screen — so the same button means
	-- "take this kart" whichever face the CTA is wearing.
	local function bindWidget(widget: GuiObject?, fn: () -> (), padKey: Enum.KeyCode?)
		local hit = widget and (widget:FindFirstChild("Main") or widget)
		if hit and hit:IsA("GuiButton") then
			hit.Active = true
			UIAnim.bindButton(hit, { target = widget })
			local function press()
				GarageAudio.click()
				fn()
			end
			hit.Activated:Connect(press)
			if padKey and widget then
				PadHint.bind(widget, padKey, press, { scale = 0.62 })
			end
		end
	end
	-- onAction already branches on owned/locked and on the active mode, so BUY and EQUIP are the same
	-- call — which of them is on screen is what makes it a purchase or an equip.
	bindWidget(S.buyWidget, Actions.onAction, Enum.KeyCode.ButtonA)
	bindWidget(S.equipWidget, Actions.onAction, Enum.KeyCode.ButtonA)
	bindWidget(S.buyRobuxWidget, Actions.buyWithRobux, Enum.KeyCode.ButtonX)
	-- Cross as well, for the same reason Buy and Equip share it: this button stands where they do and
	-- only one of the three is ever on screen.
	bindWidget(S.shopWidget, Actions.toShop, Enum.KeyCode.ButtonA)
	bindWidget(S.previewWidget, function()
		if S.mode == "abilities" and S.subMode == "abilitySkins" then
			Actions.previewAbilitySkin()
		elseif S.mode == "abilities" then
			local id = S.currentAbility()
			if id then
				Actions.previewAbilityLocal(id, true)
			end
		end
	end, Enum.KeyCode.ButtonY)

	-- THE BUTTON ROW: Skins · Sprays · Back. Found as a unit rather than by hunting one member, because
	-- everything below hangs off it — the row used to be reached through `Customize.Parent`, so renaming
	-- that one button to `Back` nil'd the toggle AND both rail buttons at once, and three controls went
	-- dead for the price of one rename. Two frames in this design are called "Buttons", so the row is
	-- identified by what it CONTAINS (a Skins child) rather than by name alone.
	local function buttonRow(): Instance?
		for _, d in carFrame:GetDescendants() do
			if d:IsA("GuiObject") and d.Name == "Buttons" and d:FindFirstChild("Skins") then
				return d
			end
		end
		return nil
	end
	local row = buttonRow()
	-- Named `Back` in the current art and `Customize` in the last pass, where one button relabelled
	-- itself for both directions. Taken from the row, never a recursive lookup: several UIGradients in
	-- here are also called "Back".
	local toggle = row and (row:FindFirstChild("Back") or row:FindFirstChild("Customize"))
	S.card.customiseToggle = if toggle and toggle:IsA("GuiButton") then toggle else nil
	local function toggleCustomise()
		Nav.setStage(if S.card.stage == "customise" then "browse" else "customise")
	end
	bindBtn(S.card.customiseToggle, toggleCustomise)
	if S.card.customiseToggle then
		-- The toggle is its own way back out, so one button covers both directions — same as the click.
		-- DOWN, not up: the rail below reads left/right, and going INTO it is a downward move. (Up is also
		-- the lobby's Backpack shortcut, so it is the one direction a player arrives here with a habit for.)
		PadHint.bind(S.card.customiseToggle, Enum.KeyCode.DPadDown, toggleCustomise, { scale = 0.5 })
	end

	-- SUB-MODE RAIL — SKINS + SPRAYS are the other two members of that same row. Falls back to the older
	-- imported ButtonsHolder slots so a revert needs no code change.
	local rail = row or (if S.card.customiseToggle then S.card.customiseToggle.Parent else nil)
	local legacy = rightPanel:FindFirstChild("ButtonsHolder")
	S.railSkins = ((rail and rail:FindFirstChild("Skins")) or (legacy and legacy:FindFirstChild("SkinsButton"))) :: any
	-- The wrap button has been "Sprays", "Paints" and "WarpsButton" across three passes of the art, and
	-- a rename silently nils this ref -- which costs the press handler, the show/hide AND the grey, so
	-- the button just sits there doing nothing. All three names are accepted rather than chased.
	S.railPaint = ((rail and (rail:FindFirstChild("Sprays") or rail:FindFirstChild("Paints")))
		or (legacy and legacy:FindFirstChild("WarpsButton"))) :: any
	-- The Statistics row is back to meaning statistics: ABILITIES has its own ModeTabs entry now, so
	-- the forward arrow no longer has to double as the way in there.
	local statsRow = rightPanel:FindFirstChild("StatsButtonHolder")
	local statsBtn = statsRow and statsRow:FindFirstChild("ForwardButton")
	GarageStats.init(kg)
	if statsBtn then
		bindBtn(statsBtn, GarageStats.open)
	end

	-- Never refused any more: a skinned kart simply has its skin taken off for the duration of the
	-- strip (GarageNav.enterSub), so there is always a body for the wrap to land on.
	local function enterPaint()
		if refuseLocked() then
			return
		end
		Nav.enterSub("paint")
	end
	if S.railPaint then
		bindBtn(S.railPaint, enterPaint)
		PadHint.bind(S.railPaint, Enum.KeyCode.DPadRight, enterPaint, { scale = 0.5 })
	end
	-- SKINS is context-sensitive: kart skins while browsing karts, ability skins once the ABILITIES
	-- browser is up. Ability skins get no slot of their own because PAINT is meaningless there.
	-- On the ability side this button REPLACES Customize, so it has to make the same stage move (camera
	-- reframe + BACK in the row); setStage lands on abilitySkins by itself.
	local function enterSkins()
		if refuseLocked() then
			return
		end
		if S.mode == "abilities" then
			Nav.setStage("customise")
		else
			Nav.enterSub("skins")
		end
	end
	bindBtn(S.railSkins, enterSkins)
	if S.railSkins then
		PadHint.bind(S.railSkins, Enum.KeyCode.DPadLeft, enterSkins, { scale = 0.5 })
	end

	-- MODE TABS — the authored ModeTabs bar (KartsTab / AbilitiesTab), the top-level mode switch and the
	-- entry to the ability browser, which previously hung off the Statistics row's forward arrow two
	-- levels inside CUSTOMISE. Skins are deliberately NOT up here: they belong to the focused ability,
	-- so they stay on the SKINS rail slot under its info card where the scope is obvious.
	local tabs = carFrame:FindFirstChild("ModeTabs", true)
	S.tabsFrame = tabs :: any
	if tabs then
		S.tabKarts = tabs:FindFirstChild("KartsTab") :: any
		S.tabAbilities = tabs:FindFirstChild("AbilitiesTab") :: any
	end
	-- Pressing the tab you are already on does NOTHING — not even a re-enter. setMode rebuilds the
	-- roster and resets the sub-mode, so letting it through threw you out of a strip and back to the
	-- top of the list for a press that should mean "stay here". Hover is deliberately left alone: the
	-- tab still lights under the cursor, it just has nothing to do.
	bindBtn(S.tabKarts, function()
		if S.mode ~= "karts" then
			Nav.setMode("karts")
		end
	end)
	bindBtn(S.tabAbilities, function()
		if S.mode ~= "abilities" then
			Nav.setMode("abilities")
		end
	end)
end

-- Which screen edge a panel hugs, derived from its own geometry rather than a name list — so a panel
-- that gets moved in Studio (or added) flies in from the right side automatically, with no code change.
local function edgeOffset(panel: GuiObject, viewport: Vector2): Vector2
	local cx = panel.Position.X.Scale + (0.5 - panel.AnchorPoint.X) * panel.Size.X.Scale
	local cy = panel.Position.Y.Scale + (0.5 - panel.AnchorPoint.Y) * panel.Size.Y.Scale
	local best, bestDist = "top", math.huge
	for _, e in { { "left", cx }, { "right", 1 - cx }, { "top", cy }, { "bottom", 1 - cy } } do
		if (e[2] :: number) < bestDist then
			best, bestDist = e[1] :: string, e[2] :: number
		end
	end
	-- Travel far enough to start off-screen. AbsoluteSize is 0 until the GUI has been laid out for a
	-- frame, so fall back to a slice of the viewport rather than animating from nowhere.
	local size = panel.AbsoluteSize
	local w = if size.X > 1 then size.X else viewport.X * 0.35
	local h = if size.Y > 1 then size.Y else viewport.Y * 0.35
	local PAD = 60
	if best == "left" then
		return Vector2.new(-(w + PAD), 0)
	elseif best == "right" then
		return Vector2.new(w + PAD, 0)
	elseif best == "top" then
		return Vector2.new(0, -(h + PAD))
	end
	return Vector2.new(0, h + PAD)
end

-- Opening order: the frame of the screen first (title, tabs), then the content it wraps. Unlisted
-- children sort last; the wallet is not here because the garage no longer draws one.
local INTRO_ORDER = { TitleHolder = 1, ModeTabs = 2, CloseButton = 4, RightHolder = 5, CTA = 6, BottomHolder = 7 }
-- Open() calls animateIn BEFORE it releases the zone cover — everything up to here happens under a
-- full-screen cover so the camera cut isn't seen. So the panels have to WAIT for that cover to lift, or
-- they fly in behind it and are simply on-screen by the time the player can see anything. This is the
-- whole reason the entrance looked instant; it wasn't fast, it was hidden. Paced against the wipe
-- (TransitionCoverController.WIPE_OUT), which takes longer to clear than the plain fade it replaced.
local INTRO_LEAD_IN = 0.32
local INTRO_STAGGER = 0.06
-- Deliberately slacker + slower than POP: a long glide with a soft settle, so the assembly is legible
-- rather than a snap. Frequency is what governs the travel time here, not the damping.
local INTRO_SPRING = { 0.68, 4.8 }

function GarageHud.animateIn()
	GarageAudio.open()
	-- Lazy: GarageRefresh requires GarageHud (for setDual), so a top-level require here would cycle.
	-- Runs before Open's first show/setMode, so that first paint is treated as a first paint.
	require(script.Parent:WaitForChild("GarageRefresh")).resetSwapMemory()
	S.group.Visible = true
	-- Snap the tree back to authored, no ramp: a previous close or clean-view can have left it faded,
	-- and there is nothing to reveal here anyway — the panels are parked off-screen by slideIn below
	-- and the whole beat plays under the zone cover.
	UIAnim.fadeTree(S.carFrame, 0, 0)
	-- Each panel flies in from its own edge instead of the whole HUD rising as one slab. Motion only
	-- (skipFade): these subtrees animate their own transparencies (the rail's tile glows, the info
	-- panel's content cascade) — a fade writing over those from here is what leaves a glow parked at
	-- the wrong value.
	local camera = Workspace.CurrentCamera
	local viewport = if camera then camera.ViewportSize else Vector2.new(1280, 720)
	local panels: { GuiObject } = {}
	for _, child in S.carFrame:GetChildren() do
		if child:IsA("GuiObject") then
			table.insert(panels, child)
		end
	end
	table.sort(panels, function(a, b)
		return (INTRO_ORDER[a.Name] or 50) < (INTRO_ORDER[b.Name] or 50)
	end)
	for i, panel in panels do
		UIAnim.slideIn(panel, edgeOffset(panel, viewport), {
			delay = INTRO_LEAD_IN + INTRO_STAGGER * (i - 1),
			skipFade = true,
			preset = INTRO_SPRING,
		})
	end
end

-- Clear the screen for a beat that OWNS it — the unlock payoff. Every panel flies back out the edge it
-- flew in from and returns the same way, so buying something reads as the garage stepping aside for it.
-- Deliberately not setCinematic: that dims the group in place for an ability preview, and a purchase is
-- a bigger moment than a preview — the card naming it should land on an empty screen, not a dim one.
--
-- Only what was ON SCREEN is put back: the stage hides panels of its own (the level card off the
-- ability tab, SKINS/PAINTS outside customise), and restoring every child blind would undo that.
local STOW_SPRING = { 0.72, 5.6 }
local STOW_STAGGER = 0.025
local stowed: { GuiObject } = {}

function GarageHud.stow(on: boolean)
	if not S.carFrame then
		return
	end
	local camera = Workspace.CurrentCamera
	local viewport = if camera then camera.ViewportSize else Vector2.new(1280, 720)
	if on then
		if #stowed > 0 then
			return -- already away; a second unlock landing mid-payoff must not clear the list that
			-- remembers which panels are owed a return, or nothing ever comes back
		end
		for _, child in S.carFrame:GetChildren() do
			if child:IsA("GuiObject") and child.Visible then
				table.insert(stowed, child)
				UIAnim.slideOut(child, edgeOffset(child, viewport))
			end
		end
		return
	end
	for i, child in stowed do
		if child.Parent then
			child.Visible = true
			UIAnim.slideIn(child, edgeOffset(child, viewport), {
				delay = STOW_STAGGER * (i - 1),
				preset = STOW_SPRING,
			})
		end
	end
	table.clear(stowed)
end

local CINEMATIC_FADE = 0.11

-- Clean-view for an ability preview: fade the whole HUD chrome (top bar, ‹ › arrows, dots) so only
-- the 3D effect reads. The ability panel slides its own pieces away + calls this; both restore when
-- the preview ends. Camera framing is left to the per-ability preview (CAMERA[id] / its ctx.cam).
function GarageHud.setCinematic(on: boolean, onDone: (() -> ())?)
	if S.carFrame then
		UIAnim.fadeTree(S.carFrame, if on then 1 else 0, CINEMATIC_FADE, onDone)
	elseif onDone then
		onDone()
	end
	-- Locked-kart outlines draw through the preview VFX (occluded Highlight), so kill them for the
	-- clean-view and restore them when we return to browsing.
	GarageShowroom.setHighlightsEnabled(not on)
end

return GarageHud
