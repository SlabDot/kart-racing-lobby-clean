--@title: Spotlight
--[[@description:
	Dims the whole screen EXCEPT one GuiObject, so a taught button is the only thing left lit.

	    local stop = Spotlight.on(node, { blur = true })

	A HOLE, NOT A LAYER. Four scrim rects are laid around the target's live box rather than one
	full-bleed tint under it. A tint under the target only works while the target is the topmost
	thing on its own screen, and it dims every sibling that draws above it; a hole leaves the real
	button rendering at its real depth, with its own hover art and its own hit area — nothing is
	cloned, nothing is reparented, and a click through the hole reaches the button that was taught.

	Tracked per frame off AbsolutePosition, same as Shared/Pointer and for the same reason: the
	lobby reflows on a phone and a shelf rebuilds its cards under us.

	Menus only. docs/tutorial-design: dimming is catastrophic mid-race.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Blur = require(script.Parent:WaitForChild("Blur"))
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local Spotlight = {}

local INK = Color3.fromRGB(9, 11, 17)
local DIM = 0.45 -- BackgroundTransparency the scrim settles at
local PAD = 10 -- px of clearance between the hole and the target's box; opts.pad overrides
local IN_TIME = 0.22
local OUT_TIME = 0.18
local BLUR_SIZE = 14

-- The ring IS the highlight: the taught button is deliberately not scaled or pulsed (Pointer.attention
-- skips its pulse for a spotlit target), so everything that says "this one" happens here. A UIStroke
-- cannot blur, so the glow is a second, wider, much fainter ring riding outside the first.
local RING_COLOR = Color3.fromRGB(255, 214, 82)
local RING_THICKNESS = 3
local RING_PERIOD = 1.6 -- slow: a breath, not a blink
local RING_ALPHA_MIN, RING_ALPHA_MAX = 0.05, 0.5
local HALO_THICKNESS = 7
local HALO_SPREAD = 7 -- px the halo sits outside the ring
local HALO_ALPHA_MIN, HALO_ALPHA_MAX = 0.62, 0.92

-- One under Pointer's floor: the click icon parks ON the target, so it has to draw over the ring.
local ORDER_FLOOR = 240

local screen: ScreenGui? = nil
local origin: Frame? = nil
local rects: { Frame } = {}
local ring: Frame? = nil
local stroke: UIStroke? = nil
local haloStroke: UIStroke? = nil

local target: GuiObject? = nil
local hostScreen: ScreenGui? = nil
local blurring = false
local pad = PAD
local envelope = 0
local fadingOut = false
local conn: RBXScriptConnection? = nil
local seq = 0

local function build()
	local pg = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return
	end
	local sg = Instance.new("ScreenGui")
	sg.Name = "Spotlight"
	sg.ResetOnSpawn = false
	sg.ScreenInsets = Enum.ScreenInsets.None
	sg.IgnoreGuiInset = true
	sg.Enabled = false
	sg.Parent = pg

	-- AbsolutePosition and Position are different spaces, and how far apart depends on the owning
	-- screen's insets. Measured rather than derived; see the long note in Shared/Pointer.
	local probe = Instance.new("Frame")
	probe.Name = "_Origin"
	probe.BackgroundTransparency = 1
	probe.BorderSizePixel = 0
	probe.Size = UDim2.fromOffset(0, 0)
	probe.Visible = false
	probe.Active = false
	probe.Parent = sg
	origin = probe

	rects = {}
	for _, name in { "Top", "Bottom", "Left", "Right" } do
		local f = Instance.new("Frame")
		f.Name = name
		f.BackgroundColor3 = INK
		f.BackgroundTransparency = 1
		f.BorderSizePixel = 0
		f.Active = false
		f.ZIndex = 1
		f.Parent = sg
		table.insert(rects, f)
	end

	local r = Instance.new("Frame")
	r.Name = "Ring"
	r.BackgroundTransparency = 1
	r.BorderSizePixel = 0
	r.Active = false
	r.ZIndex = 2
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = r
	local line = Instance.new("UIStroke")
	line.Color = RING_COLOR
	line.Thickness = RING_THICKNESS
	line.Transparency = 1
	line.Parent = r

	-- A CHILD of the ring, sized off it, so the halo tracks the hole for free.
	local outer = Instance.new("Frame")
	outer.Name = "Halo"
	outer.AnchorPoint = Vector2.new(0.5, 0.5)
	outer.Position = UDim2.fromScale(0.5, 0.5)
	outer.Size = UDim2.new(1, HALO_SPREAD * 2, 1, HALO_SPREAD * 2)
	outer.BackgroundTransparency = 1
	outer.BorderSizePixel = 0
	outer.Active = false
	outer.ZIndex = 2
	local outerCorner = Instance.new("UICorner")
	outerCorner.CornerRadius = UDim.new(0, 10 + HALO_SPREAD)
	outerCorner.Parent = outer
	local outerLine = Instance.new("UIStroke")
	outerLine.Color = RING_COLOR
	outerLine.Thickness = HALO_THICKNESS
	outerLine.Transparency = 1
	outerLine.Parent = outer
	outer.Parent = r

	r.Parent = sg

	screen, ring, stroke, haloStroke = sg, r, line, outerLine
end

local function setRect(f: Frame, x: number, y: number, w: number, h: number)
	f.Position = UDim2.fromOffset(x, y)
	f.Size = UDim2.fromOffset(math.max(w, 0), math.max(h, 0))
end

local function paint(alpha: number)
	for _, f in rects do
		f.BackgroundTransparency = 1 - alpha * (1 - DIM)
	end
	-- 0 at the bottom of the breath, 1 at the top. Both rings ride the same wave, so the glow swells
	-- with the line rather than crossing it.
	local wave = if UIAnim.isReduced()
		then 0
		else 0.5 - 0.5 * math.cos(os.clock() * (2 * math.pi) / RING_PERIOD)
	local line = stroke
	if line then
		line.Transparency = 1 - alpha * (1 - (RING_ALPHA_MIN + (RING_ALPHA_MAX - RING_ALPHA_MIN) * wave))
	end
	local outer = haloStroke
	if outer then
		outer.Transparency = 1 - alpha * (1 - (HALO_ALPHA_MIN + (HALO_ALPHA_MAX - HALO_ALPHA_MIN) * wave))
	end
end

local function hideAll()
	local sg = screen
	if sg then
		sg.Enabled = false
	end
end

-- THE BLUR FOLLOWS THE SCRIM. Held as its own flag rather than raised once in `on`, because the
-- scrim can blank while the spotlight is still up -- the target's panel closed under a guide step,
-- its ScreenGui switched off by an exclusive context -- and a blurred lobby with nothing lit is
-- just a lobby somebody broke. Worse, that state has no fade-out to end it, so the blur outlived
-- everything: refcounted, so nothing else could clear it either.
local wantBlur = false

local function setBlur(on: boolean)
	if on == blurring then
		return
	end
	blurring = on
	if on then
		Blur.show(BLUR_SIZE, IN_TIME)
	else
		Blur.hide(OUT_TIME)
	end
end

local function step(dt: number)
	local node, sg, r = target, screen, ring
	if not (sg and r) then
		return
	end
	if node and not node.Parent then
		Spotlight.clear() -- the art went away; do not frame a corpse
		return
	end

	if fadingOut then
		envelope = math.max(0, envelope - dt / OUT_TIME)
	else
		envelope = math.min(1, envelope + dt / IN_TIME)
	end
	local shown = envelope * envelope * (3 - 2 * envelope)

	local visible = node ~= nil and node.Visible and (hostScreen == nil or (hostScreen :: ScreenGui).Enabled)
	local view = sg.AbsoluteSize
	if visible and node then
		local pos, size = node.AbsolutePosition, node.AbsoluteSize
		-- The RESTING box: almost everything worth spotlighting is also pulsing, and a hole that
		-- breathes with the tile reads as the scrim being loose rather than the tile being alive.
		local uiScale = node:FindFirstChildOfClass("UIScale")
		local k = if uiScale and uiScale.Scale > 0.01 then uiScale.Scale else 1
		local resting = size / k
		local centre = pos + size * 0.5
		local o = if origin then (origin :: Frame).AbsolutePosition else Vector2.zero
		local x = centre.X - resting.X * 0.5 - pad - o.X
		local y = centre.Y - resting.Y * 0.5 - pad - o.Y
		local w, h = resting.X + pad * 2, resting.Y + pad * 2
		setRect(rects[1], 0, 0, view.X, y)
		setRect(rects[2], 0, y + h, view.X, view.Y - (y + h))
		setRect(rects[3], 0, y, x, h)
		setRect(rects[4], x + w, y, view.X - (x + w), h)
		r.Position = UDim2.fromOffset(x, y)
		r.Size = UDim2.fromOffset(w, h)
	else
		-- Target switched off under us: the scrim goes with it rather than dimming a screen with
		-- nothing lit on it.
		setRect(rects[1], 0, 0, 0, 0)
		setRect(rects[2], 0, 0, 0, 0)
		setRect(rects[3], 0, 0, 0, 0)
		setRect(rects[4], 0, 0, 0, 0)
		r.Size = UDim2.fromOffset(0, 0)
	end
	setBlur(wantBlur and visible and not fadingOut)
	paint(shown)

	if envelope <= 0 and fadingOut then
		hideAll()
		if conn then
			conn:Disconnect()
			conn = nil
		end
	end
end

local function ensureLoop()
	if not conn then
		conn = RunService.RenderStepped:Connect(step)
	end
end

export type Opts = { pad: number?, blur: boolean?, block: boolean? }

-- Light `node` and dim everything else. Returns the ONE stop() that takes it down; calling on()
-- again retargets instead of stacking, so two callers can never leave half a scrim up.
function Spotlight.on(node: GuiObject?, opts: Opts?): () -> ()
	if not node then
		return function() end
	end
	local host = node:FindFirstAncestorWhichIsA("ScreenGui")
	if not host then
		return function() end
	end
	if screen and not screen.Parent then
		screen, origin, ring, stroke, haloStroke, rects = nil, nil, nil, nil, nil, {}
	end
	if not screen then
		build()
	end
	local sg = screen
	if not sg then
		return function() end
	end

	local o = opts or {}
	pad = o.pad or PAD
	for _, f in rects do
		f.Active = o.block == true
	end
	sg.DisplayOrder = math.max(host.DisplayOrder + 1, ORDER_FLOOR)
	sg.Enabled = true
	target, hostScreen, fadingOut = node, host, false
	wantBlur = o.blur ~= false
	setBlur(wantBlur)
	seq += 1
	local mine = seq
	ensureLoop()
	step(0)

	return function()
		if seq == mine then
			Spotlight.clear()
		end
	end
end

function Spotlight.clear()
	if not target then
		return
	end
	seq += 1
	target, hostScreen, fadingOut = nil, nil, true
	wantBlur = false
	setBlur(false)
	ensureLoop() -- the loop is what runs the fade out and switches the screen off at the end of it
end

function Spotlight.isOn(node: GuiObject?): boolean
	return target ~= nil and target == node
end

return Spotlight
