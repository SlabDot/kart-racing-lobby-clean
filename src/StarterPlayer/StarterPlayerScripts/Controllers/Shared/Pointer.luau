--@title: Pointer
--[[@description:
	One CLICK ICON that says "press this", parked on a real GuiObject — an ability card mid-race, a
	tile in a picker, a button in a menu. Callers say WHICH node and decide WHEN; everything about
	drawing, placing and animating it lives here.

	    Pointer.point(node, opts?)   point at (or retarget to) a GuiObject
	    Pointer.clear()              take it down
	    Pointer.isOn(node)           is it currently on this node

	opts: { image: string?, color: Color3?, place: "corner"|"top"|"bottom"|"center", halo: boolean? }

	IT SITS ON THE THING, not above it. An arrow floating overhead has to be read and then followed;
	a cursor on the button's corner IS the instruction. `place` moves it for art that has no room in
	the corner — the default is what you want.

	IT OWNS ITS SCREEN. The icon lives in its own ScreenGui, raised one DisplayOrder above whichever
	screen the target is on. It used to parent itself into the target's ScreenGui, which put it inside
	managed containers like ModalUI whose children's visibility the UI module owns centrally — an
	unregistered frame there is swept, so the tile pulsed and the icon never appeared. A screen of our
	own answers to nobody.

	NEVER PLACED, ALWAYS TRACKED. It reads the target's own AbsolutePosition and AbsoluteSize every
	frame and sizes itself from the target, so it follows the art through a phone reflow, a slot
	unlock or a grid rebuild instead of pointing at where the art used to be. That is the whole reason
	docs/tutorial-design permits an overlay like this at all.

	ONE WRITER. The tap is computed in the SAME frame step that does the tracking, rather than by a
	tween. A tween owns the property it animates and captures a home value when it starts, so a tweened
	bob plus per-frame tracking is two things writing one Position — which is exactly how the arrow
	this replaces ended up flying up and down the screen. Nothing here holds state between frames:
	every frame writes the finished value from scratch.

	Pure helper: no Init/Start. One icon exists at a time — point() retargets it, which is what makes
	two callers safe rather than a race.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Log = require(ReplicatedStorage.Scripts.Log)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local Pointer = {}

-- Verified an Image (AssetTypeId 1), not a Decal: a Decal id renders blank here and the failure looks
-- exactly like the icon "not working". See docs — icon ids must be Image.
local DEFAULT_IMAGE = "rbxassetid://80991050637971"

local SIZE = 0.62 -- of the target's SHORTER side, so a wide button doesn't get a giant icon
-- Where the icon's centre sits, in fractions of the target's own box. The default straddles the
-- bottom-right corner: over the button enough to belong to it, clear of the middle where the art is.
local PLACE = {
	corner = Vector2.new(0.84, 0.84),
	top = Vector2.new(0.5, -0.24),
	bottom = Vector2.new(0.5, 1.24),
	center = Vector2.new(0.5, 0.5),
}

-- THE TAP. A press is quick and the release is slower, with a rest between — that shape is what reads
-- as a finger tapping rather than something breathing. A sine would give an even in-out and read as a
-- pulse, which is the animation this is deliberately not.
local TAP_PERIOD = 1.5
local TAP_DOWN = 0.12 -- seconds pressing in
local TAP_UP = 0.30 -- seconds coming back
local TAP_DEPTH = 0.22 -- how far it shrinks at the bottom of the press
local TAP_TRAVEL = 0.12 -- and how far it slides toward the target's centre, in icon widths

local HALO_ON = true
local INK = Color3.fromRGB(8, 12, 18)

local screen: ScreenGui? = nil
local holder: Frame? = nil
local motion: Frame? = nil
local scaler: UIScale? = nil
local icon: ImageLabel? = nil
local spare: TextLabel? = nil
local halo: Frame? = nil

local target: GuiObject? = nil
local place: Vector2 = PLACE.corner
local shownAt = 0
local conn: RBXScriptConnection? = nil

-- 0 at rest, 1 at the bottom of the press. Smoothstepped so the two ends ease rather than snap.
local function tapPhase(t: number): number
	local cycle = t % TAP_PERIOD
	local p: number
	if cycle < TAP_DOWN then
		p = cycle / TAP_DOWN
	elseif cycle < TAP_DOWN + TAP_UP then
		p = 1 - (cycle - TAP_DOWN) / TAP_UP
	else
		return 0
	end
	return p * p * (3 - 2 * p)
end

-- Everything the icon does in a frame: where it sits, how far through its tap it is. Written from
-- scratch each time, so a missed frame or a retarget cannot leave it drifting.
local function step()
	local node, frame, move, scale = target, holder, motion, scaler
	if not (node and frame and move and scale and frame.Visible) then
		return
	end
	if not node.Parent then
		Pointer.clear() -- the art went away (a grid rebuild); do not point at a corpse
		return
	end
	local pos, size = node.AbsolutePosition, node.AbsoluteSize
	if size.X <= 0 or size.Y <= 0 then
		return
	end
	-- THE TARGET IS PROBABLY BREATHING. Almost everything worth pointing at is also being animated —
	-- GridSelector pulses its highlighted tile, AbilitySlots punches its cards — and AbsoluteSize
	-- INCLUDES that UIScale. Sizing off it made the icon swell and shrink in time with the pulse and
	-- crawl around the corner as it went, which reads as the icon being broken rather than the tile
	-- being alive. So the icon takes its size and its offset from the target's RESTING box, and only
	-- its anchor from the live one.
	local uiScale = node:FindFirstChildOfClass("UIScale")
	local k = if uiScale and uiScale.Scale > 0.01 then uiScale.Scale else 1
	local resting = size / k
	-- The rendered CENTRE, which is where the icon hangs off. Under a centre-anchored pulse this is
	-- rock steady; under a corner-anchored one it moves a little, which is honest — the tile really
	-- did move. Using AbsolutePosition directly instead would have inherited the wobble either way.
	local centre = pos + size * 0.5

	-- No inset correction: our own ScreenGui sets IgnoreGuiInset, so its coordinate space IS screen
	-- space and AbsolutePosition can be used as-is. Borrowing the target's screen meant matching
	-- whatever inset setting it happened to have, which is a bug waiting on a device with a topbar.
	local box = math.min(resting.X, resting.Y) * SIZE
	local phase = tapPhase(os.clock() - shownAt)
	-- The press slides toward the target's CENTRE, whichever side the icon is parked on, so it always
	-- reads as pressing INTO the thing rather than drifting off it.
	local toCentre = (Vector2.new(0.5, 0.5) - place)
	local nudge = if toCentre.Magnitude > 1e-4 then toCentre.Unit * (box * TAP_TRAVEL * phase) else Vector2.zero
	-- Offset from the centre in RESTING units, so the parking spot holds still while the tile pulses.
	local offset = (place - Vector2.new(0.5, 0.5)) * resting

	frame.Size = UDim2.fromOffset(box, box)
	frame.Position = UDim2.fromOffset(centre.X + offset.X + nudge.X, centre.Y + offset.Y + nudge.Y)
	scale.Scale = 1 - TAP_DEPTH * phase
end

-- ITS OWN SCREEN, not the target's. Parenting into whatever ScreenGui the target happened to live in
-- put this frame inside managed containers like ModalUI, whose children's visibility the UI module
-- owns centrally — an unregistered frame in there is swept, which is exactly how the pulse showed and
-- the icon did not. A screen of our own answers to nobody, and IgnoreGuiInset makes its coordinate
-- space plain screen space so AbsolutePosition can be used as-is.
local function build()
	local player = Players.LocalPlayer
	local pg = player and player:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return
	end
	local sg = Instance.new("ScreenGui")
	sg.Name = "Pointer"
	sg.ResetOnSpawn = false
	sg.IgnoreGuiInset = true
	sg.Parent = pg

	local frame = Instance.new("Frame")
	frame.Name = "_Pointer"
	frame.BackgroundTransparency = 1
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.Active = false -- never eat a press meant for the button underneath
	frame.ZIndex = 200
	frame.Visible = false
	frame.Parent = sg
	screen = sg

	-- The node the tap SCALES, separate from the holder whose Position step() owns. A UIScale here
	-- cannot move the holder, so the press can never feed back into the placement above.
	local move = Instance.new("Frame")
	move.Name = "Motion"
	move.BackgroundTransparency = 1
	move.AnchorPoint = Vector2.new(0.5, 0.5)
	move.Position = UDim2.fromScale(0.5, 0.5)
	move.Size = UDim2.fromScale(1, 1)
	move.Active = false
	move.ZIndex = 200
	move.Parent = frame
	local uiScale = Instance.new("UIScale")
	uiScale.Parent = move

	-- A soft disc behind the icon so it survives a bright map — the HUD hangs over the track, and pale
	-- art on sand simply vanishes. A SIBLING of the icon, not its child: under ZIndexBehavior.Sibling a
	-- child always draws above its parent whatever its ZIndex says, so as a child this covered the very
	-- art it exists to back.
	local disc = Instance.new("Frame")
	disc.Name = "Halo"
	disc.AnchorPoint = Vector2.new(0.5, 0.5)
	disc.Position = UDim2.fromScale(0.5, 0.5)
	disc.Size = UDim2.fromScale(1.05, 1.05)
	disc.BackgroundColor3 = INK
	disc.BackgroundTransparency = 0.55
	disc.BorderSizePixel = 0
	disc.Active = false
	disc.ZIndex = 200
	disc.Visible = HALO_ON
	local round = Instance.new("UICorner")
	round.CornerRadius = UDim.new(1, 0)
	round.Parent = disc
	disc.Parent = move

	-- NEVER RENDER NOTHING. If the image fails — moderation, a wrong id, an asset the place cannot use
	-- — an ImageLabel draws empty and the hint silently does not exist. A glyph underneath it means the
	-- worst case is a plainer icon rather than no icon, and IsLoaded says which happened.
	local fallback = Instance.new("TextLabel")
	fallback.Name = "Fallback"
	fallback.BackgroundTransparency = 1
	fallback.AnchorPoint = Vector2.new(0.5, 0.5)
	fallback.Position = UDim2.fromScale(0.5, 0.5)
	fallback.Size = UDim2.fromScale(0.8, 0.8)
	fallback.Text = "👆"
	fallback.TextScaled = true
	fallback.Font = Enum.Font.GothamBold
	fallback.TextColor3 = Color3.new(1, 1, 1)
	fallback.Visible = false
	fallback.Active = false
	fallback.ZIndex = 201
	fallback.Parent = move

	local img = Instance.new("ImageLabel")
	img.Name = "Icon"
	img.BackgroundTransparency = 1
	img.AnchorPoint = Vector2.new(0.5, 0.5)
	img.Position = UDim2.fromScale(0.5, 0.5)
	img.Size = UDim2.fromScale(1, 1)
	img.Image = DEFAULT_IMAGE
	-- Fit, not Stretch: the art keeps its own aspect on a target that is not square.
	img.ScaleType = Enum.ScaleType.Fit
	img.Active = false
	img.ZIndex = 201
	img.Parent = move

	holder, motion, scaler, icon, halo, spare = frame, move, uiScale, img, disc, fallback

	-- Give the image a moment to resolve, then say which way it went. Checked once per build, not per
	-- point(), because the answer cannot change for a given id.
	task.delay(2, function()
		if not (img.Parent and fallback.Parent) then
			return
		end
		if img.IsLoaded then
			Log.print("[Pointer] click icon loaded")
		else
			img.Visible = false
			fallback.Visible = true
			Log.printf("[Pointer] click icon %s FAILED to load — drawing the fallback glyph instead. "
				.. "A group-owned image cannot be used by a place that group does not own.", img.Image)
		end
	end)
end

-- Above the thing it names, and above the furniture around it. `host + 1` alone was not enough: the
-- ability picker is ModalUI at 41, but MenuManager puts a screen at 45 over the top of it, so an icon
-- at 42 sits UNDER that and is invisible while the panel it points at is not. The floor clears every
-- menu layer in the game (settings is the highest at 200) and still leaves the debug and boot-failure
-- screens above, which is where they belong.
local ORDER_FLOOR = 250

local function raiseAbove(host: ScreenGui)
	local sg = screen
	if sg then
		sg.DisplayOrder = math.max(host.DisplayOrder + 1, ORDER_FLOOR)
	end
end

export type Opts = { image: string?, color: Color3?, place: string?, halo: boolean? }

-- ATTENTION = the pulse AND the icon, from one call. They were two calls in two modules with their own
-- hand-tuned constants (1.06/0.9 in the picker, 1.18/0.8 on the race bar), which is why the same
-- instruction read as two different UIs depending on where you met it.
--
-- The amplitude is DERIVED, not picked: a constant pixel travel means a thumb-sized ability card moves
-- further in scale than a big picker tile and the two look like the same motion. That was the real
-- reason the numbers differed — the old ones were each right for their own node and wrong together.
local PULSE_TRAVEL = 14 -- px of edge movement to aim for
local PULSE_MIN, PULSE_MAX = 1.06, 1.18
local PULSE_PERIOD = 0.85

local function pulseScaleFor(node: GuiObject): number
	local h = node.AbsoluteSize.Y
	if h <= 0 then
		return PULSE_MIN
	end
	return math.clamp(1 + PULSE_TRAVEL / h, PULSE_MIN, PULSE_MAX)
end

-- Point at `target` and pulse it. `opts.pulse` names the nodes to pulse when they are not the target
-- itself — the race bar points at the card FRAME (a UIListLayout measures it, so scaling it reflows
-- the row) but pulses the card's sibling art layers instead.
--
-- Returns one stop() that takes the whole thing down, so a caller can never leave half of it running.
function Pointer.attention(target: GuiObject?, opts: ({ pulse: { GuiObject }?, place: string? })?): () -> ()
	if not target then
		Pointer.clear()
		return function() end
	end
	local o = opts or {}
	local nodes = o.pulse or { target }
	local scaleTo = pulseScaleFor(nodes[1] or target)
	local stops: { () -> () } = {}
	for _, node in nodes do
		table.insert(stops, UIAnim.pulse(node, scaleTo, PULSE_PERIOD))
	end
	Pointer.point(target, { place = o.place })
	local stopped = false
	return function()
		if stopped then
			return
		end
		stopped = true
		for _, stop in stops do
			stop()
		end
		Pointer.clear()
	end
end

-- Point at `node`, or retarget an icon already up. Safe to call every frame with the same node.
function Pointer.point(node: GuiObject?, opts: Opts?)
	if not node then
		Pointer.clear()
		return
	end
	local host = node:FindFirstAncestorWhichIsA("ScreenGui")
	if not host then
		-- The caller's art is not under a ScreenGui yet. Logged because from the outside this is
		-- indistinguishable from the icon simply not being asked for.
		Log.printf("[Pointer] REFUSED %s: no ScreenGui ancestor", node:GetFullName())
		return
	end
	if screen and not screen.Parent then
		screen, holder, motion, scaler, icon, halo = nil, nil, nil, nil, nil, nil -- PlayerGui reset
	end
	if not holder then
		build()
	end
	local frame = holder
	if not frame then
		Log.print("[Pointer] REFUSED: no PlayerGui to build into")
		return
	end
	raiseAbove(host)
	local o = opts or {}
	place = PLACE[o.place or "corner"] or PLACE.corner
	if icon then
		local wanted = o.image or DEFAULT_IMAGE
		if icon.Image ~= wanted then
			-- A new id gets a fresh verdict: the old one's failure says nothing about this one.
			icon.Image = wanted
			icon.Visible = true
			if spare then
				spare.Visible = false
			end
		end
		-- ImageColor3 MULTIPLIES, so the default has to be white or authored art comes out tinted.
		icon.ImageColor3 = o.color or Color3.new(1, 1, 1)
	end
	if halo then
		halo.Visible = if o.halo ~= nil then o.halo else HALO_ON
	end
	local retarget = target ~= node or not frame.Visible
	target = node
	if retarget then
		shownAt = os.clock() -- start the tap on the new subject rather than mid-press
		frame.Visible = true
	end
	step() -- placed before its first frame, so it never appears at the origin
	if retarget then
		-- Position and size AFTER the first step, so this reports where it actually landed rather than
		-- where it was asked to go: an icon at 0,0 or sized 0 is the failure this line is here to name.
		Log.printf("[Pointer] ON %s | over=%s(%d) order=%d pos=%s size=%s", node.Name, host.Name,
			host.DisplayOrder, (screen :: ScreenGui).DisplayOrder,
			tostring(frame.AbsolutePosition), tostring(frame.AbsoluteSize))
	end
	if not conn then
		conn = RunService.RenderStepped:Connect(step)
	end
end

function Pointer.clear()
	if target then
		Log.printf("[Pointer] cleared (was on %s)", (target :: GuiObject).Name)
	end
	target = nil
	if holder then
		holder.Visible = false
	end
	if conn then
		conn:Disconnect()
		conn = nil
	end
end

-- Is the icon currently on this node? Lets a caller re-point without restarting the tap.
function Pointer.isOn(node: GuiObject?): boolean
	return target ~= nil and target == node
end

return Pointer
