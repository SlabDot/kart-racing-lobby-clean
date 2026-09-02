--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: Notice
--[[@description:
	ONE reusable on-screen notice system — every transient text overlay routes through it
	instead of each owning a ScreenGui. Drives the authored StarterGui.Notice. Four modes:

	  Notice.ok(text, opts?)               -- green text: it worked
	  Notice.fail(text, opts?)             -- red text: it didn't
	  Notice.global(text, opts?)           -- server-wide announcement, on the authored GlobalMessages row
	  Notice.banner(heading, body, dur?)   -- top slide-in card (code-placed; kept for its old callers)
	  Notice.setWarning(on, text?, color?) -- persistent flashing centre warning (wrong way)
	  Notice.card(templateName, opts?)     -- mount an authored card into the toast stack, caller-dismissed
	  Notice.panel(title, body, opts?)     -- the authored green / red receipt card: headline + line

	The TOASTS are the everyday one. A toast is now ONE TEXT LABEL — the authored
	Notice.ToastTemplates.Line — cloned into
	Notice.Toasts, a full-screen frame with a UIListLayout. No card, no badge, no second line: the
	green and red panels are gone and the WORDS carry the colour. They STACK rather than replace: two
	results landing together (a gift sent and a gift received) are two separate answers, and coalescing
	them would swallow one. Oldest expires first, and the stack is capped so a burst can't paper the
	screen. The stack rides at the top of the screen and only drops to its authored spacing while a
	GlobalMessages row is actually up there to clear.

	THE COLOUR IS STILL THE MESSAGE, it just moved from the panel to the text: ok writes TEXT_COLOR.good
	and fail writes .bad, every time, so a caller can no more pick a tint than it could pick a template.
	The label's authored UIGradient is left alone — it is a top-light/bottom-dark SHADING ramp that
	multiplies over whichever colour is written, so the art still owns the look.

	ONE MESSAGE. A toast takes a single string and shows it -- there is no title, no subtitle and no
	"Title: body" join, because a label with one line has nowhere to put a second half and a colon in
	the middle of it just spends characters announcing the sentence that follows. Write the thing you
	mean: "Not enough Volts", "Nitro Wheel went to Bob", "That kart is out of stock". About forty
	characters fit at full size; past that the label halves to make room for a second line.

	`opts.highlight` is the ONE exception to the colour rule: a phrase inside the line wears an item's
	tier ramp while the rest goes white. For news about a THING (an admin gift) rather than a verdict --
	nothing worked or failed, so there is no green to write. See docs/notifications.md.

	`opts.icon` is accepted and ignored on a LINE — the label has no badge slot. The receipt card has
	one, and there it is honoured: see `panel`.

	THE RECEIPT IS THE EXCEPTION (`panel`). A till hands over a thing, and that answer has two halves
	the composer already knows -- what happened ("Bought!") and what it happened to ("Nitro Wheel ×3").
	The authored green and red cards have a slot for each, so a purchase is shown on the card and
	the panel carries the colour again; everything else stays a line, where a second half has nowhere to
	go. Missing art falls back to the line, so the receipt is never lost to a renamed template.

	Lazy-binds the GUI on first use; a missing GUI just no-ops.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local HudScale = require(script.Parent:WaitForChild("HudScale"))
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))
local UiSound = require(script.Parent:WaitForChild("UiSound"))
-- Zone only, and it requires nothing back (just Scripts/Zones), so this cannot cycle through the
-- forty-odd modules that require Notice.
local PlayerState = require(script.Parent:WaitForChild("PlayerState"))

local Notice = {}

local banner: Frame? = nil
local heading: TextLabel? = nil
local body: TextLabel? = nil
local warning: TextLabel? = nil
local bound = false

local BANNER_SHOWN = UDim2.new(0.5, 0, 0, 24)
local BANNER_HIDDEN = UDim2.new(0.5, 0, 0, -90)

-- Above EVERY other screen. A notice is the answer to something the player just did, so it must never
-- end up behind the panel that caused it — and it was: authored at 50, it lost to WinPanel (60) and
-- the admin panel (100), so a toast raised from either was invisible. Asserted in code rather than
-- left to the authored value, because a re-import resets it and the only symptom is a cue nobody sees.
local DISPLAY_ORDER = 150

local function raise(gui: Instance?)
	if gui and gui:IsA("ScreenGui") and gui.DisplayOrder < DISPLAY_ORDER then
		gui.DisplayOrder = DISPLAY_ORDER
	end
end

-- A notice canvas is full-bleed, always Visible and transparent — it exists to position cards, not to
-- be touched. Left hit-testable it covers the ENTIRE screen at DisplayOrder 150, which put a dead
-- sheet over every world panel in the game: the leaderboard board's rows stopped taking presses from
-- any angle, because the press never reached the world at all.
--
-- Interactable (not Active) is the switch: Active only stops THIS frame sinking a press, while
-- Interactable takes the frame and its whole subtree out of the hit test. Safe on these two because
-- nothing inside a toast or a banner is pressable — the only buttons in this ScreenGui are under
-- PartyInvitation, which is a sibling and keeps its own.
local function passThrough(node: Instance?)
	if node and node:IsA("GuiObject") then
		node.Interactable = false
	end
end

-- Resolve the authored GUI once. Returns true if usable.
local function resolve(): boolean
	if bound then
		return banner ~= nil or warning ~= nil
	end
	bound = true
	local lp = Players.LocalPlayer
	local pg = lp and lp:WaitForChild("PlayerGui", 10)
	local gui = pg and pg:WaitForChild("Notice", 10)
	raise(gui)
	local root = gui and gui:FindFirstChild("Root")
	if not root then
		return false
	end
	passThrough(root)
	banner = root:FindFirstChild("Banner") :: Frame?
	heading = banner and banner:FindFirstChild("Heading") :: TextLabel?
	body = banner and banner:FindFirstChild("Body") :: TextLabel?
	warning = root:FindFirstChild("Warning") :: TextLabel?
	-- The WIDGETS, not their canvas. `root` is full-bleed (Size {1,1}, anchored top-left), and scaling
	-- that drags its contents toward the corner instead of shrinking them in place — the same fault
	-- that put toasts 128px off-centre on a phone (see resolveToasts). These three are each anchored
	-- centre, so scaling them individually shrinks them where they stand.
	-- They DO need it, unlike the toasts: their sizes are raw pixels (Flash and Warning are 700 wide),
	-- so on a 667-wide phone an unscaled banner is wider than the screen. No aspect constraint to
	-- double up against here, which is what makes the viewport fit the right tool for these.
	for _, node in { banner, root:FindFirstChild("Flash"), warning } do
		if node and node:IsA("GuiObject") then
			HudScale.attach(node, { min = 0.7, max = 1.0 })
		end
	end
	return true
end

-- ── top banner (heading + body, slide in/out) ────────────────────────────────
local bannerToken = 0
function Notice.banner(headingText: string, bodyText: string, duration: number?)
	if not resolve() or not banner then
		return
	end
	bannerToken += 1
	local myToken = bannerToken
	if heading then heading.Text = headingText end
	if body then body.Text = bodyText end
	banner.Position = BANNER_HIDDEN
	banner.Visible = true
	UIAnim.tween(banner, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Position = BANNER_SHOWN })
	task.delay(duration or 4.5, function()
		if myToken ~= bannerToken or not banner then return end
		UIAnim.tween(banner, TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.In), { Position = BANNER_HIDDEN }, function()
			if myToken == bannerToken and banner then banner.Visible = false end
		end)
	end)
end

-- ── toasts (green text = it worked, red text = it didn't) ───────────────────

export type ToastOpts = {
	kind: ("good" | "bad")?,
	duration: number?,
	-- Accepted and IGNORED: the toast is a text label with no badge slot. Kept in the type so the ~50
	-- call sites that name what their news is about survive a template that grows one back.
	icon: string?,
	-- BACKGROUND NEWS, not an answer. A shelf rotated, a quest finished, a gift arrived — things that
	-- happen TO the player rather than because of something they just pressed. Ambient toasts are
	-- dropped outside the lobby side and training (see `ambientWanted`): mid-race the player is driving,
	-- and a card about the shop is noise on top of the one screen they cannot look away from.
	-- Everything unflagged is an ANSWER ("Can't cast", "On cooldown", "LAP 3!") and always shows —
	-- a refusal with no reason is worse in a race than anywhere else.
	ambient: boolean?,
	-- A phrase inside `text` that wears an item's own rarity ramp while the rest of the line stays
	-- WHITE. The toast is then news about a thing rather than a verdict, so it drops the green/red -- a
	-- gift arriving is not something that "worked".
	highlight: string?,
	highlightRarity: string?,
}

-- THE VERDICT, in the only channel a text-only toast has. Written every time, so a re-imported label
-- cannot drift back to the authored white.
--
-- The label's own UIGradient MULTIPLIES over these (rotation 90, white down to 148,149,149), so what
-- lands on screen is the colour at the top of the glyph and ~58% of it at the bottom. Both are the
-- flat channel by request -- 255,0,0 over 148,0,0 and 0,255,0 over 0,148,0 -- so neither carries a
-- tint the other doesn't.
local TEXT_COLOR = { good = Color3.fromRGB(0, 255, 0), bad = Color3.fromRGB(255, 0, 0) }
local WHITE = Color3.new(1, 1, 1)

-- ONE NAME PER PIECE OF ART, ONE HOME. Notice.ToastTemplates holds every template; Notice.Toasts is
-- the stack and holds nothing but its layout. A lookup is therefore a child access, and every slot
-- below is an exact path down from its card -- nothing in this file searches descendants.
--
-- That is a rule rather than a preference, and the art is why: each receipt card ships TWO UIStrokes
-- named `Inner`, and `Notification` is the unread badge on every hotbar button in the game. A
-- recursive FindFirstChild for either has more than one right answer and no symptom when it takes the
-- wrong one -- the same trap that had a UIGradient answering for a button in the garage.
local TEMPLATE_HOME = "ToastTemplates"
local TEMPLATE = {
	line = "Line",
	good = "Good",
	bad = "Bad",
}

-- The writable slots inside a receipt card. Both cards ship the same shape; `IconHolder` is authored
-- empty and the badge hangs off the card itself.
local SLOT = {
	headline = { "TextHolder", "MainTxt" },
	body = { "TextHolder", "Description" },
	badge = { "Icon" },
}

local function slot(card: GuiObject, path: { string }): Instance?
	local node: Instance? = card
	for _, step in path do
		node = node and node:FindFirstChild(step)
	end
	if not node and RunService:IsStudio() then
		warn(`[Notice] {card.Name} has no {table.concat(path, ".")}; that slot goes unwritten`)
	end
	return node
end

local function slotText(card: GuiObject, path: { string }): TextLabel?
	local node = slot(card, path)
	return if node and node:IsA("TextLabel") then node else nil
end

local function slotImage(card: GuiObject, path: { string }): ImageLabel?
	local node = slot(card, path)
	return if node and node:IsA("ImageLabel") then node else nil
end

local TOAST_TIME = 3
local MAX_TOASTS = 4 -- past this the oldest is retired early; a burst must not paper the screen
local TOAST_IN, TOAST_OUT = 0.18, 0.22

-- THE CUE, and why it is quieter than a UI click. A toast is not a button press: it arrives while the
-- player is reading or driving something else, so it only has to be noticed, not acknowledged. 0.5 (the
-- UiSound default) was pitched for a deliberate press.
local TOAST_VOLUME = 0.32

-- ONE SOUND PER BURST. Toasts are announced by independent systems that share a clock — the hourly
-- shelves all rotate on the same boundary, a purchase pays out several rewards — so "two cards" is a
-- normal frame and "two identical thumps a frame apart" is what made it read as a glitch. The cards
-- still stack (that is the news); only the second cue inside this window is dropped.
local SOUND_GAP = 0.6
local lastSoundAt, lastSoundKind = 0, "good"

local toastHolder: Frame? = nil
local toastTemplates: Instance? = nil
local toastTemplate: TextLabel? = nil
local liveToasts: { GuiObject } = {}
local toastSeq = 0

-- WHERE THE STACK PARKS, and the whole rule is "is anything else up there".
--
-- In a MATCH the top strip belongs to RaceInfoHud (laps + timer, authored top-centre down to ~0.123
-- of the screen), so the stack parks below it. Everywhere else without lobby chrome the strip is
-- empty and the toast rides at TOP. Neither clears the Roblox topbar: adding GetGuiInset().Y parked
-- every toast ~70px down a phone screen to avoid a strip whose MIDDLE is empty (the topbar's buttons
-- live at its far edges, and this ScreenGui is IgnoreGuiInset, so y=0 is genuinely the top of the
-- display).
--
-- On the LOBBY SIDE it is not empty. Measured off the authored art: the Volts pill is top-CENTRE at
-- y 0.019..0.091, and a GlobalMessages row lands in the same strip at 0.006..0.106 — and the toast is
-- nearly half the screen wide, so at TOP all three sit on top of each other. TOP_CLEAR drops below
-- both. One number rather than two: the authored PaddingTop it replaces was 0.01, which never cleared
-- the row it was supposed to be spaced against.
--
-- AN OPEN PANEL DOES NOT MOVE IT, and that is a correction rather than an omission. There used to be a
-- third park at 0.24, reasoning that with a panel up the strip belongs to the panel's header. But
-- FullscreenShop is authored 0.000..1.000: there is no free strip under its header to drop into, so
-- 0.24 just parked the toast in the MIDDLE of the shop, which is where it read as broken. A toast is
-- at DisplayOrder 150, above every panel in the game, so it does not need a gap in the chrome — it
-- needs to be where the player already looks for it, and that is under the Volts pill whether or not
-- something is open in front of it.
local TOAST_TOP = UDim.new(0, 12)
local TOAST_TOP_CLEAR = UDim.new(0.11, 0)
local TOAST_TOP_MATCH = UDim.new(0.14, 0)
local TOAST_SHIFT = TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local toastPadding: UIPadding? = nil
local globalsOnScreen = false -- written by the globals section below
local zoneWatched = false

-- isShowroom as well as the zone: the garage is reachable from training with the kart still held, and
-- for that whole session the zone reads Training while the garage chrome is on screen.
local function toastTop(): UDim
	if globalsOnScreen or PlayerState.isLobby() or PlayerState.isShowroom() then
		return TOAST_TOP_CLEAR
	end
	if PlayerState.isMatch() then
		return TOAST_TOP_MATCH
	end
	return TOAST_TOP
end

local function syncToastTop()
	local pad = toastPadding
	if not pad then
		return
	end
	local want = toastTop()
	if pad.PaddingTop == want then
		return
	end
	-- Tweened, because a global message arriving or expiring under a live toast would otherwise teleport
	-- the whole stack down the screen mid-read.
	TweenService:Create(pad, TOAST_SHIFT, { PaddingTop = want }):Play()
end

local function resolveToasts(): Frame?
	if toastHolder and toastHolder.Parent and toastTemplate then
		toastHolder.Visible = true
		return toastHolder
	end
	local lp = Players.LocalPlayer
	local pg = lp and lp:WaitForChild("PlayerGui", 10)
	local gui = pg and pg:WaitForChild("Notice", 10)
	raise(gui) -- toasts can resolve before the banner ever does, so both entry points assert it
	local holder = gui and gui:FindFirstChild("Toasts")
	if not (holder and holder:IsA("Frame")) then
		return nil
	end
	passThrough(holder)
	-- The canvas, not a card: a full-bleed transparent frame that exists to position clones. Authored
	-- false (and re-imported false again), which hides every toast in the game with no other symptom —
	-- the clone lands, fades in, expires, and nobody ever sees it. Owned here so Studio cannot take it.
	holder.Visible = true
	local templates = gui and gui:FindFirstChild(TEMPLATE_HOME)
	if not templates then
		warn(`[Notice] Notice has no {TEMPLATE_HOME}; no toast has art to clone`)
		return nil
	end
	local tpl = templates:FindFirstChild(TEMPLATE.line)
	if not (tpl and tpl:IsA("TextLabel")) then
		warn(`[Notice] {TEMPLATE_HOME} has no {TEMPLATE.line} TextLabel to clone; toasts have nowhere to go`)
		return nil
	end
	toastTemplate = tpl
	toastTemplates = templates
	toastHolder = holder
	-- A template is never the thing on screen -- only our clones are, and they land in the stack, not
	-- here. The art has shipped one Visible more than once, and in the stack that parked a permanent
	-- card with nothing to expire it. Owned here so a re-import cannot bring it back.
	for _, node in templates:GetChildren() do
		if node:IsA("GuiObject") then
			node.Visible = false
		end
	end
	toastPadding = holder:FindFirstChildOfClass("UIPadding")
	syncToastTop()
	-- A toast alive across the lobby/match boundary must slide to the other park, not sit on the HUD
	-- that just appeared. Once: resolve can re-run after a re-copied screen, the zone watch survives it.
	if not zoneWatched then
		zoneWatched = true
		PlayerState.observe(function()
			syncToastTop()
		end)
	end
	-- NO HudScale HERE, and it is worth saying why it was removed rather than left as an oversight.
	-- `holder` is a FULL-BLEED canvas (Size {1,1}, anchored top-left); the cards are positioned inside
	-- it by a UIListLayout. A UIScale scales around its object's anchor, so scaling the canvas dragged
	-- everything in it toward the top-left corner — measured, a toast landed 128px left of centre and
	-- at 70% size on a phone, while a desktop (where the fit clamps to 1.00) showed nothing wrong at
	-- all. That is the whole "it doesn't spawn right on mobile" report. NEVER attach a
	-- full-bleed frame. Nothing replaces it: the label is sized in SCALE and TextScaled, so its footprint is already a
	-- constant fraction of the screen on every device. Adding a viewport fit on top is the double-scale
	-- docs/responsive-ui warns about.
	return holder
end

local function retire(card: GuiObject)
	local idx = table.find(liveToasts, card)
	if not idx then
		return -- already on its way out
	end
	table.remove(liveToasts, idx)
	UIAnim.fadeTree(card, 1, TOAST_OUT, function()
		card:Destroy()
	end)
end

-- Where background news is welcome: the places the player is standing around and CAN act on it —
-- the lobby side (Lobby / Queue / Garage) plus Training, where they are driving but nothing is at
-- stake. Match and Spectate are the two zones where the screen belongs to the race.
-- Deliberately a zone test and not "is a kart under me": the garage is reachable from training with
-- the kart still held, and a restock notice is exactly what belongs on screen there.
local function ambientWanted(): boolean
	return PlayerState.isLobby() or PlayerState.isTraining()
end

-- ~42 characters fit on ONE full-height line of the authored label (measured: its 915x47px box at
-- 1080p in GothamSSm). Past that TextScaled falls back to two half-size lines, which is the difference
-- between a toast read at a glance and one nobody finishes. Studio-only, because the fix is always a
-- reword at the call site and there is nothing a player could do about it.
local LINE_BUDGET = 42

local HIGHLIGHT_RAMP_ROTATION = 90

-- A UIGradient runs across the WHOLE label, so a gradient on one phrase of a sentence cannot be drawn
-- by colouring the label. Two identical labels are stacked instead and each hides the other's half
-- through RichText transparency: same string, same box, same font, so they wrap and scale identically
-- and the visible glyphs land on top of each other whatever the line breaks turn out to be. Measuring
-- the phrase and shaping a ColorSequence around it was the alternative, and it only holds for a line
-- that never wraps -- which this one does, at 42 characters.
local function escape(text: string): string
	local out = string.gsub(text, "&", "&amp;")
	out = string.gsub(out, "<", "&lt;")
	return (string.gsub(out, ">", "&gt;"))
end

local function veil(text: string): string
	return if #text > 0 then `<font transparency="1">{escape(text)}</font>` else ""
end

local function paintHighlight(card: TextLabel, text: string, phrase: string, rarity: string?)
	local at = string.find(text, phrase, 1, true)
	if not at then
		card.Text = text
		return
	end
	local head, tail = string.sub(text, 1, at - 1), string.sub(text, at + #phrase)
	card.RichText = true
	card.Text = escape(head) .. veil(phrase) .. escape(tail)
	card.TextColor3 = WHITE

	local over = card:Clone()
	over.Name = "Highlight"
	over.AnchorPoint = Vector2.zero
	over.Position = UDim2.new()
	over.Size = UDim2.fromScale(1, 1)
	over.BackgroundTransparency = 1
	over.Visible = true
	over.Text = veil(head) .. escape(phrase) .. veil(tail)
	-- A UIStroke is NOT covered by RichText's font transparency: it outlines the veiled glyphs too. So
	-- the clone's stroke drew the head and tail a second time and the whole line read bold and muddy.
	-- The card underneath keeps its own, which is what still outlines the phrase.
	for _, stroke in over:GetChildren() do
		if stroke:IsA("UIStroke") then
			stroke:Destroy()
		end
	end
	over.Parent = card
	-- Lazy: RarityPaint pulls in the ramp sheet and the scroll rail, and Notice is required on the boot
	-- path by things that must render before any of that exists.
	local RarityPaint = require(script.Parent:WaitForChild("RarityPaint")) :: any
	-- VERTICAL, unlike the ramp everywhere else. The gradient spans the whole LABEL, which here is the
	-- whole sentence, so a horizontal one hands the phrase whatever slice of the ramp it happens to sit
	-- over -- "Black Hole" came out half red and half white. Down the glyphs, every letter of the phrase
	-- gets the entire ramp no matter where in the line it lands or how the line wraps.
	RarityPaint.ramp(over, rarity or "Common", { ensure = true, rotation = HIGHLIGHT_RAMP_ROTATION })
end

-- Sounded on the way IN rather than from ok/fail, so every route to a card is covered by one call and
-- one that could not render stays silent. Layered: a toast almost always lands on the click that
-- caused it, and UiSound's own throttle would read it as that click repeating — which is why the burst
-- gate has to be Notice's own rather than something UiSound could have answered.
--
-- A RED TOAST INTERRUPTS. Inside the window the second cue is normally dropped, but a refusal landing
-- under a confirmation is the one pairing where the second card is the important one ("Purchase
-- Complete" then "Not enough Volts" for the next click), so bad beats good once.
local function cue(kind: string)
	local now = os.clock()
	local interrupts = kind == "bad" and lastSoundKind ~= "bad"
	if now - lastSoundAt >= SOUND_GAP or interrupts then
		lastSoundAt, lastSoundKind = now, kind
		UiSound.play(if kind == "bad" then "Notif Bad" else "Notif Good", TOAST_VOLUME, nil, true)
	end
end

-- One toast. Returns nothing: a caller that needs to take it back wants a different widget.
function Notice.toast(text: string, opts: ToastOpts?)
	local o = opts or {}
	-- Before resolveToasts, so a suppressed notice costs nothing and never touches the stack.
	if o.ambient and not ambientWanted() then
		return
	end
	local holder = resolveToasts()
	if not holder then
		return
	end
	local kind = o.kind or "good"
	local template = toastTemplate
	if not template then
		return
	end
	syncToastTop() -- no-op unless the topbar or the message row above changed since the last one
	cue(kind)

	-- Retire from the FRONT: the oldest card is the one the player has already read.
	while #liveToasts >= MAX_TOASTS do
		retire(liveToasts[1])
	end

	local card = template:Clone()
	toastSeq += 1
	card.Name = "Toast" .. toastSeq
	card.LayoutOrder = toastSeq -- newest at the bottom of the stack, so nothing jumps as one expires
	if #text > LINE_BUDGET and RunService:IsStudio() then
		warn(`[Notice] {#text} chars, over the {LINE_BUDGET} that fit one line — shorten it: "{text}"`)
	end
	if o.highlight and #o.highlight > 0 then
		paintHighlight(card, text, o.highlight, o.highlightRarity)
	else
		card.Text = text
		card.TextColor3 = if kind == "bad" then TEXT_COLOR.bad else TEXT_COLOR.good
	end
	card.Visible = true
	card.Parent = holder
	table.insert(liveToasts, card)

	-- Fade rather than pop: these arrive while the player is reading something else, and a card that
	-- springs in from nothing pulls the eye harder than the news usually deserves.
	UIAnim.fadeTree(card, 1, 0)
	UIAnim.fadeTree(card, 0, TOAST_IN)

	task.delay(o.duration or TOAST_TIME, function()
		if card.Parent then
			retire(card)
		end
	end)
end

-- A toast that is a WHOLE WIDGET rather than a line: the caller's own art, authored in
-- Notice.ToastTemplates, mounted into the same stack. It exists so a card with its own animation (the quest
-- card fills a bar, then stamps COMPLETED over it) does not grow a second ScreenGui — the stack, the
-- cap, the park, the fade and the cue stay with the one owner and the caller only drives what is
-- inside its clone.
--
-- No auto-expiry, which is the difference from `toast`: the card is on screen for as long as its own
-- sequence runs, so the caller dismisses it. Returns the clone and that dismiss; a missing template
-- returns nil and a no-op, so the caller falls back to a plain toast instead of erroring.
local function noop() end

function Notice.card(templateName: string, opts: { ambient: boolean?, silent: boolean? }?): (GuiObject?, () -> ())
	local o = opts or {}
	if o.ambient and not ambientWanted() then
		return nil, noop
	end
	local holder = resolveToasts()
	local templates = toastTemplates
	if not (holder and templates) then
		return nil, noop
	end
	local template = templates:FindFirstChild(templateName)
	if not (template and template:IsA("GuiObject")) then
		warn(`[Notice] {TEMPLATE_HOME} has no {templateName} to clone; that card has nowhere to go`)
		return nil, noop
	end
	syncToastTop()
	if not o.silent then
		cue("good")
	end
	while #liveToasts >= MAX_TOASTS do
		retire(liveToasts[1])
	end

	local card = template:Clone()
	toastSeq += 1
	card.Name = templateName .. toastSeq -- never the authored name: a re-resolve must not adopt a clone
	card.LayoutOrder = toastSeq
	card.Visible = true
	card.Parent = holder
	table.insert(liveToasts, card)
	UIAnim.fadeTree(card, 1, 0)
	UIAnim.fadeTree(card, 0, TOAST_IN)

	return card, function()
		if card.Parent then
			retire(card)
		end
	end
end

function Notice.ok(text: string, opts: ToastOpts?)
	local o: ToastOpts = if opts then table.clone(opts) else {}
	o.kind = "good"
	Notice.toast(text, o)
end

function Notice.fail(text: string, opts: ToastOpts?)
	local o: ToastOpts = if opts then table.clone(opts) else {}
	o.kind = "bad"
	Notice.toast(text, o)
end

-- THE RECEIPT CARD. Same stack, same cap, same cue and the same expiry as a line toast -- only the art
-- differs: the authored green / red cards named in TEMPLATE, whose `MainTxt` takes the headline and
-- `Description` the half it is about.
--
-- THE TITLE CARRIES THE COLOUR, and the card does not: both templates are a BLACK slab at 50%
-- transparency, and the green and the red live in MainTxt's authored UIGradient. So `kind` picking the
-- template IS the verdict being written -- green headline on Good, red on Bad, exactly the channel a
-- line toast uses. The gradient is asserted below rather than trusted: it is one Studio checkbox away
-- from leaving every receipt white, and that has no other symptom. Nothing else may paint that label
-- (a rarity ramp on it would take the verdict off the only thing wearing it), and the body stays grey.
--
-- THE BADGE is the one slot a caller owns. Authored as a check or a cross -- which on a card whose
-- headline is already green says the verdict twice -- so `opts.icon` replaces it with the SURFACE the news
-- is about: a wheel receipt wears the Backpack mark, a skin wears the Garage one, and the toast is
-- then drawn the same as the hotbar button it sends you to. Not the item's own art: at badge size that
-- is an unreadable second copy of the card it was just bought from. See IconConfig's surface marks.
local PANEL_TEMPLATE = { good = TEMPLATE.good, bad = TEMPLATE.bad }

export type PanelOpts = {
	kind: ("good" | "bad")?,
	duration: number?,
	ambient: boolean?,
	icon: string?, -- the surface mark for the badge; nil keeps the card's authored check / cross
	-- What to say when the card's art is missing, since a headline and a body have to become one line.
	-- Defaults to the two joined by a space.
	line: string?,
}

function Notice.panel(title: string, body: string?, opts: PanelOpts?)
	local o = opts or {}
	local kind = o.kind or "good"
	-- Asked BEFORE the mount, so a suppressed receipt does not fall through to a line toast that the
	-- same test would drop anyway.
	if o.ambient and not ambientWanted() then
		return
	end
	local card = Notice.card(PANEL_TEMPLATE[kind], { silent = true })
	if not card then
		Notice.toast(o.line or (if body and #body > 0 then `{title} {body}` else title),
			{ kind = kind, duration = o.duration })
		return
	end
	-- The stack is a UIListLayout, which owns Position: an authored AnchorPoint on the STACKING axis
	-- slides the card half its own height out of the row it was given. The line toast is authored at
	-- Y 0 for the same reason; X is the list's own centring and is left alone.
	card.AnchorPoint = Vector2.new(card.AnchorPoint.X, 0)
	local main = slotText(card, SLOT.headline)
	if main then
		main.Text = title
		local verdict = main:FindFirstChildOfClass("UIGradient")
		if verdict then
			verdict.Enabled = true
		end
	end
	local desc = slotText(card, SLOT.body)
	if desc then
		desc.Text = body or ""
		desc.Visible = body ~= nil and #body > 0
	end
	if o.icon and #o.icon > 0 then
		local badge = slotImage(card, SLOT.badge)
		if badge then
			badge.Image = o.icon
		end
	end
	cue(kind)
	task.delay(o.duration or TOAST_TIME, function()
		if card.Parent then
			retire(card)
		end
	end)
end

-- The original single-line call. `color` is accepted and ignored: TEXT_COLOR says whether it worked,
-- and honouring an arbitrary tint on top of that only ever contradicted it.
function Notice.flash(text: string, opts: { color: Color3?, duration: number?, kind: ("good" | "bad")?, icon: string? }?)
	local o = opts or {}
	Notice.toast(text, { kind = o.kind, duration = o.duration, icon = o.icon })
end

-- ── global messages (server-wide announcements) ──────────────────────────────
--
-- The authored StarterGui.Notice.GlobalMessages: a top-centre vertical list whose one child Frame is
-- the row — an avatar chip (Player1: PlayerImage + Username + Shine) beside the message itself
-- (Notification). Treated as a TEMPLATE and cloned, the same way the toasts treat theirs, so several
-- announcements stack instead of overwriting each other.
--
-- This is what an announcement wears now, in place of the code-positioned Root.Banner: the banner was
-- two labels in a frame this file placed by hand, and the design ships the real thing.

export type GlobalOpts = {
	userId: number?, -- the avatar chip; without one the chip stands down and the text takes the row
	name: string?,
	duration: number?,
}

local GLOBAL_TIME = 6 -- longer than a toast: this is somebody talking to the whole server
local MAX_GLOBALS = 3
local GLOBAL_IN, GLOBAL_OUT = 0.22, 0.25

local globalHolder: Frame? = nil
local globalTemplate: Frame? = nil
local liveGlobals: { Frame } = {}
local globalSeq = 0

local function resolveGlobals(): (Frame?, Frame?)
	if globalHolder and globalHolder.Parent and globalTemplate then
		return globalHolder, globalTemplate
	end
	local lp = Players.LocalPlayer
	local pg = lp and lp:WaitForChild("PlayerGui", 10)
	local gui = pg and pg:WaitForChild("Notice", 10)
	raise(gui)
	local holder = gui and gui:FindFirstChild("GlobalMessages")
	if not (holder and holder:IsA("Frame")) then
		return nil, nil
	end
	-- The authored row, never one of our own clones: this can re-resolve after a live message has been
	-- added (the cache drops when the holder is re-parented), and adopting a clone as the template would
	-- make every later message a copy of a copy — with the last sender's face baked in.
	local row: Frame? = nil
	for _, c in holder:GetChildren() do
		if c:IsA("Frame") and not string.match(c.Name, "^Global%d") then
			row = c
			break
		end
	end
	if not row then
		warn("[Notice] GlobalMessages has no row frame to use as a template; announcements have nowhere to go")
		return nil, nil
	end
	row.Visible = false -- the authored row IS the template; it is never the one on screen
	globalHolder, globalTemplate = holder, row
	HudScale.attach(holder, { min = 0.7, max = 1.0 })
	return holder, row
end

-- Who else has to stand aside while a global message is up. The row is authored across the top of
-- the screen and the lobby's top-right chrome sits under it -- the Volts pill overlapped the text,
-- which is unreadable rather than merely untidy. Notice does not know or care WHO listens; it says
-- when the row is on screen and each owner decides what that means for its own widget.
--
-- Keyed by listener, not appended: controllers are rebuilt per character, and a rebuilt one must
-- replace its entry rather than stack another onto a module that outlives it.
local globalListeners: { [string]: (boolean) -> () } = {}

local function announceGlobals(on: boolean)
	for _, listener in globalListeners do
		task.spawn(listener, on)
	end
end

-- Is a global announcement on screen right now?
function Notice.globalsUp(): boolean
	return globalsOnScreen
end

function Notice.onGlobals(key: string, listener: (boolean) -> ())
	globalListeners[key] = listener
	task.spawn(listener, globalsOnScreen)
end

local function retireGlobal(card: Frame)
	local idx = table.find(liveGlobals, card)
	if not idx then
		return
	end
	table.remove(liveGlobals, idx)
	UIAnim.fadeTree(card, 1, GLOBAL_OUT, function()
		card:Destroy()
		-- The holder is the authored frame, not one of ours: hidden again once the last message is gone,
		-- or an empty list sits over the top of the screen eating nothing but looking like a bug.
		if #liveGlobals == 0 and globalHolder then
			globalHolder.Visible = false
			-- Only once it has actually FADED, not when it was retired: the toasts sliding up through a
			-- message still on its way out is the jump this whole thing exists to avoid.
			globalsOnScreen = false
			syncToastTop()
			announceGlobals(false)
		end
	end)
end

function Notice.global(text: string, opts: GlobalOpts?)
	local holder, template = resolveGlobals()
	if not (holder and template) then
		return
	end
	local o: GlobalOpts = opts or {}
	while #liveGlobals >= MAX_GLOBALS do
		retireGlobal(liveGlobals[1]) -- oldest first: it is the one that has been read
	end

	local card = template:Clone()
	globalSeq += 1
	card.Name = "Global" .. globalSeq
	-- NEWEST ON TOP. A vertical list grows downward, so the newest message takes the lowest LayoutOrder:
	-- the announcement that just arrived is the one at eye level, and the older ones sink.
	card.LayoutOrder = -globalSeq

	local note = card:FindFirstChild("Notification")
	if note and note:IsA("TextLabel") then
		note.Text = text
	end
	-- Username is a SIBLING of the avatar chip in the authored row, not a child of it: looked up on the
	-- chip it was always nil, so every announcement went out under the placeholder name.
	local sender = o.name
	local named = sender ~= nil and #sender > 0
	local userName = card:FindFirstChild("Username")
	if userName and userName:IsA("TextLabel") then
		userName.Visible = named
		userName.Text = if named then `{sender}:` else ""
	end
	local chip = card:FindFirstChild("Player1")
	if chip and chip:IsA("GuiObject") then
		-- No sender (a system announcement) means no chip: the row's horizontal list re-centres the
		-- message on its own, so there is no hole where a face would have been.
		chip.Visible = o.userId ~= nil
		local image = chip:FindFirstChild("PlayerImage")
		if image and image:IsA("ImageLabel") and o.userId then
			-- rbxthumb, not the headshot-thumbnail URL the art was authored with: that one is the legacy
			-- web endpoint and can come back blank in-game.
			image.Image = `rbxthumb://type=AvatarHeadShot&id={o.userId}&w=150&h=150`
		end
	end

	card.Visible = true
	card.Parent = holder
	holder.Visible = true
	table.insert(liveGlobals, card)
	local wasUp = globalsOnScreen
	globalsOnScreen = true
	syncToastTop() -- make room above the toasts for the row that just appeared
	if not wasUp then
		announceGlobals(true)
	end

	UIAnim.fadeTree(card, 1, 0)
	UIAnim.fadeTree(card, 0, GLOBAL_IN)

	task.delay(o.duration or GLOBAL_TIME, function()
		if card.Parent then
			retireGlobal(card)
		end
	end)
end

-- ── persistent flashing warning (toggle) ─────────────────────────────────────
local warnConn: RBXScriptConnection? = nil
function Notice.setWarning(on: boolean, text: string?, color: Color3?)
	if not resolve() or not warning then
		return
	end
	if on then
		warning.Text = text or "⚠ WRONG WAY"
		warning.TextColor3 = color or Color3.fromRGB(255, 70, 70)
		warning.Visible = true
		if not warnConn then
			local w = warning
			warnConn = RunService.RenderStepped:Connect(function()
				-- 0..0.7 transparency pulse (~2.5 Hz)
				w.TextTransparency = (math.sin(os.clock() * 16) + 1) * 0.35
			end)
		end
	else
		warning.Visible = false
		if warnConn then
			warnConn:Disconnect()
			warnConn = nil
		end
	end
end

-- Eagerly, not just from the lazy resolvers above, for two reasons: the canvases cover the screen from
-- the moment the GUI exists, so waiting for the first toast leaves world panels dead for the whole
-- session on a client that never gets one; and the toast template is authored VISIBLE, so until
-- something hides it the player reads its placeholder line as a real notice.
task.spawn(function()
	local lp = Players.LocalPlayer
	local pg = lp and lp:WaitForChild("PlayerGui", 10)
	local gui = pg and pg:WaitForChild("Notice", 10)
	if not gui then
		return
	end
	passThrough(gui:FindFirstChild("Root"))
	resolveToasts()
end)

return Notice
