--!strict
--@title: ModalBackdrop
--[[@description:
	The animated art behind a modal panel: the ModalBackgrounds screen holds one full-bleed frame per
	look, all hidden, and MenuManager names the one the open panel wants (see MenuDef.backdrop).

	Same motion as the boot loading backdrop — a slow push-in, a two-axis drift and a tilt on periods
	that share no small factor, so a still image never reads as a freeze and the loop never visibly
	repeats — plus a breathing transparency. This owns those properties outright rather than going
	through UIAnim.fadeTree: that helper captures a node's authored transparency the first time it
	touches it, and a value sampled mid-breath would become the "authored" one for the session. The
	show/hide fade is folded into the same write instead, as an envelope over the live pulse.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local ModalBackdrop = {}

local SCREEN_NAME = "ModalBackgrounds"

-- Overscan first: the art is authored exactly full-screen, so any drift at 1.0 exposes the void behind
-- it. ZOOM_MIN is the floor the no-edge maths has to hold at.
local ZOOM_MIN, ZOOM_MAX, ZOOM_PERIOD = 1.22, 1.4, 26
local DRIFT = 0.06 -- scale units off centre
local TILT = 2 -- degrees
-- Absolute bounds, not a swing around whatever the art was saved at, so re-authoring the image can't
-- push the top of the cycle to invisible.
local FADE_MIN, FADE_MAX, FADE_PERIOD = 0.4, 0.6, 30

-- The exit is deliberately NOT the panel's: cutting the art on UIAnim.EXIT_TIME snapped the world back
-- the instant the panel started shrinking, which reads as the backdrop being ripped away rather than
-- the screen clearing. It waits out the panel's sink, then dissolves — a straight fade, with the drift
-- carrying on underneath it. Nothing else moves on the way out: a scale on top of the fade reads as a
-- second animation, and the one you want to see here is the dissolve.
local IN_TIME = 0.18
local OUT_TIME = 0.4
local OUT_HOLD = 0.06

type Entry = {
	frame: GuiObject,
	art: ImageLabel?,
	artBg: number, -- authored BackgroundTransparency of the art, captured before we ever write it
	envelope: number, -- 0 = gone, 1 = fully on screen (linear; `paint` eases it)
	target: number,
	holdUntil: number, -- exits wait out the panel's own animation before they start
}

local entries: { [string]: Entry } = {}
local conn: RBXScriptConnection? = nil
local t = 0

local function screen(): ScreenGui?
	local pg = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	local s = pg and pg:FindFirstChild(SCREEN_NAME)
	return if s and s:IsA("ScreenGui") then s :: ScreenGui else nil
end

local function entryFor(name: string): Entry?
	local existing = entries[name]
	if existing then
		return if existing.frame.Parent then existing else nil
	end
	local s = screen()
	local frame = s and s:FindFirstChild(name)
	if not (frame and frame:IsA("GuiObject")) then
		return nil
	end
	local art = frame:FindFirstChildWhichIsA("ImageLabel")
	local entry: Entry = {
		frame = frame :: GuiObject,
		art = art,
		artBg = if art then art.BackgroundTransparency else 1,
		envelope = 0,
		target = 0,
		holdUntil = 0,
	}
	entries[name] = entry
	return entry
end

local function wave(period: number): number
	return 0.5 - 0.5 * math.cos(t * (2 * math.pi) / period)
end

-- Smoothstep, so neither edge of the fade starts or stops abruptly — a linear dissolve is most of what
-- made the close read as a cut.
local function ease(x: number): number
	return x * x * (3 - 2 * x)
end

local function paint(entry: Entry)
	local art = entry.art
	if not (art and art.Parent) then
		return
	end
	local shown = ease(math.clamp(entry.envelope, 0, 1))
	-- Reduced motion still gets the art, parked mid-cycle: the point of the setting is that nothing
	-- moves, not that the panel opens over a void.
	local pulse = if UIAnim.isReduced() then (FADE_MIN + FADE_MAX) / 2 else FADE_MIN + (FADE_MAX - FADE_MIN) * wave(FADE_PERIOD)
	art.ImageTransparency = pulse + (1 - pulse) * (1 - shown)
	art.BackgroundTransparency = entry.artBg + (1 - entry.artBg) * (1 - shown)
	if UIAnim.isReduced() then
		art.Size = UDim2.fromScale(ZOOM_MIN, ZOOM_MIN)
		return
	end
	local zoom = ZOOM_MIN + (ZOOM_MAX - ZOOM_MIN) * wave(ZOOM_PERIOD)
	art.Size = UDim2.fromScale(zoom, zoom)
	art.Position = UDim2.fromScale(
		0.5 + math.sin(t / 19 * 2 * math.pi) * DRIFT,
		0.5 + math.sin(t / 23 * 2 * math.pi) * DRIFT
	)
	art.Rotation = math.sin(t / 31 * 2 * math.pi) * TILT
end

local function step(dt: number)
	t += dt
	local anyUp = false
	for name, entry in entries do
		if not entry.frame.Parent then
			entries[name] = nil
			continue
		end
		if entry.target > entry.envelope then
			entry.envelope = math.min(entry.target, entry.envelope + dt / IN_TIME)
		elseif os.clock() >= entry.holdUntil then
			entry.envelope = math.max(entry.target, entry.envelope - dt / OUT_TIME)
		end
		paint(entry)
		if entry.envelope <= 0 and entry.target <= 0 then
			entry.frame.Visible = false
		else
			anyUp = true
		end
	end
	if anyUp then
		return
	end
	-- Nothing left on screen: drop the loop, so an idle lobby isn't paying a RenderStepped connection
	-- to animate art nobody can see.
	--
	-- The SCREEN stays enabled. ModalBackgrounds is shared — it holds one frame per look, and not all
	-- of them are ours: the garage's floor strip lives there too and is raised by its UI.Huds policy,
	-- not by this module. Switching the whole screen off when the last MODAL backdrop faded meant
	-- opening a panel and closing it left the garage with no floor. Every frame in there is already
	-- Visible = false by then, so a still-enabled ScreenGui at DisplayOrder -1000 draws nothing.
	if conn then
		conn:Disconnect()
		conn = nil
	end
end

local function ensureLoop()
	if not conn then
		conn = RunService.RenderStepped:Connect(step)
	end
end

-- Show `name` and retire every other backdrop. Idempotent: calling it for the one already up is a
-- no-op, so a panel swap that keeps the same look never restarts the cycle.
function ModalBackdrop.show(name: string)
	local entry = entryFor(name)
	if not entry then
		warn(`[ModalBackdrop] no {SCREEN_NAME}.{name}; the panel that asked for it opens over the world`)
		ModalBackdrop.hide()
		return
	end
	for other, e in entries do
		local up = other == name
		e.target = if up then 1 else 0
		e.holdUntil = if up then 0 else os.clock() + OUT_HOLD
	end
	local s = screen()
	if s then
		s.Enabled = true
	end
	entry.frame.Visible = true
	paint(entry) -- so its first rendered frame is the fade's start, not wherever it was left
	ensureLoop()
end

function ModalBackdrop.hide()
	for _, entry in entries do
		if entry.target ~= 0 then
			entry.holdUntil = os.clock() + OUT_HOLD
		end
		entry.target = 0
	end
	if next(entries) then
		ensureLoop() -- the loop is what runs the fade out and disables the screen at the end of it
	end
end

return ModalBackdrop
