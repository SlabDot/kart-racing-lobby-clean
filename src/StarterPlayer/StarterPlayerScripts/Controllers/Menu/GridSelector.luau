--!nonstrict
--@title: GridSelector
--@author: Catalinz9
--[[@description:
	Shared driver for the authored ability picker, StarterGui.ModalUI.SelectorUI.KartSelector.
	The design owns every dimension — tab bar, grid columns, tile art, the timer's visibility.
	This module only fills in content and drives state; it must never write Position/Size. The one
	exception is the grid's CellSize/CellPadding, which are re-resolved from the authored scale into px
	(see syncCells — scale cells and AutomaticCanvasSize cannot coexist).

	Authored contract (resolved recursively, so the design can be re-nested in Studio freely):
		Title.Completed          header text
		TopSmallBoxBar.Item …    one per ability slot, in child order:
		                           a GuiButton      -> the click target
		                           Keybind.SHIFT    -> key badge (Q/E/R), written from the caller's label
		                           Main/Glow        -> the ability card (see below); Glow doubles as the
		                                               ACTIVE-tab tell, so it is driven, not authored on
		BottomBiggerBox          the grid ScrollingFrame; its authored `Ability` children are the tile
		                         TEMPLATE — the richest one is kept as the prototype at bind, the rest
		                         cleared. Its `Shuffle` child is the Random tile: kept, never dealt,
		                         shown only for a caller that passes onShuffle
		Ability Main.Preview     the LOAN badge + its `Completed` clock; shown only on an item the stock
		                         shelf is lending (item.loanUntil), hidden on an owned one
		Stock                    the line explaining those clocks; shown only while one is up
		Ability card             tabs and tiles share one shape, the in-race bar's card:
		                           Main             -> fill gradient + its rim UIStroke's gradient
		                           Main.AbilityIcon -> art
		                           Glow             -> halo, same gradient as the rim
		                           Ability          -> name label (tiles only; tabs carry the key badge)
		                         Main/rim/Glow are repainted per RarityConfig.CardArt tier.
		SelectorTimer            countdown; its authored Visible is respected (hide it in Studio, not here)
		SelectorUI.CloseButton   shown only when a caller passes onClose

	ONE shared instance: the match Selection phase and the training switcher never overlap in time,
	so this is module-level state. Each open() fully reconfigures it.

	API:
		bind(): boolean                  resolve + cache the authored UI (call in :Init)
		isBound(): boolean
		slotCount(): number              how many tab holders the design ships
		open(config)                     config = { title, tabs: {string}?, onTab, onSelect, onClose?,
		                                 onShuffle? -- shows the Random tile and fires on a press }
		setItems(items)                  items = { { id, name, image?, disabled?, loanUntil?, banned? } };
		                                 loanUntil is a server-clock stamp and gives the tile its loan
		                                 clock, `banned` stamps the deny sign over it. Diffed against
		                                 what is already up, so switching tabs re-dresses the grid in
		                                 place rather than destroying and re-dealing it
		clearItems()                     drop every tile (a new roster, not a tab switch)
		setSelected(id?)                 halo one tile (nil clears)
		setBanned(id)                    stamp the deny sign on one dealt tile, without re-dealing the
		                                 grid -- the ban screen answers a press and each echo with it
		setActiveTab(index)
		setTabContent(index, abilityId?) the ability in that slot -- art + tier (nil clears)
		setTitle(text) / setTimer(text, urgent?)
		close()
]]

local Players = game:GetService("Players")
local player = Players.LocalPlayer

local Shared = script.Parent.Parent:WaitForChild("Shared")
local ScreenManager = require(Shared:WaitForChild("ScreenManager"))
local MatchBackdrop = require(Shared:WaitForChild("MatchBackdrop"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local Pointer = require(Shared:WaitForChild("Pointer"))
local UiSound = require(Shared:WaitForChild("UiSound"))
local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)
local AbilityIcon = require(Shared:WaitForChild("AbilityIcon"))

-- The attention pulse and its click icon both come from Shared/Pointer now, so a tile here and an
-- ability card mid-race are the same instruction rather than two look-alikes with their own numbers.
local highlightStop: (() -> ())? = nil
local highlightedId: string? = nil
local AbilityCard = require(Shared:WaitForChild("AbilityCard"))
local Loop = require(Shared:WaitForChild("Loop"))
local StockAccess = require(Shared:WaitForChild("StockAccess"))
local IconConfig = require(game:GetService("ReplicatedStorage").Config.IconConfig)

local GridSelector = {}

local SCREEN = "selection" -- ScreenManager id; it owns the wipe between loading/vote and here
local TIMER_CALM = Color3.fromRGB(245, 247, 255)
local TIMER_URGENT = Color3.fromRGB(255, 92, 92)
local DEAL_GAP = 0.03

-- This widget owns its own click feedback, so training and the match Selection phase sound identical.
-- Callers must not layer their own blip on a tab or a tile — that was a double-hit.
local TAB_VOL, TAB_PITCH = 0.28, 1.12 -- navigation: lower and duller than committing to an ability
-- Committing to an ability plays the ability cue itself, not the navigation tick, and at a volume you
-- can actually hear — it was the same quiet blip as changing tabs, so a pick never sounded like one.
-- No pitch shift: this is a real sound rather than a repurposed one.
local PICK_VOL, PICK_PITCH = 0.5, 1
-- Refusing a card already in another slot. A distinct sound rather than a duller tick: "that one is
-- spoken for" is a different answer from "nothing happened".
local DENY_VOL = 0.4

-- One beat per second of the phase clock, pitched up and louder once it turns urgent. Same cue and
-- same numbers as the map vote's ballot clock, so the two screens tick identically.
local TICK_SOUND = "Timer Tick"
local TICK_VOL, TICK_URGENT_VOL = 0.55, 0.85
local TICK_URGENT_PITCH = 1.12

-- A click target must never render text. The authored tab buttons ship Roblox's default "TextButton"
-- label, which sat on top of the card art once the tabs became cards.
local function muteButton(b: GuiButton)
	if b:IsA("TextButton") then
		b.Text = ""
	end
end

type Tab = {
	item: GuiObject,
	icon: ImageLabel?,
	key: TextLabel?,
	keybind: GuiObject?,
	glow: GuiObject?, -- lit on the ACTIVE tab, the same halo a selected tile uses
	shine: (() -> ())?, -- restarted whenever the tab's card is repainted to a new tier
}

local gui: GuiObject? = nil -- SelectorUI: owns the scrim, so it toggles with the screen
local frame: GuiObject? = nil -- KartSelector
local header: TextLabel? = nil
local timerLabel: TextLabel? = nil
local grid: ScrollingFrame? = nil
local gridLayout: UIGridLayout? = nil
local authoredCell: UDim2? = nil -- the design's scale cell, re-resolved to px on every resize
local authoredPadding: UDim2? = nil
local tileProto: GuiObject? = nil
local REF_ASPECT = 16 / 9 -- the aspect the selector was authored at; cell heights are re-derived from it
-- The state art a tile can wear, and the whole reason the grid picks its prototype by inspection: a
-- sample missing one of these is a tile that can never show it.
local BLOCKED_NAME = "Blocked"
local TILE_STATES = { "Preview", BLOCKED_NAME }
local closeButton: GuiButton? = nil
-- The authored "Random" tile. It lives in the grid but is never dealt from the roster: it stays put
-- while tiles come and go, so it is pulled aside at bind rather than cloned.
local SHUFFLE_NAME = "Shuffle"
local shuffleTile: Instance? = nil
local onShuffleCb: (() -> ())? = nil
-- Both are defined further down (bindShuffle needs clickTargetFor, paintLoan needs the Tile type's
-- neighbours) while bind() sits above them.
local bindShuffle: () -> ()
local paintLoan: (e: any) -> ()
local paintBanned: (e: any) -> ()
-- "Abilities with timers are yours for a limited time" — the authored line under the grid, shown only
-- while at least one tile is actually wearing a clock.
local stockBanner: GuiObject? = nil

local tabs: { Tab } = {}
local activeTab = 0
-- Each tile owns its shine stop, which MUST run before that tile is destroyed: the loop is only paused
-- by an invisible host, never ended by one.
type Tile = {
	tile: GuiObject,
	glow: GuiObject?,
	unbind: () -> (),
	stop: () -> (),
	dimmed: boolean,
	-- The loan look: an ability the stock shelf is lending wears a clock counting the shelf down.
	clock: TextLabel?,
	mark: GuiObject?,
	loanUntil: number?,
	-- The deny sign, and the card art under it. Held rather than looked up per repaint: the ban screen
	-- re-renders on every vote.
	deny: GuiObject?,
	icon: GuiObject?,
	banned: boolean,
}
local tiles: { [string]: Tile } = {}
local selectedId: string? = nil
-- The caller has everything it asked for; the grid is a receipt now, not a menu (see setLocked).
local locked = false

local onSelectCb: ((string) -> ())? = nil
local onTabCb: ((number) -> ())? = nil
local onCloseCb: (() -> ())? = nil
local bound = false

local backdropShown = false
local function updateEnabled()
	if not (gui and frame) then return end
	local on = frame.Visible
	gui.Visible = on
	if on ~= backdropShown then
		backdropShown = on
		if on then
			MatchBackdrop.show()
		else
			MatchBackdrop.hide()
		end
	end
end

local function bindTabs(root: GuiObject)
	tabs = {}
	local bar = root:FindFirstChild("TopSmallBoxBar", true)
	if not bar then return end
	for _, item in bar:GetChildren() do
		if not item:IsA("GuiObject") then continue end
		local button = item:FindFirstChildWhichIsA("GuiButton", true)
		if not button then continue end
		local key = item:FindFirstChild("SHIFT", true)
		local glow = item:FindFirstChild("Glow", true)
		if glow then
			glow.Visible = false
		end
		local index = #tabs + 1
		table.insert(tabs, {
			item = item,
			icon = item:FindFirstChild("AbilityIcon", true),
			key = key,
			keybind = key and key.Parent,
			glow = glow,
		})
		-- The tabs sit in a UIListLayout, so the press feedback rides the (overflowing) icon rather
		-- than the layout child — scaling that would shove its neighbours sideways.
		muteButton(button)
		UIAnim.bindButton(button, { target = tabs[index].icon or item })
		button.Activated:Connect(function()
			UiSound.play(UiSound.TICK, TAB_VOL, TAB_PITCH)
			if onTabCb then onTabCb(index) end
		end)
	end
end

-- The one place this module writes a dimension, and it has to. The authored CellSize/CellPadding are in
-- SCALE, and scale inside a ScrollingFrame resolves against the CANVAS -- which AutomaticCanvasSize is
-- computing from the content, so the two feed each other (measured: a 400px canvas reports 570px of
-- content, 600 reports 874, 900 reports 1330). It never converges, settles short, and the last row of
-- abilities cannot be scrolled to. Freezing the cells to pixels against the VISIBLE frame breaks the
-- loop and the auto canvas then measures true. The authored scale stays the source of truth -- it is
-- read once at bind and re-resolved here on every resize, so the design still owns the proportions.
local function syncCells()
	if not (grid and gridLayout and authoredCell and authoredPadding) then
		return
	end
	local size = grid.AbsoluteSize
	if size.X <= 0 or size.Y <= 0 then
		return -- not laid out yet (hidden screen); the AbsoluteSize signal brings us back
	end
	-- Width-dominant (docs/responsive-ui): Y resolves against the height this frame WOULD have at the
	-- design aspect, so a cell keeps its authored shape instead of going squat on a 4:3 tablet.
	local vp = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize
	local refY = if vp and vp.Y > 0 then size.Y * (vp.X / vp.Y) / REF_ASPECT else size.Y
	local function px(v: UDim2): UDim2
		return UDim2.fromOffset(v.X.Scale * size.X + v.X.Offset, v.Y.Scale * refY + v.Y.Offset)
	end
	gridLayout.CellSize = px(authoredCell)
	gridLayout.CellPadding = px(authoredPadding)
end

-- Keep one authored tile as the prototype and clear the rest; the design ships a full grid of them
-- purely so it can be laid out in Studio.
local function bindGrid(root: GuiObject)
	local box = root:FindFirstChild("BottomBiggerBox", true)
	grid = box and box:IsA("ScrollingFrame") and box or nil
	if not grid then
		warn("[GridSelector] KartSelector.BottomBiggerBox is not a ScrollingFrame; tiles disabled")
		return
	end
	shuffleTile = grid:FindFirstChild(SHUFFLE_NAME)
	gridLayout = grid:FindFirstChildWhichIsA("UIGridLayout")
	if gridLayout then
		authoredCell = gridLayout.CellSize
		authoredPadding = gridLayout.CellPadding
		grid.AutomaticCanvasSize = Enum.AutomaticSize.Y -- correct once syncCells has frozen the cells
		grid:GetPropertyChangedSignal("AbsoluteSize"):Connect(syncCells)
		syncCells()
	end
	-- The design ships the tile in EVERY state it can wear (docs: two-state authored art) -- plain, the
	-- loan clock (Main.Preview + Main.Completed), the ban stamp (Blocked). The richest sample is the
	-- prototype; a plainer one is that tile with a state hidden, and cloning it would leave nothing to
	-- show that state with.
	local protoStates = -1
	for _, c in grid:GetChildren() do
		if not c:IsA("GuiObject") or c == shuffleTile then continue end
		local states = 0
		for _, marker in TILE_STATES do
			states += if c:FindFirstChild(marker, true) then 1 else 0
		end
		if states > protoStates then
			if tileProto then
				tileProto:Destroy()
			end
			tileProto = c:Clone()
			protoStates = states
		end
		c:Destroy()
	end
	if not tileProto then
		warn("[GridSelector] KartSelector.BottomBiggerBox has no authored tile to clone; tiles disabled")
	end
end

function GridSelector.bind(): boolean
	if bound then return true end
	local pg = player:WaitForChild("PlayerGui")
	local modal = pg:WaitForChild("ModalUI", 10)
	gui = modal and modal:FindFirstChild("SelectorUI", true)
	frame = gui and gui:FindFirstChild("KartSelector", true)
	if not (gui and frame) then
		warn("[GridSelector] ModalUI.SelectorUI.KartSelector missing; ability picker disabled")
		return false
	end
	gui.Visible = false -- start hidden at runtime even if left visible in Studio for editing

	-- Scoped to Title: `Completed` is no longer unique in this design — the Stock banner and every loan
	-- clock use the name too, and a recursive search from the root can land on one of those.
	local titleBox = frame:FindFirstChild("Title")
	header = ((titleBox or frame) :: Instance):FindFirstChild("Completed", true)
	timerLabel = frame:FindFirstChild("SelectorTimer", true)
	bindTabs(frame)
	local stock = frame:FindFirstChild("Stock")
	stockBanner = if stock and stock:IsA("GuiObject") then stock else nil
	if stockBanner then
		stockBanner.Visible = false
	end
	bindGrid(frame)
	bindShuffle()

	-- One shared ticker for every loan clock, parked while the picker is off screen. Per-tile loops
	-- would be one timer per card for a number that only ever changes once a second, together.
	Loop.every(1, function()
		for _, e in tiles do
			if e.loanUntil then
				paintLoan(e)
			end
		end
	end, { active = function()
		return frame ~= nil and frame.Visible
	end })

	closeButton = gui:FindFirstChild("CloseButton", true)
	if closeButton then
		closeButton.Visible = false
		muteButton(closeButton)
		UIAnim.bindButton(closeButton)
		-- Only the BUTTON gets the close cue; close() itself also runs when the round phase moves on,
		-- and a dismissal sound there would play over the race starting.
		closeButton.Activated:Connect(function()
			UiSound.close()
			if onCloseCb then onCloseCb() end
		end)
	end

	local screen = frame
	ScreenManager.register(SCREEN, function(v)
		screen.Visible = v
		updateEnabled()
	end, screen)

	bound = true
	return true
end

function GridSelector.isBound(): boolean
	return bound
end

-- A fresh copy of the authored LOAN badge (the clock the picker draws on a stock-shelf ability), for
-- any other surface that has to say the same thing -- the race HUD wears one on a loaned card.
-- Served from here because this module owns the tile prototype: the authored samples are cleared out
-- of the grid at bind, so by then this is the only copy left in the game.
function GridSelector.loanBadge(): GuiObject?
	local proto = tileProto
	local mark = if proto then proto:FindFirstChild("Preview", true) else nil
	return if mark and mark:IsA("GuiObject") then mark:Clone() else nil
end

function GridSelector.slotCount(): number
	return #tabs
end

-- Show only the first `n` tabs; nil restores every authored one. For a picker that hands its slots
-- over a few at a time (the tutorial's one-per-round), where a tab that is drawn but refuses to open
-- reads as broken. The bar is a UIListLayout, so what is left re-centres -- no geometry is written.
function GridSelector.setTabLimit(n: number?)
	for i, t in tabs do
		t.item.Visible = n == nil or i <= n
	end
end

-- Tabs and tiles are both the in-race bar's card, so both are dressed by the shared AbilityCard painter
-- and a tier reads identically in the picker and the HUD. Tier comes from AbilityIcon, so an equipped
-- skin outranks the ability's own.
local function dressCard(root: GuiObject, abilityId: string?): () -> ()
	return AbilityCard.dress(root, AbilityIcon.rarity(abilityId))
end

-- An ability with no uploaded art left the slot EMPTY, which reads as a broken tile rather than as a
-- missing icon -- and an admin-gifted ability is the case that has no art at all. So the slot always
-- says something: whatever AbilityIcon.glyph gives it — the ability's own emoji, or the Admin tier's
-- green "?" for a dev-only one. Same answer the admin panel's cards give (AdminKit.icon).
local function paintIcon(icon: ImageLabel, abilityId: string?, image: string?)
	local mark = icon:FindFirstChild("MissingIcon")
	if type(image) == "string" and image ~= "" then
		icon.Image = image
		icon.Visible = true
		if mark then
			mark:Destroy()
		end
		return
	end
	icon.Image = ""
	icon.Visible = true
	local glyph, glyphColor = AbilityIcon.glyph(abilityId)
	if not mark then
		local label = Instance.new("TextLabel")
		label.Name = "MissingIcon"
		label.BackgroundTransparency = 1
		label.Size = UDim2.fromScale(1, 1)
		label.Font = Enum.Font.GothamBlack
		label.TextScaled = true
		label.TextColor3 = Color3.new(1, 1, 1)
		label.ZIndex = icon.ZIndex
		label.Parent = icon
		mark = label
	end
	;(mark :: TextLabel).Text = glyph
	;(mark :: TextLabel).TextColor3 = glyphColor or Color3.new(1, 1, 1)
end

-- mm:ss, the shape the authored sample label ships ("05:00"). Hours never happen: the shelf cycle is
-- minutes long, so a wider clock would only ever read "00:".
local function clockText(seconds: number): string
	local left = math.max(0, math.floor(seconds))
	return string.format("%02d:%02d", left // 60, left % 60)
end

-- A LOANED tile wears the clock; an owned one is the same art with it hidden (two-state authored art).
-- Called on build and again every second by the ticker, so it must stay cheap and idempotent.
function paintLoan(e: Tile)
	local on = e.loanUntil ~= nil
	if e.mark then
		e.mark.Visible = on
	end
	if e.clock then
		e.clock.Visible = on
		if on then
			e.clock.Text = clockText((e.loanUntil :: number) - StockAccess.now())
		end
	end
end

-- THE DENY SIGN, over the whole card: the authored `Blocked` overlay the ranked ban vote stamps on a
-- card that is out of this race. Stamped rather than merely dimmed because a dim tile already means
-- "spoken for, pick another", and "gone from this race" is a different sentence.
-- The code-built sign below is only the fallback for a tile whose design ships neither state.
local DENY_ORDER = 50

local function denyMark(tile: GuiObject): GuiObject?
	local authored = tile:FindFirstChild(BLOCKED_NAME) or tile:FindFirstChild("Deny", true)
	if authored and authored:IsA("GuiObject") then
		UIAnim.noFadeTree(authored)
		return authored
	end
	local mark = Instance.new("ImageLabel")
	mark.Name = "Deny"
	mark.BackgroundTransparency = 1
	mark.Image = IconConfig.DENY
	mark.ScaleType = Enum.ScaleType.Fit
	mark.AnchorPoint = Vector2.new(0.5, 0.5)
	mark.Position = UDim2.fromScale(0.5, 0.5)
	mark.Size = UDim2.fromScale(1.02, 1.02)
	mark.ZIndex = DENY_ORDER
	mark.Visible = false
	mark.Parent = tile
	UIAnim.noFade(mark) -- the stamp is the message; the dim underneath it is not
	return mark
end

-- The card's own art, never the ban stamp's: `Blocked` ships an `AbilityIcon` of its own (the deny
-- sign), and a recursive find promises nothing about which of the two it lands on -- painting that one
-- overwrites the stamp with the ability that was banned.
local function cardPart(tile: GuiObject, name: string): Instance?
	local stamp = tile:FindFirstChild(BLOCKED_NAME)
	for _, d in tile:GetDescendants() do
		if d.Name == name and not (stamp and d:IsDescendantOf(stamp)) then
			return d
		end
	end
	return nil
end

-- A banned card is out of this race for everyone, so the stamp and the art under it read at full
-- strength. The dim is the "spoken for, pick another" sentence, and it is the wrong one here.
function paintBanned(e: Tile)
	if e.deny then
		e.deny.Visible = e.banned
	end
	if not e.banned then
		return
	end
	local function full(part: GuiObject?)
		if not part then return end
		UIAnim.noFadeTree(part)
		UIAnim.clearFade(part)
	end
	full(e.deny)
	full(e.icon)
end

local function decorateTile(tile: GuiObject, item, index: number): () -> ()
	local label = cardPart(tile, "Ability")
	if label and label:IsA("TextLabel") then
		label.Text = item.name or item.id
	end
	local icon = cardPart(tile, "AbilityIcon")
	if icon and icon:IsA("ImageLabel") then
		paintIcon(icon, item.id, item.image)
	end
	return dressCard(tile, item.id)
end

-- The authored tile ships no button; a transparent full-cover one is added rather than resizing any
-- of its art. Author a GuiButton inside the tile and that one is used instead.
local function clickTargetFor(tile: GuiObject): GuiButton
	local existing = tile:FindFirstChildWhichIsA("GuiButton", true)
	if existing then
		muteButton(existing)
		return existing
	end
	local hit = Instance.new("TextButton")
	hit.Name = "Hit"
	hit.Text = ""
	hit.BackgroundTransparency = 1
	hit.Size = UDim2.fromScale(1, 1)
	hit.ZIndex = 90
	hit.Parent = tile
	return hit
end

-- The Random tile. Never dealt and never diffed: it is authored in the grid and stays there, shown
-- only for a caller that passes onShuffle, so the training switcher and the match picker can differ.
-- It sorts to the FRONT (LayoutOrder 0 against the roster's 1..n) rather than trailing a list whose
-- length changes with what the player owns.
function bindShuffle()
	local tile = shuffleTile
	if not (tile and tile:IsA("GuiObject")) then
		return
	end
	tile.Visible = false
	tile.LayoutOrder = 0
	local button = clickTargetFor(tile)
	UIAnim.bindButton(button, { target = tile })
	button.Activated:Connect(function()
		if locked or not onShuffleCb then
			return
		end
		UiSound.play(UiSound.ABILITY, PICK_VOL, PICK_PITCH)
		onShuffleCb()
	end)
end

-- A disabled tile stays in the grid, dimmed and unclickable, rather than being pulled out of it: the
-- caller's roster is the same list on every tab, so removing entries would reflow every remaining tile
-- on each pick — the "the whole screen refreshes" that this widget must not do.
local DIM_ALPHA = 0.62
local DIM_TIME = 0.18

local function setTileDimmed(e: Tile, on: boolean)
	if e.dimmed == on then return end
	e.dimmed = on
	UIAnim.fadeTree(e.tile, if on or locked then DIM_ALPHA else 0, DIM_TIME)
	if on and e.glow then e.glow.Visible = false end
end

-- NOTHING LEFT TO PRESS. The last pick ends the screen, but the screen does not leave for another beat
-- — and for that beat the card just taken sat there bright and hoverable next to two dimmed ones, which
-- reads as a pick that did not register. Dimming the WHOLE grid, the fresh pick included, is the same
-- language the taken-elsewhere cards already speak, and the hit targets go with it so a second click
-- cannot land in the gap before the transition. Cleared by open(); the tiles are rebuilt anyway.
function GridSelector.setLocked(on: boolean)
	if locked == on then return end
	locked = on
	-- The Random tile is not in `tiles` (it is authored, never dealt), so it has to be dimmed by hand
	-- or it would sit there bright and clickable-looking beside a grid that has greyed out.
	if shuffleTile and shuffleTile:IsA("GuiObject") and shuffleTile.Visible then
		UIAnim.fadeTree(shuffleTile, if on then DIM_ALPHA else 0, DIM_TIME)
	end
	for _, e in tiles do
		UIAnim.fadeTree(e.tile, if on or e.dimmed then DIM_ALPHA else 0, DIM_TIME)
		if on then
			e.unbind() -- drops hover/press feedback; `Active = false` blocks Activated but still swells
			-- ...and that teardown STOPS the scale tween where it stands rather than releasing it, so the
			-- card just clicked froze mid-press (and mid setSelected punch) at whatever size it had
			-- reached. Settle every tile back to rest by hand — the lock is the end of the screen, and
			-- nothing else is coming to finish that spring.
			UIAnim.scaleTo(e.tile, 1)
		end
	end
end

local function buildTile(item, index: number): Tile
	local tile = (tileProto :: GuiObject):Clone()
	tile.Name = "Tile_" .. tostring(item.id)
	local id = item.id
	local button = clickTargetFor(tile)
	-- The clock label lives INSIDE the Preview badge, so hiding the badge takes the whole loan mark with
	-- it; both are held anyway, since the design has been re-nested before.
	local mark = tile:FindFirstChild("Preview", true)
	local e: Tile = {
		tile = tile,
		glow = tile:FindFirstChild("Glow", true),
		-- UIGridLayout positions by CellSize, so a tile's own UIScale can't disturb the grid
		unbind = UIAnim.bindButton(button, { target = tile }),
		stop = decorateTile(tile, item, index),
		dimmed = false,
		mark = mark,
		clock = (if mark then mark:FindFirstChild("Completed", true) else nil) :: TextLabel?,
		loanUntil = item.loanUntil,
		deny = denyMark(tile),
		icon = cardPart(tile, "AbilityIcon") :: GuiObject?,
		banned = item.banned == true,
	}
	paintLoan(e)
	paintBanned(e)
	if e.glow then e.glow.Visible = false end
	button.Activated:Connect(function()
		if locked then
			return -- the loadout is set and the screen is leaving; a click here means nothing
		end
		if e.dimmed then
			UIAnim.punch(tile, 0.94) -- squash, not a swell: this one is spoken for
			UiSound.play(UiSound.DENIED, DENY_VOL)
			return
		end
		UiSound.play(UiSound.ABILITY, PICK_VOL, PICK_PITCH)
		if onSelectCb then onSelectCb(id) end
	end)
	tile.Parent = grid
	return e
end

-- Diffed, not rebuilt. Tiles already on screen keep their instance (and their running shine), so a tab
-- switch only re-dims and re-orders — nothing is destroyed, re-dealt or scrolled back to the top. Only
-- genuinely new ability ids animate in.
-- Draw the eye to ONE tile and hold it there until cleared. The tutorial's: a first-timer facing a
-- full grid needs to be told which card, and pointing at the authored tile is the only honest way to
-- do it — nothing is drawn or overlaid, the card they are about to click is the thing that moves.
-- nil clears. Safe to call before the grid is populated; it re-applies on the next setItems.
function GridSelector.highlight(id: string?)
	-- One handle for the pulse AND the click icon (Pointer.attention), dropped up front so every
	-- decline below is a plain `return` rather than a second thing to remember to tear down.
	if highlightStop then
		highlightStop()
		highlightStop = nil
	end
	-- Every reason this can decline, named. The guards below are all legitimate, but from the outside
	-- they look identical to the hint never being asked for at all.
	local e = if id then tiles[id] else nil
	Log.printf("[GridSelector] highlight %s | tile=%s selected=%s dimmed=%s",
		tostring(id), tostring(e ~= nil), tostring(id ~= nil and id == selectedId),
		tostring(e ~= nil and e.dimmed == true))
	-- NEVER on the selected tile. The pulse drives the tile's UIScale, which is the same handle the
	-- selection and hover visuals use — pointing at a card the player has already taken leaves two
	-- animations writing one Scale every frame, and the selected card is the one seen throbbing.
	--
	-- ...and never a DIMMED tile. A card already sitting in another slot is drawn disabled and cannot
	-- be clicked, so pointing at one is an instruction the player is unable to follow.
	if not e or id == selectedId or e.dimmed then
		highlightedId = nil
		return
	end
	highlightedId = id
	highlightStop = Pointer.attention(e.tile)
end

function GridSelector.setItems(items)
	if not (grid and tileProto) then return end
	local firstFill = next(tiles) == nil
	local incoming: { [string]: boolean } = {}
	local fresh: { GuiObject } = {}

	local anyLoan = false
	for i, item in items do
		incoming[item.id] = true
		local e = tiles[item.id]
		if not e then
			e = buildTile(item, i)
			tiles[item.id] = e
			table.insert(fresh, e.tile)
		else
			-- A tile that survives a tab switch keeps its instance, so the loan has to be re-asserted
			-- rather than assumed: a shelf reset between two tabs is exactly when it changes.
			e.loanUntil = item.loanUntil
			paintLoan(e)
			e.banned = item.banned == true
			paintBanned(e)
		end
		anyLoan = anyLoan or item.loanUntil ~= nil
		e.tile.LayoutOrder = i
		setTileDimmed(e, item.disabled == true)
	end
	if stockBanner then
		stockBanner.Visible = anyLoan -- the line explains the clocks; with none up it explains nothing
	end

	for id, e in tiles do
		if not incoming[id] then
			e.stop()
			e.tile:Destroy()
			tiles[id] = nil
		end
	end
	if selectedId and not incoming[selectedId] then
		selectedId = nil
	end

	if firstFill then
		grid.CanvasPosition = Vector2.zero
	end
	syncCells() -- first populate can land before the screen has ever been laid out
	if #fresh > 0 then
		UIAnim.staggerIn(fresh, DEAL_GAP)
	end
	-- The tile a highlight was pointing at may have just been rebuilt; re-attach to the new one.
	if highlightedId then
		GridSelector.highlight(highlightedId)
	end
end

-- Drop every tile so the next setItems deals a fresh grid. For a caller taking the widget over from a
-- different roster (training vs. the match picker), not for a tab switch.
function GridSelector.clearItems()
	for id, e in tiles do
		e.stop()
		e.tile:Destroy()
		tiles[id] = nil
	end
	selectedId = nil
end

-- Selection is the authored `Glow` halo, which the design ships on so it can be seen in Studio.
function GridSelector.setSelected(id: string?)
	-- Selecting the card a hint was pointing at ends the hint here, not at the call site: every path
	-- that selects (a click, a gamepad pick, a re-assert from the server) has to clear it, and only
	-- this one is guaranteed to run on all of them.
	if id and highlightedId == id then
		GridSelector.highlight(nil)
	end
	local previous = selectedId
	selectedId = id
	for tid, e in tiles do
		local isSel = tid == id and not e.dimmed
		if e.glow then e.glow.Visible = isSel end
		if isSel and tid ~= previous then
			UIAnim.punch(e.tile, 1.12)
		end
	end
end

-- The active tab is haloed rather than rimmed in a flat accent: the card's rim already carries the
-- ability's tier, and writing a colour over it would trade "what is in this slot" for "which slot am I
-- editing". Glow answers the second question without touching the first -- the same halo a selected
-- tile lights, and the same one the HUD card lights when an ability is ready.
-- Stamp one tile that is ALREADY dealt. setItems is the other way in, and it rebuilds the roster --
-- which the ban screen must not do on a press: the grid the player is looking at is the grid they
-- picked from, and re-dealing it under the answer is the "whole screen refreshes" this widget avoids.
function GridSelector.setBanned(id: string)
	local e = tiles[id]
	if not e or e.banned then
		return
	end
	e.banned = true
	paintBanned(e)
	UIAnim.punch(e.tile, 0.94) -- the sign lands ON the card rather than fading in beside it
end

function GridSelector.setActiveTab(index: number)
	activeTab = index
	for i, t in tabs do
		local active = (i == index)
		if t.glow then
			t.glow.Visible = active
		end
		-- Pop only on the CHANGE: setActiveTab is re-asserted on every render, and an unguarded punch
		-- would restart on the live tab continuously.
		if active ~= (t.item:GetAttribute("GridActive") == true) then
			t.item:SetAttribute("GridActive", active)
			if active and t.keybind then UIAnim.punch(t.keybind, 1.14) end
		end
	end
end

function GridSelector.setTabContent(index: number, abilityId: string?)
	local t = tabs[index]
	if not t then return end
	local has = type(abilityId) == "string" and abilityId ~= ""
	local id = if has then abilityId :: string else nil
	if t.icon then
		-- An EMPTY tab (no ability chosen yet) still hides outright; only a chosen one with no art falls
		-- back to the glyph, or the untouched tabs would all show a "?" before anything is picked.
		if id then
			paintIcon(t.icon, id, AbilityIcon.image(id))
		else
			t.icon.Image = ""
			t.icon.Visible = false
		end
	end
	-- Restarted rather than left running: a new tier is a new ramp, and leaving the old scroll on would
	-- capture a mid-scroll frame as the tile's resting colour.
	if t.shine then
		t.shine()
	end
	t.shine = dressCard(t.item, id)
end

-- `urgent` reddens the clock, punches it and pitches the beat up. Driven off the DISPLAYED text
-- changing, not elapsed time: callers poll this several times a second and re-send the same string, so
-- reacting to every call would be a permanent vibration and a buzz rather than a heartbeat.
function GridSelector.setTimer(text: string, urgent: boolean?)
	if not timerLabel then return end
	local next_ = text or ""
	local ticked = timerLabel.Text ~= next_ and next_ ~= ""
	timerLabel.Text = next_
	timerLabel.TextColor3 = if urgent then TIMER_URGENT else TIMER_CALM
	if ticked then
		UiSound.play(TICK_SOUND, if urgent then TICK_URGENT_VOL else TICK_VOL, if urgent then TICK_URGENT_PITCH else 1)
		if urgent then
			UIAnim.punch(timerLabel, 1.3)
		end
	end
end

-- Punches on a real CHANGE, so stepping Q -> E -> R and the final "loadout set" both land as a beat
-- instead of a silent text swap.
function GridSelector.setTitle(text: string)
	if not header then return end
	local next_ = text or ""
	if header.Text ~= next_ then
		header.Text = next_
		UIAnim.punch(header, 1.1)
	end
end

function GridSelector.open(config)
	Log.print(("[SelProbe] GridSelector.open bound=%s tabs=%d screenNow=%s"):format(
		tostring(bound), #tabs, tostring(ScreenManager.getCurrent())))
	if not bound then return end
	config = config or {}
	onSelectCb, onTabCb, onCloseCb = config.onSelect, config.onTab, config.onClose
	onShuffleCb = config.onShuffle
	if shuffleTile and shuffleTile:IsA("GuiObject") then
		shuffleTile.Visible = onShuffleCb ~= nil
	end
	if stockBanner then
		stockBanner.Visible = false -- the first setItems decides; a stale line must not survive the open
	end
	locked = false -- a lock belongs to the loadout that raised it, never to the next caller
	GridSelector.clearItems() -- a new caller deals its own grid; only tab switches reuse tiles
	if closeButton then
		closeButton.Visible = onCloseCb ~= nil
	end
	if header then
		header.Text = config.title or ""
	end

	local labels = config.tabs or {}
	for i, t in tabs do
		local label = labels[i]
		t.item.Visible = label ~= nil
		if label and t.key then
			t.key.Text = label
		end
	end

	GridSelector.setTimer("")
	UiSound.play(UiSound.OPEN, 0.5)
	-- soft: whatever screen we take over from floats on the same MatchBackdrop, so this hands over
	-- with an eased dip instead of a full-black snap between two lit screens.
	ScreenManager.show(SCREEN, true)
	task.delay(1.5, function()
		Log.print(("[SelProbe] +1.5s screen=%s SelectorUI.Visible=%s KartSelector.Visible=%s blockedBy=%s tiles=%d"):format(
			tostring(ScreenManager.getCurrent()),
			tostring(gui and gui.Visible), tostring(frame and frame.Visible),
			tostring(gui and require(Shared:WaitForChild("UI")).blockedBy(gui)),
			grid and #grid:GetChildren() or -1))
	end)
end

function GridSelector.close()
	GridSelector.highlight(nil) -- never leak an attention pulse into the next thing this widget shows
	onSelectCb, onTabCb, onCloseCb, onShuffleCb = nil, nil, nil, nil
	activeTab = 0
	-- Release the shared scrim HERE, not as a side effect of frame.Visible flipping in
	-- updateEnabled: this close hides at the ScreenGui level and can early-return below, so on
	-- both paths the flip never lands and the refcount was left holding the backdrop up over the
	-- race. hide() is deferred, so a vote -> selection handover still cancels it in the same frame.
	if backdropShown then
		backdropShown = false
		MatchBackdrop.hide()
	end
	if shuffleTile and shuffleTile:IsA("GuiObject") then
		shuffleTile.Visible = false
	end
	if stockBanner then
		stockBanner.Visible = false
	end
	if closeButton then
		closeButton.Visible = false
	end
	-- isActive, NOT getCurrent: a close spammed within a wipe of its own open (T mashed in training)
	-- reads the screen as not-yet-current, returns here, and the wipe then lands a picker nothing is
	-- left to take down — the selector stranded over the lobby.
	if not ScreenManager.isActive(SCREEN) then return end
	-- Sink the picker away first so it LEAVES rather than being cut off by the hide, then hide soft
	-- (no cover) — the karts behind are already on screen and need no masking.
	if frame and frame.Visible then
		UIAnim.sinkOut(frame, 26)
	end
	task.delay(0.05, function()
		ScreenManager.requestHide(SCREEN, true)
	end)
end

return GridSelector
