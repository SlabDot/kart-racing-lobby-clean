--!nonstrict
--@title: GarageHud
--[[@description:
	Binds the garage's HUD refs on GarageState to the authored StarterGui.KartsGarage design, code-builds
	the chrome the art lacks (currency, close, side rail, arrows, Buy/Equip CTA), and owns the open /
	close fade plus the ability-preview clean-view.
]]

local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local PadHint = require(Controllers:WaitForChild("Shared"):WaitForChild("PadHint"))
local GarageShowroom = require(script.Parent:WaitForChild("GarageShowroom"))
local GarageAudio = require(script.Parent:WaitForChild("GarageAudio"))
local GarageStats = require(script.Parent:WaitForChild("GarageStats"))
local S = require(script.Parent:WaitForChild("GarageState"))

local GarageHud = {}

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
	-- Leave AutomaticCanvasSize alone (the art ships AutomaticSize.X). Driving CanvasSize by hand makes
	-- the strip's Scale children resolve against the CANVAS instead of the window, so writing the
	-- measured content width back widened the tiles, which grew the content, which grew the canvas —
	-- unbounded once content passed the window (~6 tiles). Left automatic, the engine keeps the tiles
	-- window-relative and the canvas is stable at any count.
	local slot = kartScroll:FindFirstChild("SlotHolder")

	if slot then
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
	-- whose `Main` is the actual ImageButton, so binding the frame would silently do nothing. Tilt it
	-- Tilt only, NO `lights`: bindButton dims a light node the moment it binds (+0.45 transparency, so a
	-- hover has something to brighten toward), and on this widget the Effects glow is enough of the art
	-- that dimming it read as the whole X going see-through. It keeps its authored look now.
	local closeWidget = carFrame:FindFirstChild("CloseButton", true)
	local closeHit = closeWidget and (closeWidget:FindFirstChild("Main") or closeWidget)
	if closeHit and closeHit:IsA("GuiButton") then
		closeHit.Active = true
		UIAnim.bindButton(closeHit, {
			target = if closeWidget:IsA("GuiObject") then closeWidget else nil,
			wobble = 6,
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

	local cta = carFrame:FindFirstChild("CTA", true)
	if cta then
		S.actionBtn = cta:FindFirstChild("EquipButton", true) :: TextButton
		S.buyBtn = cta:FindFirstChild("BuyButton", true) :: TextButton?
		S.priceLabel = cta:FindFirstChild("PriceLabel", true) :: TextLabel?
		-- Authored slot geometry, captured before any mode reshapes it (see resetCtaSlots).
		if S.actionBtn then
			S.ctaSlot.size = S.actionBtn.Size
			S.ctaSlot.equipPos = S.actionBtn.Position
			S.ctaSlot.buyPos = if S.buyBtn then S.buyBtn.Position else S.actionBtn.Position
		end
		bindBtn(S.actionBtn, Actions.onAction)
		-- Secondary slot: BUY everywhere else, PREVIEW on the ability-skins sub-mode (no buy path yet).
		bindBtn(S.buyBtn, function()
			if S.mode == "abilities" and S.subMode == "abilitySkins" then
				Actions.previewAbilitySkin()
			else
				Actions.onAction() -- buys when locked, equips when owned
			end
		end)
		S.card.customiseBtn = cta:FindFirstChild("CustomiseBtn", true)
		S.card.backBtn = cta:FindFirstChild("BackBtn", true)
		bindBtn(S.card.customiseBtn, function()
			Nav.setStage("customise")
		end)
		bindBtn(S.card.backBtn, function()
			Nav.setStage("browse")
		end)
	end

	-- The stock pair. Both ship their two looks as authored gradients, so binding them is all this
	-- does; GarageRefresh.paintStock picks the half to show.
	S.stockLabel = carFrame:FindFirstChild("Stock", true) :: TextLabel?
	-- The authored RestockTimer is hidden rather than removed from the design: "NOT IN STOCK!" is the
	-- whole message here, and a clock counting down beside it only invited someone to wait instead of
	-- looking at the rest of the roster. The shelf itself is unchanged.
	local restock = carFrame:FindFirstChild("RestockTimer", true)
	if restock and restock:IsA("GuiObject") then
		restock.Visible = false
	end
	require(script.Parent:WaitForChild("GarageStock")).start()
	local buyWidget = carFrame:FindFirstChild("Buy", true)
	S.buyWidget = if buyWidget and buyWidget:IsA("GuiObject") then buyWidget else nil
	local buyRobux = carFrame:FindFirstChild("BuyRobux", true)
	S.buyRobuxWidget = if buyRobux and buyRobux:IsA("GuiObject") then buyRobux else nil
	local equipWidget = carFrame:FindFirstChild("Equip", true)
	S.equipWidget = if equipWidget and equipWidget:IsA("GuiObject") then equipWidget else nil
	local previewWidget = carFrame:FindFirstChild("Preview", true)
	S.previewWidget = if previewWidget and previewWidget:IsA("GuiObject") then previewWidget else nil
	-- Retired chip, still authored: looked up only so setCta can keep it hidden. Never bound.
	local ownedWidget = carFrame:FindFirstChild("Owned", true)
	S.ownedWidget = if ownedWidget and ownedWidget:IsA("GuiObject") then ownedWidget else nil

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

	-- One button for both directions (authored Buttons.Customize), superseding the CTA pair above: it
	-- relabels itself and swaps to its Back gradients on the way in, so the way out is the control you
	-- already have your cursor on. Its own UIScale is what bindButton animates — the art ships one.
	local toggle = carFrame:FindFirstChild("Customize", true)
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

	-- SUB-MODE RAIL — SKINS + PAINTS sit in the SAME authored row as the toggle above (Skins · Customize ·
	-- Paints), so the row is reached through the toggle rather than by name: two frames in this design are
	-- called "Buttons", and a recursive lookup would be a coin flip between them. Falls back to the older
	-- imported ButtonsHolder slots so a revert needs no code change.
	local rail = if S.card.customiseToggle then S.card.customiseToggle.Parent else nil
	local legacy = rightPanel:FindFirstChild("ButtonsHolder")
	S.railSkins = ((rail and rail:FindFirstChild("Skins")) or (legacy and legacy:FindFirstChild("SkinsButton"))) :: any
	S.railPaint = ((rail and rail:FindFirstChild("Paints")) or (legacy and legacy:FindFirstChild("WarpsButton"))) :: any
	-- The Statistics row is back to meaning statistics: ABILITIES has its own ModeTabs entry now, so
	-- the forward arrow no longer has to double as the way in there.
	local statsRow = rightPanel:FindFirstChild("StatsButtonHolder")
	local statsBtn = statsRow and statsRow:FindFirstChild("ForwardButton")
	GarageStats.init(kg)
	if statsBtn then
		bindBtn(statsBtn, GarageStats.open)
	end

	local function enterPaint()
		-- Greyed by styleRailButtons on a skinned kart, but the button stays live and answers: a
		-- control that swallows the press without a sound reads as broken rather than as refused.
		if S.paintBlocked() then
			GarageAudio.denied()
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
	bindBtn(S.tabKarts, function()
		Nav.setMode("karts")
	end)
	bindBtn(S.tabAbilities, function()
		Nav.setMode("abilities")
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
-- Open() calls animateIn BEFORE its ScreenFade.fadeIn(0.36) — everything up to here happens under a
-- black cover so the camera cut isn't seen. So the panels have to WAIT for that cover to lift, or they
-- fly in behind it and are simply on-screen by the time the player can see anything. This is the whole
-- reason the entrance looked instant; it wasn't fast, it was hidden.
local INTRO_LEAD_IN = 0.34
local INTRO_STAGGER = 0.12
-- Deliberately slacker + slower than POP: a long glide with a soft settle, so the assembly is legible
-- rather than a snap. Frequency is what governs the travel time here, not the damping.
local INTRO_SPRING = { 0.68, 2.4 }

function GarageHud.animateIn()
	GarageAudio.open()
	-- Lazy: GarageRefresh requires GarageHud (for setDual), so a top-level require here would cycle.
	-- Runs before Open's first show/setMode, so that first paint is treated as a first paint.
	require(script.Parent:WaitForChild("GarageRefresh")).resetSwapMemory()
	S.group.Visible = true
	-- Snap the tree back to authored, no ramp: a previous close or clean-view can have left it faded,
	-- and there is nothing to reveal here anyway — the panels are parked off-screen by slideIn below
	-- and the whole beat plays under ScreenFade's black cover.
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
local STOW_SPRING = { 0.72, 2.8 }
local STOW_STAGGER = 0.05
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

local CINEMATIC_FADE = 0.22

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
