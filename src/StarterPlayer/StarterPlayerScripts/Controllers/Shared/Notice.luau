--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: Notice
--[[@description:
	ONE reusable on-screen notice system — every transient text overlay routes through it
	instead of each owning a ScreenGui. Drives the authored StarterGui.Notice. Four modes:

	  Notice.ok(title, body?, opts?)       -- green toast: it worked
	  Notice.fail(title, body?, opts?)     -- red toast: it didn't
	  Notice.global(text, opts?)           -- server-wide announcement, on the authored GlobalMessages row
	  Notice.banner(heading, body, dur?)   -- top slide-in card (code-placed; kept for its old callers)
	  Notice.setWarning(on, text?, color?) -- persistent flashing centre warning (wrong way)

	The TOASTS are the everyday one. They clone Notice.ToastTemplates.GreenNoti / .RedNoti into
	Notice.Toasts, a full-screen frame with a UIListLayout — which is what the templates were drawn
	for, so each keeps its authored scale. They STACK rather than replace: two results landing together
	(a gift sent and a gift received) are two separate answers, and coalescing them would swallow one.
	Oldest expires first, and the stack is capped so a burst can't paper the screen. The stack rides at
	the top of the screen and only drops to its authored spacing while a GlobalMessages row is actually
	up there to clear.

	TITLE THEN SUBTITLE, ALWAYS. The title is a two-or-three-word verdict ("Gift sent", "Can't buy",
	"On cooldown"); the sentence that explains it goes in the body. A whole sentence in the title slot
	is a wall of text where the eye expects a label, and it leaves the subtitle line empty underneath —
	which is what "Nobody else is in this server yet" looked like. A refusal code table (REFUSAL[reason])
	is a BODY source, never a title.

	`Notice.flash(text, opts)` is the older single-line call. It has no subtitle at all, so it is only
	for text that IS a title ("LAP 3!"); anything with an explanation wants ok/fail. It is a green toast
	unless given `kind = "bad"` — the colour IS the message, and a caller picking a Color3 by hand is how
	"failed" ended up looking like "done".

	THE BADGE SAYS WHAT THE NEWS IS ABOUT. Pass `icon` (IconConfig, or the item's own art) on any toast
	with a subject: the shop bag for a purchase, the kart for a restock, the bolt for an ability. The
	tick is the default only for a bare confirmation, and a tick on every card is a tick that says
	nothing.

	Lazy-binds the GUI on first use; a missing GUI just no-ops.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local IconConfig = require(ReplicatedStorage.Config.IconConfig)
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

-- ── toasts (green = it worked, red = it didn't) ──────────────────────────────

export type ToastOpts = {
	kind: ("good" | "bad")?,
	body: string?, -- the Description line; omitted collapses to a title-only card
	duration: number?,
	-- The card's own IconHolder.Icon: PICTURE OF THE NEWS. A purchase wears the shop bag, a restocked
	-- shelf wears the kart, a reward wears the thing that landed. Pass one wherever the toast is about
	-- something in particular -- the tick is for "the thing you just ran worked", and a tick on every
	-- card makes it mean nothing. IconConfig holds the shared marks.
	icon: string?,
	-- BACKGROUND NEWS, not an answer. A shelf rotated, a quest finished, a gift arrived — things that
	-- happen TO the player rather than because of something they just pressed. Ambient toasts are
	-- dropped outside the lobby side and training (see `ambientWanted`): mid-race the player is driving,
	-- and a card about the shop is noise on top of the one screen they cannot look away from.
	-- Everything unflagged is an ANSWER ("Can't cast", "On cooldown", "LAP 3!") and always shows —
	-- a refusal with no reason is worse in a race than anywhere else.
	ambient: boolean?,
}

-- What a card wears when the caller had nothing better. The tick still says "done" for a plain
-- confirmation; the red side takes the padlock rather than the authored exclamation mark, which added
-- nothing to a card that is already red. Written every time, so a re-imported template cannot drift
-- back to its own badge.
local DEFAULT_ICON = { good = IconConfig.CHECK, bad = IconConfig.LOCK }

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
local templates: { [string]: Frame } = {}
local liveToasts: { Frame } = {}
local toastSeq = 0

-- The stack hangs off the holder's authored PaddingTop, and that number was drawn to clear the
-- GlobalMessages row overhead — a row that is hidden almost all the time. So the everyday toast sat a
-- seventh of the screen down from the top with nothing above it. The authored value is kept for when a
-- global message IS up (it is what the two were spaced against) and stood down when there is nothing
-- to clear.
--
-- AND IT DOES NOT CLEAR THE TOPBAR. It used to add GetGuiInset().Y, which parked every toast ~70px
-- down a phone screen — a tenth of the display spent avoiding a strip whose MIDDLE is empty. The
-- topbar's buttons live at its far left and right; a toast is centred and about a quarter of the
-- screen wide (x 0.37..0.63), so it passes between them. This ScreenGui is IgnoreGuiInset, so y=0 is
-- genuinely the top of the display and the gap below is the whole offset.
local TOAST_TOP_GAP = 12
local TOAST_SHIFT = TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local toastPadding: UIPadding? = nil
local authoredToastPad: UDim? = nil
local globalsOnScreen = false -- written by the globals section below

local function syncToastTop()
	local pad = toastPadding
	if not pad then
		return
	end
	local want = authoredToastPad
	if not globalsOnScreen then
		want = UDim.new(0, TOAST_TOP_GAP)
	end
	if not want or pad.PaddingTop == want then
		return
	end
	-- Tweened, because a global message arriving or expiring under a live toast would otherwise teleport
	-- the whole stack down the screen mid-read.
	TweenService:Create(pad, TOAST_SHIFT, { PaddingTop = want }):Play()
end

local function resolveToasts(): Frame?
	if toastHolder and toastHolder.Parent then
		return toastHolder
	end
	local lp = Players.LocalPlayer
	local pg = lp and lp:WaitForChild("PlayerGui", 10)
	local gui = pg and pg:WaitForChild("Notice", 10)
	raise(gui) -- toasts can resolve before the banner ever does, so both entry points assert it
	local holder = gui and gui:FindFirstChild("Toasts")
	local tpl = gui and gui:FindFirstChild("ToastTemplates")
	if not (holder and holder:IsA("Frame") and tpl) then
		return nil
	end
	passThrough(holder)
	for kind, name in { good = "GreenNoti", bad = "RedNoti" } do
		local t = tpl:FindFirstChild(name)
		if t and t:IsA("Frame") then
			templates[kind] = t
			t.Visible = false
		else
			warn(`[Notice] ToastTemplates.{name} missing; "{kind}" toasts fall back to the other colour`)
		end
	end
	toastHolder = holder
	-- Captured before anything moves it, so the "a global is up" spacing stays whatever the art says
	-- rather than a number this file invented.
	local pad = holder:FindFirstChildOfClass("UIPadding")
	if pad then
		toastPadding = pad
		authoredToastPad = authoredToastPad or pad.PaddingTop
	end
	syncToastTop()
	-- NO HudScale HERE, and it is worth saying why it was removed rather than left as an oversight.
	-- `holder` is a FULL-BLEED canvas (Size {1,1}, anchored top-left); the cards are positioned inside
	-- it by a UIListLayout. A UIScale scales around its object's anchor, so scaling the canvas dragged
	-- everything in it toward the top-left corner — measured, a toast landed 128px left of centre and
	-- at 70% size on a phone, while a desktop (where the fit clamps to 1.00) showed nothing wrong at
	-- all. That is the whole "it doesn't spawn right on mobile" report. UI.luau's autoGroup refuses to
	-- scale full-bleed frames for this exact reason; a direct attach() just walks around that guard.
	-- Nothing replaces it: the cards carry a Width-dominant UIAspectRatioConstraint, so their footprint
	-- is already a constant fraction of screen width on every device. Adding a viewport fit on top is
	-- the double-scale docs/responsive-ui warns about.
	return holder
end

local function retire(card: Frame)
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

-- One toast. Returns nothing: a caller that needs to take it back wants a different widget.
function Notice.toast(title: string, opts: ToastOpts?)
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
	local template = templates[kind] or templates.good or templates.bad
	if not template then
		return
	end
	syncToastTop() -- no-op unless the topbar or the message row above changed since the last one
	-- Sounded here rather than in ok/fail, so every route to a toast is covered by one call and a
	-- toast that could not render stays silent. Layered: a toast almost always lands on the click that
	-- caused it, and UiSound's own throttle would read it as that click repeating — which is why the
	-- burst gate below has to be Notice's own rather than something UiSound could have answered.
	--
	-- A RED TOAST INTERRUPTS. Inside the window the second cue is normally dropped, but a refusal
	-- landing under a confirmation is the one pairing where the second card is the important one
	-- ("Purchase Complete" then "Not enough Volts" for the next click), so bad beats good once.
	local now = os.clock()
	local interrupts = kind == "bad" and lastSoundKind ~= "bad"
	if now - lastSoundAt >= SOUND_GAP or interrupts then
		lastSoundAt, lastSoundKind = now, kind
		UiSound.play(if kind == "bad" then "Notif Bad" else "Notif Good", TOAST_VOLUME, nil, true)
	end

	-- Retire from the FRONT: the oldest card is the one the player has already read.
	while #liveToasts >= MAX_TOASTS do
		retire(liveToasts[1])
	end

	local card = template:Clone()
	toastSeq += 1
	card.Name = "Toast" .. toastSeq
	card.LayoutOrder = toastSeq -- newest at the bottom of the stack, so nothing jumps as one expires
	local text = card:FindFirstChild("TextHolder")
	local main = text and text:FindFirstChild("MainTxt")
	local desc = text and text:FindFirstChild("Description")
	if main and main:IsA("TextLabel") then
		main.Text = title
	end
	if desc and desc:IsA("TextLabel") then
		-- Emptied rather than hidden for a title-only toast: an empty label draws nothing either way, and
		-- writing Visible on authored art is a layout decision this has no business making.
		desc.Text = o.body or ""
	end
	local iconHolder = card:FindFirstChild("IconHolder")
	local badge = iconHolder and iconHolder:FindFirstChild("Icon")
	if badge and badge:IsA("ImageLabel") then
		badge.Image = o.icon or DEFAULT_ICON[kind] or DEFAULT_ICON.good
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

function Notice.ok(title: string, body: string?, opts: ToastOpts?)
	local o: ToastOpts = if opts then table.clone(opts) else {}
	o.kind, o.body = "good", body or o.body
	Notice.toast(title, o)
end

function Notice.fail(title: string, body: string?, opts: ToastOpts?)
	local o: ToastOpts = if opts then table.clone(opts) else {}
	o.kind, o.body = "bad", body or o.body
	Notice.toast(title, o)
end

-- The original single-line call. `color` is accepted and ignored: the template's colour says whether
-- it worked, and honouring an arbitrary tint on top of that only ever contradicted it.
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
	local chip = card:FindFirstChild("Player1")
	if chip and chip:IsA("GuiObject") then
		-- No sender (a system announcement) means no chip: the row's horizontal list re-centres the
		-- message on its own, so there is no hole where a face would have been.
		chip.Visible = o.userId ~= nil
		local userName = chip:FindFirstChild("Username")
		if userName and userName:IsA("TextLabel") then
			userName.Text = o.name or ""
		end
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
	globalsOnScreen = true
	syncToastTop() -- make room above the toasts for the row that just appeared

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

-- Eagerly, not just from the lazy resolvers above: the canvases cover the screen from the moment the
-- GUI exists, so waiting for the first toast leaves world panels dead for the whole session on a
-- client that never gets one.
task.spawn(function()
	local lp = Players.LocalPlayer
	local pg = lp and lp:WaitForChild("PlayerGui", 10)
	local gui = pg and pg:WaitForChild("Notice", 10)
	if not gui then
		return
	end
	passThrough(gui:FindFirstChild("Root"))
	passThrough(gui:FindFirstChild("Toasts"))
end)

return Notice
