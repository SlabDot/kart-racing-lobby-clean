--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: Notice
--[[@description:
	ONE reusable on-screen notice system — every transient text overlay routes through it
	instead of each owning a ScreenGui. Drives the authored StarterGui.Notice. Four modes:

	  Notice.ok(title, body?, opts?)       -- green toast: it worked
	  Notice.fail(title, body?, opts?)     -- red toast: it didn't
	  Notice.banner(heading, body, dur?)   -- top slide-in card (admin announcements)
	  Notice.setWarning(on, text?, color?) -- persistent flashing centre warning (wrong way)

	The TOASTS are the everyday one. They clone Notice.ToastTemplates.GreenNoti / .RedNoti into
	Notice.Toasts, a full-screen frame with a UIListLayout — which is what the templates were drawn
	for, so each keeps its authored scale. They STACK rather than replace: two results landing together
	(a gift sent and a gift received) are two separate answers, and coalescing them would swallow one.
	Oldest expires first, and the stack is capped so a burst can't paper the screen.

	`Notice.flash(text, opts)` is the older single-line call kept for its ~30 sites; it is a green toast
	unless given `kind = "bad"`. Prefer ok/fail in new code — the colour IS the message, and a caller
	picking a Color3 by hand is how "failed" ended up looking like "done".

	Lazy-binds the GUI on first use; a missing GUI just no-ops.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local HudScale = require(script.Parent:WaitForChild("HudScale"))
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local Notice = {}

local banner: Frame? = nil
local heading: TextLabel? = nil
local body: TextLabel? = nil
local warning: TextLabel? = nil
local bound = false

local BANNER_SHOWN = UDim2.new(0.5, 0, 0, 24)
local BANNER_HIDDEN = UDim2.new(0.5, 0, 0, -90)

-- Resolve the authored GUI once. Returns true if usable.
local function resolve(): boolean
	if bound then
		return banner ~= nil or warning ~= nil
	end
	bound = true
	local lp = Players.LocalPlayer
	local pg = lp and lp:WaitForChild("PlayerGui", 10)
	local gui = pg and pg:WaitForChild("Notice", 10)
	local root = gui and gui:FindFirstChild("Root")
	if not root then
		return false
	end
	banner = root:FindFirstChild("Banner") :: Frame?
	heading = banner and banner:FindFirstChild("Heading") :: TextLabel?
	body = banner and banner:FindFirstChild("Body") :: TextLabel?
	warning = root:FindFirstChild("Warning") :: TextLabel?
	HudScale.attach(root :: GuiObject, { min = 0.7, max = 1.0 })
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
}

local TOAST_TIME = 3
local MAX_TOASTS = 4 -- past this the oldest is retired early; a burst must not paper the screen
local TOAST_IN, TOAST_OUT = 0.18, 0.22

local toastHolder: Frame? = nil
local templates: { [string]: Frame } = {}
local liveToasts: { Frame } = {}
local toastSeq = 0

local function resolveToasts(): Frame?
	if toastHolder and toastHolder.Parent then
		return toastHolder
	end
	local lp = Players.LocalPlayer
	local pg = lp and lp:WaitForChild("PlayerGui", 10)
	local gui = pg and pg:WaitForChild("Notice", 10)
	local holder = gui and gui:FindFirstChild("Toasts")
	local tpl = gui and gui:FindFirstChild("ToastTemplates")
	if not (holder and holder:IsA("Frame") and tpl) then
		return nil
	end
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
	HudScale.attach(holder, { min = 0.7, max = 1.0 })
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

-- One toast. Returns nothing: a caller that needs to take it back wants a different widget.
function Notice.toast(title: string, opts: ToastOpts?)
	local holder = resolveToasts()
	if not holder then
		return
	end
	local o = opts or {}
	local template = templates[o.kind or "good"] or templates.good or templates.bad
	if not template then
		return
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
function Notice.flash(text: string, opts: { color: Color3?, duration: number?, kind: ("good" | "bad")? }?)
	local o = opts or {}
	Notice.toast(text, { kind = o.kind, duration = o.duration })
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

return Notice
