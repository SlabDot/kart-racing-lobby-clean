--@title: KeyHint
--[[@description:
	Key caps that press themselves. The PC counterpart of Shared/Pointer: where a click icon can sit on
	the button you press, a keyboard action has no on-screen button to sit on — so this draws the keys
	themselves and mimes using them.

	    KeyHint.show("drift", 7)                                      -- one cap
	    KeyHint.show({ "slow", "throttle" }, 6)                       -- Space + W (the rocket start)
	    KeyHint.show({ "drift", { "steerLeft", "steerRight" } }, 7)   -- Shift + A / D (drifting)
	    KeyHint.hide()

	A nested entry means "any ONE of these" and is joined by "/" instead of "+". That distinction is
	not cosmetic: drifting is Shift **and** (A **or** D), and three caps joined by "+" would tell a
	first-timer to hold A and D at once.

	Returns false when this device has no key for one of those actions, so the caller can fall back —
	and ALWAYS on touch, which has no keys at all. A phone's answer is the on-screen button it already
	draws, and only the caller knows how to point at that.

	    KeyHint.words("TAP to move forward", 5)   -- the sentence, no caps: the touch half of a cue

	`words` is that fallback's other half. The cap is the only part of a cue a phone cannot show; the
	sentence beside it still applies, and dropping it left a touch player with a pulsing pedal and
	nothing saying what it was for.

	On a gamepad a cap wears the pad's OWN button artwork (PadHint), not a letter: "R2" is a DualSense
	trigger and an Xbox pad prints RT on the same button.

	NAMES ACTIONS, NEVER KEYS. The caller says "drift"; the glyph is resolved through Keybinds for the
	player's ACTIVE device and re-resolved live, so rebinding mid-race or picking up a controller
	cannot leave a lie on screen.

	THE SHAPE OF THE ANIMATION IS THE INSTRUCTION, so there are two of them and the caller picks:

	    KeyHint.show(...)    HOLD  — the cap sinks and STAYS down. Drift, the rocket-start burnout:
	                               mechanics that pay out on the release.
	    KeyHint.press(...)   PRESS — the cap taps and comes straight back up. Casting an ability, which
	                               fires on the keystroke and does nothing while held. A press row is
	                               ANSWERED by that keystroke and takes itself down on it, ahead of its
	                               duration: once the ability is cast the row would just be asking again.

	Getting this wrong is not cosmetic: a first-timer copies the animation, so a cap that sits down over
	an ability key teaches them to hold something that will never answer. Every cap in a combo presses on
	the SAME beat, because a combo is held together — staggering them would read as "press these in
	order". A word beside the row (HOLD / PRESS / LET GO) says the same thing in text, because a cap that
	sinks and stays down still reads as a tap to someone glancing at it once.

	AND IT TEACHES THE LET GO. Both mechanics this exists for PAY OUT ON THE RELEASE — the rocket start
	fires when the handbrake drops, the drift turbo when the drift key does — so a third argument names
	the caps that should now be released. Those run the animation backwards: they sit down where the
	finger already is and LIFT, going green as they rise, and they only nag while the key is genuinely
	still held. Let go and the cap settles and goes quiet, so the animation stopping is the
	confirmation. Showing the release on the SAME row as the hold is the point — swapping to a
	different row just reads as the hint changing its mind.

	ONE WRITER, self-drawn. The press is computed in the frame step, not tweened, and nothing is held
	between frames. No authored art, so it works before StarterGui's MatchUI has landed.

	Pure helper: no Init/Start.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Log = require(ReplicatedStorage.Scripts.Log)
local Shared = script.Parent
local InputMode = require(Shared:WaitForChild("InputMode"))
local Keybinds = require(Shared:WaitForChild("Keybinds"))
local PadHint = require(Shared:WaitForChild("PadHint"))
local UIAnim = require(Shared:WaitForChild("UIAnim"))

local KeyHint = {}

local UNBOUND = "—" -- Keybinds' "no bind on this device" marker

-- Clear of the speedo and the ability bar, but still low enough to be peripheral rather than in the
-- middle of the road. At 0.78 it sat down among the HUD chrome and read as part of it.
local ANCHOR = Vector2.new(0.5, 0.62)
local SIZE_FRAC = 0.125
local SIZE_MIN, SIZE_MAX = 64, 140
local GAP_FRAC = 0.34 -- between caps, in cap widths

-- ABOVE the race HUD (which sits just over VfxKit's victim overlays) and well under the modals at 39+.
local DISPLAY_ORDER = 20

-- THE PRESS: down fast, HELD, up, then a rest. The hold is the point — a key that taps teaches a tap.
local DOWN, HELD, UP, REST = 0.10, 0.85, 0.16, 0.55
local CYCLE = DOWN + HELD + UP + REST

-- ...AND THE TAP, for actions that are pressed rather than held. Casting an ability is a press: the
-- cap must go down and come straight back up, because the shape of the animation IS the instruction
-- (see the header) and a cap that sinks and STAYS down is telling a first-timer to hold a key that
-- does nothing while held. Barely any HELD at all, and a longer rest so the taps read as separate
-- presses rather than a stutter.
local TAP_DOWN, TAP_HELD, TAP_UP, TAP_REST = 0.08, 0.04, 0.13, 0.5
local TAP_CYCLE = TAP_DOWN + TAP_HELD + TAP_UP + TAP_REST
local DEPTH = 0.16 -- how far a cap sinks, in cap heights

local SHADOW = Color3.fromRGB(6, 9, 14)
local FACE = Color3.fromRGB(244, 248, 255)
local TEXT = Color3.fromRGB(16, 20, 28)
-- A ring that expands and fades out of each cap on every press. This is the part that catches the eye
-- of someone looking at the road: a driver's peripheral vision reads MOVEMENT long before a shape.
local RING = Color3.fromRGB(120, 255, 190)
local RING_MAX = 2.1
local RING_TIME = 0.55

-- The word BESIDE the row, reading into the keys ("HOLD W"). It used to sit above them, where it ran
-- into whatever the tutorial has on screen over the road. Two states only, and they are the two things
-- a cap can be miming.
local CAPTION_HOLD = "HOLD"
local CAPTION_PRESS = "PRESS"
local CAPTION_RELEASE = "LET GO"
local CAPTION_GAP = 0.2 -- to the left of the caps, in cap widths: near enough to read as one unit
local CAPTION_WIDTH = 1.5
local CAPTION_HEIGHT = 0.42

-- ...and the same label carrying a whole sentence on its own (KeyHint.words). Wider and taller,
-- because there are no caps beside it to be read as one unit with.
local WORDS_WIDTH_FRAC = 0.8 -- of the viewport
local WORDS_HEIGHT = 0.55 -- in cap heights
-- ON A PHONE it goes UP, not where a cap row would sit. 0.62 is mid-screen on a desktop and lands in
-- the driving pad on a handset — over the joystick, the ability rack, the thing the sentence is
-- telling them to press. A phone is also a small screen read at arm's length, so the line gets a
-- backing plate to lift it off the road and a text ceiling so it never eats the middle of the screen.
local WORDS_Y_TOUCH = 0.2
local WORDS_WIDTH_TOUCH = 0.86
local WORDS_TEXT_MAX = 34
local PLATE_PAD = 0.55 -- of the line's height, split across both sides
local PLATE_FADE = 0.35

type Cap = { shell: Frame, face: Frame, label: TextLabel, art: ImageLabel, ripple: Frame, edge: UIStroke }

local gui: ScreenGui? = nil
local row: Frame? = nil
local caption: TextLabel? = nil
local plate: Frame? = nil -- behind a words row only; a caption beside caps needs no backing
local textCap: UITextSizeConstraint? = nil
local caps: { Cap } = {}
local capActions: { string } = {} -- parallel to `caps`: which action each one draws
-- ...and whether that cap is teaching a LET GO rather than a hold. Both mechanics this exists for are
-- hold-then-release — the rocket start fires on dropping the handbrake, the drift mini-turbo on
-- dropping the drift key — and a cap that only ever presses down teaches half of each.
local capRelease: { boolean } = {}
local joiners: { TextLabel } = {}
local signature = "" -- what the row currently shows, so a relabel never rebuilds it
local conn: RBXScriptConnection? = nil
local boundToChanges = false
local shownAt = 0
local hideAt = 0
-- Is the current row teaching a PRESS rather than a hold? Set per show; see KeyHint.press.
local tapMode = false
-- A PRESS row is answered the instant the player presses it, so it takes itself down instead of
-- running out its duration. A cap still miming a press over an ability that has already been cast is
-- asking for it again, and the player presses a second time looking for the acknowledgement.
local dismissOnPress = false
local inputConn: RBXScriptConnection? = nil
-- Is the caption standing alone, with no caps under it? The touch row; see KeyHint.words.
local wordsOnly = false
-- A SECOND step, swapped in once every cap in the current row is genuinely held. This is how a combo
-- is taught one key at a time: the gas on its own, then the gas plus the handbrake once the gas is
-- actually down. Driven off the same live input the caps already mirror, so "they are doing it" and
-- "the hint advances" cannot disagree.
local pending: { actions: any, release: { string }? }? = nil

-- 0 = up, 1 = fully pressed. Flat-topped on purpose: the middle of the cycle is a HELD key — unless
-- the row is teaching a TAP, where the flat top all but disappears and the cap bounces straight back.
local function pressPhase(t: number, tap: boolean): number
	local down, held, up, cycle =
		if tap then TAP_DOWN else DOWN,
		if tap then TAP_HELD else HELD,
		if tap then TAP_UP else UP,
		if tap then TAP_CYCLE else CYCLE
	local c = t % cycle
	if c < down then
		local p = c / down
		return p * p * (3 - 2 * p)
	elseif c < down + held then
		return 1
	elseif c < down + held + up then
		local p = 1 - (c - down - held) / up
		return p * p * (3 - 2 * p)
	end
	return 0
end

local function glyphFor(a: string): string
	return Keybinds.keyLabel(a, InputMode.bindDevice())
end

-- The engine's artwork for this action's PRIMARY pad button, or "" if it has none.
local function padArt(a: string): string
	local first = Keybinds.get(a, "gamepad")[1]
	return if first and first.EnumType == Enum.KeyCode then PadHint.glyphFor(first :: any) else ""
end

-- Is the player ACTUALLY holding this action right now? A cap that keeps miming its own press while
-- the key is genuinely down reads as "that is not the key" — the demo releases under your finger and
-- you let go to try again. Mirroring the real state instead turns the hint into feedback: press it
-- and it stays down, exactly like the key you are holding.
--
-- Keyboard only. IsKeyDown is a keyboard query; a pad's buttons need IsGamepadButtonDown against the
-- active gamepad, and this is the PC pass. A pad player simply keeps the demo, which is still honest.
local function isHeld(a: string): boolean
	if InputMode.bindDevice() ~= "keyboard" then
		return false
	end
	for _, item in Keybinds.get(a, "keyboard") do
		if item.EnumType == Enum.KeyCode and UserInputService:IsKeyDown(item :: any) then
			return true
		end
	end
	return false
end

-- Did this input just fire one of the actions the row is showing? Compared against the binds for the
-- ACTIVE device, so this answers for a keyboard key and a pad button through the same path (IsKeyDown
-- cannot see a pad, which is why the mirroring above is keyboard-only).
local function rowPressedBy(input: InputObject): boolean
	local device = InputMode.bindDevice()
	for _, action in capActions do
		for _, item in Keybinds.get(action, device) do
			if item == input.KeyCode or item == input.UserInputType then
				return true
			end
		end
	end
	return false
end

local function watchForPress()
	if inputConn then
		return
	end
	inputConn = UserInputService.InputBegan:Connect(function(input: InputObject)
		if not dismissOnPress then
			return
		end
		-- Typing "q" in chat is not casting anything.
		if UserInputService:GetFocusedTextBox() then
			return
		end
		if rowPressedBy(input) then
			Log.printf("[KeyHint] %s ANSWERED; taking the row down", signature)
			KeyHint.hide()
		end
	end)
end

local function newCap(parent: Frame, order: number): Cap
	local shell = Instance.new("Frame")
	shell.Name = "Cap" .. order
	shell.AnchorPoint = Vector2.new(0.5, 0.5)
	shell.BackgroundColor3 = SHADOW
	shell.BackgroundTransparency = 0.25
	shell.BorderSizePixel = 0
	shell.Active = false
	shell.LayoutOrder = order
	shell.ZIndex = 200
	shell.Parent = parent
	local shellRound = Instance.new("UICorner")
	shellRound.CornerRadius = UDim.new(0.22, 0)
	shellRound.Parent = shell

	local ring = Instance.new("Frame")
	ring.Name = "Ripple"
	ring.AnchorPoint = Vector2.new(0.5, 0.5)
	ring.Position = UDim2.fromScale(0.5, 0.5)
	ring.BackgroundTransparency = 1
	ring.Active = false
	ring.ZIndex = 199
	ring.Parent = shell
	local ringRound = Instance.new("UICorner")
	ringRound.CornerRadius = UDim.new(1, 0)
	ringRound.Parent = ring
	local edge = Instance.new("UIStroke")
	edge.Color = RING
	edge.Thickness = 3
	edge.Parent = ring

	-- The FACE sinks into the shell; the shell never moves, so the key reads as travelling into its
	-- own housing rather than the whole thing sliding down the screen.
	local top = Instance.new("Frame")
	top.Name = "Face"
	top.AnchorPoint = Vector2.new(0.5, 0.5)
	top.Size = UDim2.fromScale(0.88, 0.82)
	top.BackgroundColor3 = FACE
	top.BorderSizePixel = 0
	top.Active = false
	top.ZIndex = 201
	top.Parent = shell
	local faceRound = Instance.new("UICorner")
	faceRound.CornerRadius = UDim.new(0.2, 0)
	faceRound.Parent = top

	-- The pad's OWN button artwork, when there is a gamepad bind to draw. Text can't do this job on a
	-- controller: "R2" names the trigger on a DualSense and nothing on an Xbox pad, where the same
	-- button is printed RT — and the face buttons are worse, since the letter that IS printed there
	-- differs per brand. The engine ships the right image for the pad actually plugged in, so the cap
	-- shows the button the player is looking at. Same call AbilitySlots' card badges make.
	local art = Instance.new("ImageLabel")
	art.Name = "PadGlyph"
	art.BackgroundTransparency = 1
	art.AnchorPoint = Vector2.new(0.5, 0.5)
	art.Position = UDim2.fromScale(0.5, 0.5)
	art.Size = UDim2.fromScale(0.78, 0.78)
	art.SizeConstraint = Enum.SizeConstraint.RelativeYY -- square off the height, whatever the cap's width
	art.Visible = false
	art.ZIndex = 203
	art.Parent = top

	local text = Instance.new("TextLabel")
	text.Name = "Key"
	text.BackgroundTransparency = 1
	text.AnchorPoint = Vector2.new(0.5, 0.5)
	text.Position = UDim2.fromScale(0.5, 0.5)
	text.Size = UDim2.fromScale(0.82, 0.7)
	text.Font = Enum.Font.GothamBold
	text.TextColor3 = TEXT
	text.TextScaled = true
	text.Text = ""
	text.ZIndex = 202
	text.Parent = top

	return { shell = shell, face = top, label = text, art = art, ripple = ring, edge = edge }
end

local function newJoiner(parent: Frame, order: number, text: string): TextLabel
	local plus = Instance.new("TextLabel")
	plus.Name = "Join" .. order
	plus.BackgroundTransparency = 1
	plus.Text = text
	plus.Font = Enum.Font.GothamBold
	plus.TextColor3 = FACE
	plus.TextScaled = true
	plus.LayoutOrder = order
	plus.Active = false
	plus.ZIndex = 201
	plus.Parent = parent
	return plus
end

local function build()
	local player = Players.LocalPlayer
	local pg = player and player:FindFirstChildOfClass("PlayerGui")
	if not pg then
		return
	end
	local screen = Instance.new("ScreenGui")
	screen.Name = "KeyHint"
	screen.ResetOnSpawn = false -- a respawn mid-cue must not take the instruction with it
	screen.IgnoreGuiInset = true
	screen.DisplayOrder = DISPLAY_ORDER
	screen.Parent = pg

	local strip = Instance.new("Frame")
	strip.Name = "Row"
	strip.AnchorPoint = Vector2.new(0.5, 0.5)
	strip.BackgroundTransparency = 1
	strip.Active = false
	strip.Visible = false
	strip.ZIndex = 200
	strip.Parent = screen
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = strip

	local backing = Instance.new("Frame")
	backing.Name = "WordsPlate"
	backing.AnchorPoint = Vector2.new(0.5, 0.5)
	backing.BackgroundColor3 = SHADOW
	backing.BackgroundTransparency = PLATE_FADE
	backing.BorderSizePixel = 0
	backing.Active = false
	backing.Visible = false
	backing.ZIndex = 198
	backing.Parent = screen
	local plateRound = Instance.new("UICorner")
	plateRound.CornerRadius = UDim.new(0.35, 0)
	plateRound.Parent = backing

	-- A SIBLING of the row, not a child: the row is measured by a UIListLayout, so a label inside it
	-- would be laid out as another cap.
	local word = Instance.new("TextLabel")
	word.Name = "Caption"
	word.AnchorPoint = Vector2.new(1, 0.5) -- its right edge butts up against the first cap
	word.BackgroundTransparency = 1
	word.TextXAlignment = Enum.TextXAlignment.Right
	word.Font = Enum.Font.GothamBold
	word.TextColor3 = FACE
	word.TextScaled = true
	word.Text = CAPTION_HOLD
	word.Active = false
	word.Visible = false
	word.ZIndex = 200
	word.Parent = screen
	local edge = Instance.new("UIStroke")
	edge.Color = SHADOW
	edge.Thickness = 2
	edge.Transparency = 0.35
	edge.Parent = word
	local cap = Instance.new("UITextSizeConstraint")
	cap.MaxTextSize = WORDS_TEXT_MAX
	cap.Parent = word

	gui, row, caption, plate, textCap = screen, strip, word, backing, cap
end

-- GROUPS. A caller passes a flat action ("drift"), or a list, and any ENTRY in that list may itself
-- be a list — which means "any one of these". Drift is the case that needs it: holding the drift key
-- arms nothing until you also steer, and steering is A **or** D, never both.
--
--   { "slow", "throttle" }                      ->  Space + W
--   { "drift", { "steerLeft", "steerRight" } }  ->  Shift + A / D
--
-- Within a group the joiner is "/" (pick one), between groups "+" (hold both). Getting that wrong is
-- not cosmetic: three caps joined by "+" would tell a first-timer to hold A and D at once.
local function toGroups(a: string | { any }): { { string } }
	if type(a) ~= "table" then
		return { { a :: string } }
	end
	local groups: { { string } } = {}
	for _, entry in a :: { any } do
		if type(entry) == "table" then
			local alt: { string } = {}
			for _, id in entry do
				if type(id) == "string" then
					table.insert(alt, id)
				end
			end
			if #alt > 0 then
				table.insert(groups, alt)
			end
		elseif type(entry) == "string" then
			table.insert(groups, { entry })
		end
	end
	return groups
end

-- The release set is part of the signature: swapping a cap from "hold" to "let go" is a DIFFERENT
-- instruction on the same keys, and a row that only compared actions would sit there teaching the
-- hold forever.
local function signatureOf(groups: { { string } }, release: { [string]: boolean }): string
	local parts: { string } = {}
	for _, group in groups do
		local names: { string } = {}
		for _, id in group do
			table.insert(names, if release[id] then id .. "^" else id)
		end
		table.insert(parts, table.concat(names, "/"))
	end
	return table.concat(parts, "+")
end

-- Rebuild the row. Only when the SIGNATURE changes: relabelling on a rebind must not destroy and
-- recreate the caps mid-press.
local function setActions(groups: { { string } }, release: { [string]: boolean })
	local strip = row
	if not strip then
		return
	end
	for _, c in caps do
		c.shell:Destroy()
	end
	for _, j in joiners do
		j:Destroy()
	end
	table.clear(caps)
	table.clear(capActions)
	table.clear(capRelease)
	table.clear(joiners)
	signature = signatureOf(groups, release)
	local order = 0
	for gi, group in groups do
		if gi > 1 then
			order += 1
			table.insert(joiners, newJoiner(strip, order, "+"))
		end
		for ai, id in group do
			if ai > 1 then
				order += 1
				table.insert(joiners, newJoiner(strip, order, "/"))
			end
			order += 1
			table.insert(caps, newCap(strip, order))
			table.insert(capActions, id)
			table.insert(capRelease, release[id] == true)
		end
	end
end

local function relabel()
	if wordsOnly then
		return -- a words row has no glyph to re-resolve, and the touch check below would take it down
	end
	local device = InputMode.bindDevice()
	if device == "touch" or InputMode.isTouchDevice() then
		KeyHint.hide() -- a phone appeared mid-cue; see show() for why a cap is the wrong answer there
		return
	end
	for i, c in caps do
		local a = capActions[i]
		if not a then
			continue
		end
		local glyph = glyphFor(a)
		if glyph == UNBOUND then
			KeyHint.hide() -- they picked up a pad mid-cue and this action has no button there
			return
		end
		-- Artwork wins where the pad has some; the letter stays the fallback so a bind with no image
		-- (and every keyboard key) still reads as a cap with something on it rather than a blank one.
		local image = if device == "gamepad" then padArt(a) else ""
		c.art.Image = image
		c.art.Visible = image ~= ""
		c.label.Text = if image ~= "" then "" else glyph
	end
end

local function viewport(): Vector2
	local camera = workspace.CurrentCamera
	return if camera then camera.ViewportSize else Vector2.new(1280, 720)
end

local function capSide(vp: Vector2): number
	return math.clamp(math.min(vp.X, vp.Y) * SIZE_FRAC, SIZE_MIN, SIZE_MAX)
end

-- The caption on its own, centred where the row would have been — except on a phone, where that spot
-- is the driving pad and the line goes up over the road instead (see WORDS_Y_TOUCH).
local function stepWords()
	local word = caption
	if not (word and word.Visible) then
		return
	end
	if hideAt > 0 and os.clock() >= hideAt then
		KeyHint.hide()
		return
	end
	local vp = viewport()
	local side = capSide(vp)
	local touch = InputMode.isTouchDevice()
	local width = vp.X * (if touch then WORDS_WIDTH_TOUCH else WORDS_WIDTH_FRAC)
	local height = math.max(side * WORDS_HEIGHT, vp.Y * 0.07)
	local centerY = vp.Y * (if touch then WORDS_Y_TOUCH else ANCHOR.Y)
	word.AnchorPoint = Vector2.new(0.5, 0.5)
	word.TextXAlignment = Enum.TextXAlignment.Center
	word.TextWrapped = true
	word.Size = UDim2.fromOffset(width, height)
	word.Position = UDim2.fromOffset(vp.X * ANCHOR.X, centerY)
	if textCap then
		(textCap :: UITextSizeConstraint).MaxTextSize =
			if touch then math.clamp(vp.Y * 0.055, 16, WORDS_TEXT_MAX) else WORDS_TEXT_MAX
	end
	if plate then
		local backing = plate :: Frame
		-- Hugs the line rather than the label: a fixed plate as wide as the label is a bar across the
		-- road, and the sentences here run from two words to six.
		local pad = height * PLATE_PAD
		backing.Size = UDim2.fromOffset(math.min(width + pad, word.TextBounds.X + pad * 2), height + pad)
		backing.Position = UDim2.fromOffset(vp.X * ANCHOR.X, centerY)
		backing.Visible = true
	end
end

local function step()
	if wordsOnly then
		stepWords()
		return
	end
	local strip = row
	if not (strip and strip.Visible) then
		return
	end
	local now = os.clock()
	if hideAt > 0 and now >= hideAt then
		KeyHint.hide()
		return
	end
	local vp = viewport()
	local side = capSide(vp)
	local gap = side * GAP_FRAC
	-- Width has to count the JOINERS as well as the caps: a row sized for caps alone clips its own
	-- last key the moment a "/" appears between two of them.
	local n = #caps
	local joinWidth = side * GAP_FRAC
	local width = n * side + #joiners * joinWidth + math.max(n + #joiners - 1, 0) * gap
	strip.Size = UDim2.fromOffset(width, side)
	-- The caption hangs off the left, so the CAPS are nudged right by half of it: what stays centred on
	-- the anchor is the caption and the keys together, not the keys alone.
	local centerX, centerY = vp.X * ANCHOR.X, vp.Y * ANCHOR.Y
	local shift = side * (CAPTION_WIDTH + CAPTION_GAP) / 2
	strip.Position = UDim2.fromOffset(centerX + shift, centerY)
	if plate then
		(plate :: Frame).Visible = false -- backing belongs to a words row; beside caps it is a slab
	end
	if textCap then
		(textCap :: UITextSizeConstraint).MaxTextSize = math.max(side, WORDS_TEXT_MAX)
	end
	if caption then
		local word = caption :: TextLabel
		word.AnchorPoint = Vector2.new(1, 0.5) -- back from the centred words row, if it drew last
		word.TextXAlignment = Enum.TextXAlignment.Right
		word.TextWrapped = false
		word.Size = UDim2.fromOffset(side * CAPTION_WIDTH, side * CAPTION_HEIGHT)
		word.Position = UDim2.fromOffset(centerX + shift - width / 2 - side * CAPTION_GAP, centerY)
	end
	local layout = strip:FindFirstChildOfClass("UIListLayout")
	if layout then
		layout.Padding = UDim.new(0, gap)
	end

	local elapsed = now - shownAt
	local phase = pressPhase(elapsed, tapMode)
	local into = elapsed % CYCLE
	-- Every cap held? Then the player is doing the current step and has earned the next one.
	if pending and #caps > 0 then
		local all = true
		for i in caps do
			if not isHeld(capActions[i] or "") then
				all = false
				break
			end
		end
		if all then
			local step2 = pending
			pending = nil
			local left = if hideAt > 0 then math.max(hideAt - now, 0.5) else 0
			Log.print("[KeyHint] step 1 held; advancing to step 2")
			KeyHint.show(step2.actions, left, step2.release)
			return -- the row was just rebuilt; this frame's work belongs to the new one
		end
	end
	for i, c in caps do
		local action = capActions[i] or ""
		local held = isHeld(action)
		local releasing = capRelease[i]
		-- HOLD caps: the player's own key wins over the demo — held means DOWN and stays down. Holding
		-- Space while the W cap keeps demoing is exactly the right read: one done, one to go.
		--
		-- RELEASE caps run the opposite way. They sit DOWN (where the player's finger already is) and
		-- LIFT, which is the instruction. And they only nag while the key is actually still held: let
		-- go and the cap settles up and goes quiet, so the animation stopping IS the confirmation.
		-- ...but a TAP cap never pins. Holding an ability key does nothing, so freezing the cap down
		-- while the caption beside it reads PRESS would be the row contradicting itself for as long as
		-- the player leans on the key. It keeps tapping instead, which for an ability is also true:
		-- each cast is another press.
		local capPhase
		if releasing then
			capPhase = if held then 1 - phase else 0
		else
			capPhase = if held and not tapMode then 1 else phase
		end
		-- A release cap goes green as it lifts, so the row says WHICH key at a glance when only one of
		-- two is being let go.
		c.face.BackgroundColor3 = if releasing and held then FACE:Lerp(RING, 1 - capPhase) else FACE
		c.shell.Size = UDim2.fromOffset(side, side)
		c.face.Position = UDim2.fromScale(0.5, 0.5 + capPhase * DEPTH)
		-- One ripple per press, timed off the same cycle, so the ring leaves the cap exactly as it
		-- goes down rather than on a clock of its own. A cap the player is holding does not ripple:
		-- the ripple advertises a press that has not happened yet.
		if held and not releasing then
			c.ripple.Visible = false
		elseif releasing and not held then
			c.ripple.Visible = false -- they let go; nothing left to ask for
		elseif into < RING_TIME then
			local t = into / RING_TIME
			local grow = 1 + (RING_MAX - 1) * t
			c.ripple.Size = UDim2.fromScale(grow, grow)
			c.edge.Transparency = t
			c.edge.Thickness = math.max(1, 3 * (1 - t * 0.6))
			c.ripple.Visible = true
		else
			c.ripple.Visible = false
		end
	end
	for _, j in joiners do
		j.Size = UDim2.fromOffset(side * GAP_FRAC, side * 0.5)
	end
end

-- Show the key(s) for one action, a combo, or a combo with alternatives (see toGroups). Returns false
-- when this device has no key for one of them, so the caller can fall back (a touch player gets a
-- Pointer on the real button instead).
local function showRow(a: string | { any }, seconds: number?, releaseList: { string }?,
	nextStep: { actions: any, release: { string }? }?, tap: boolean?): boolean
	tapMode = tap == true
	wordsOnly = false
	-- Only a PRESS row is answered by a keystroke. A hold row's keystroke is the START of what it is
	-- teaching, and it has its own ending: the release caps, or the next step in `pending`.
	dismissOnPress = tapMode
	local groups = toGroups(a)
	if #groups == 0 then
		return false
	end
	-- TOUCH HAS NO KEYS, so it never gets a key cap. This is not a detail: Keybinds.label answers "⊙"
	-- for any action with a touch control, which is not UNBOUND — so the refusal below let it through
	-- and a phone was shown a KEYBOARD CAP with a dot printed on it, miming the press of a key that is
	-- not on the device. The honest answer on touch is the on-screen button the player actually taps,
	-- which only the caller can point at, so refuse and let it (see TutorialController's touch path).
	--
	-- isTouchDevice, not isTouch: the live mode follows LastInputType, so ONE keypress on a phone flips
	-- it to `keyboard` and the next cue draws a cap. Observed exactly that — lessons 1 and 3 refused
	-- while lesson 2 taught "press E" on a touch device, because the kart was being driven from a
	-- keyboard in between. The hardware cannot change mid-race; what the player last touched can.
	if InputMode.bindDevice() == "touch" or InputMode.isTouchDevice() then
		Log.printf("[KeyHint] %s REFUSED: touch device has no keys to draw", signatureOf(groups, {}))
		return false
	end
	local release: { [string]: boolean } = {}
	for _, id in releaseList or {} do
		release[id] = true
	end
	local sig = signatureOf(groups, release)
	-- Replaces any step queued by an earlier cue: a new instruction cancels the old one's follow-up.
	pending = if nextStep and nextStep.actions then nextStep else nil
	if not gui or not (gui :: ScreenGui).Parent then
		gui, row, caption, plate, textCap = nil, nil, nil, nil, nil
		table.clear(caps)
		table.clear(capActions)
		table.clear(capRelease)
		table.clear(joiners)
		signature = ""
		build()
	end
	local strip = row
	if not strip then
		-- No PlayerGui yet, which is the one way this fails that looks exactly like "nothing happened".
		Log.printf("[KeyHint] %s REFUSED: no PlayerGui to build into", sig)
		return false
	end
	-- Every action has to resolve BEFORE anything is drawn: a combo with one unbound key is not a
	-- lesson this device can teach, and half a row is worse than none.
	local shown: { string } = {}
	for _, group in groups do
		for _, id in group do
			local glyph = glyphFor(id)
			if glyph == UNBOUND then
				Log.printf("[KeyHint] %s REFUSED: %s has no bind on %s", sig, id, InputMode.bindDevice())
				return false
			end
			table.insert(shown, glyph)
		end
	end

	local changed = sig ~= signature
	if changed then
		setActions(groups, release)
	end
	relabel()
	if not boundToChanges then
		boundToChanges = true
		-- Someone who rebinds or picks up a controller mid-cue must not be left reading a key they no
		-- longer have. Bound once, for the session.
		InputMode.changed(relabel)
		Keybinds.onChanged(relabel)
	end
	-- Only when EVERY cap is a let-go: a mixed row (drop the handbrake, keep the gas) is still a hold
	-- overall, and the release cap says which key on its own by going green.
	if caption then
		local word = caption :: TextLabel
		local allRelease = #caps > 0
		for _, releasing in capRelease do
			allRelease = allRelease and releasing
		end
		word.Text = if allRelease then CAPTION_RELEASE elseif tapMode then CAPTION_PRESS else CAPTION_HOLD
	end
	-- Restart the press cycle when the ROW changes too, not just on first show: swapping Space+W for
	-- W alone at GO is a new instruction and should land on a fresh press.
	if changed or not strip.Visible then
		strip.Visible = true
		shownAt = os.clock()
		UIAnim.popIn(strip)
		if caption then
			UIAnim.popIn(caption :: TextLabel)
		end
	end
	Log.printf("[KeyHint] %s SHOWN as %s for %ss", sig, table.concat(shown, " "), tostring(seconds or "inf"))
	hideAt = if seconds and seconds > 0 then os.clock() + seconds else 0
	step()
	if not conn then
		conn = RunService.RenderStepped:Connect(step)
	end
	if dismissOnPress then
		watchForPress()
	end
	return true
end

-- HOLD: the cap sinks and stays down. For the mechanics that pay out on the release.
function KeyHint.show(a: string | { any }, seconds: number?, releaseList: { string }?,
	nextStep: { actions: any, release: { string }? }?): boolean
	return showRow(a, seconds, releaseList, nextStep, false)
end

-- PRESS: the cap taps and comes straight back up, captioned PRESS. For an action that fires on the
-- keystroke and does nothing while held — casting an ability. The distinction is the whole point of
-- drawing a key at all: a first-timer copies the ANIMATION, so a cap that stays down over an ability
-- key is teaching them to hold something that will never respond to being held.
function KeyHint.press(a: string | { any }, seconds: number?): boolean
	return showRow(a, seconds, nil, nil, true)
end

-- WORDS, no caps. What is left of a cue on a device with no key to draw: the caller has already sat a
-- Pointer on the button (that is the "press this"), and this is the line that says what pressing it
-- does. Unlike show/press it does NOT refuse on touch — touch is who it exists for.
function KeyHint.words(text: string, seconds: number?): boolean
	if type(text) ~= "string" or #text == 0 then
		return false
	end
	if not gui or not (gui :: ScreenGui).Parent then
		gui, row, caption, plate, textCap = nil, nil, nil, nil, nil
		table.clear(caps)
		table.clear(capActions)
		table.clear(capRelease)
		table.clear(joiners)
		signature = ""
		build()
	end
	local word = caption
	if not word then
		Log.printf("[KeyHint] words REFUSED: no PlayerGui to build into")
		return false
	end
	wordsOnly = true
	tapMode = false
	dismissOnPress = false
	pending = nil
	if row then
		(row :: Frame).Visible = false
	end
	local fresh = not word.Visible or word.Text ~= text
	word.Text = text
	word.Visible = true
	if fresh then
		shownAt = os.clock()
		UIAnim.popIn(word)
		if plate then
			UIAnim.popIn(plate :: Frame)
		end
	end
	Log.printf("[KeyHint] words SHOWN as %q for %ss", text, tostring(seconds or "inf"))
	hideAt = if seconds and seconds > 0 then os.clock() + seconds else 0
	step()
	if not conn then
		conn = RunService.RenderStepped:Connect(step)
	end
	return true
end

-- The press curve, for a cap this module does not own. The tutorial's authored cue (Tutorial/CueCard)
-- mimes the same press on authored art, and the shape IS the instruction — two copies of these
-- timings would drift apart and teach a hold on one screen and a tap on the other.
function KeyHint.pressPhase(t: number, tap: boolean?): number
	return pressPhase(t, tap == true)
end

function KeyHint.hide()
	hideAt = 0
	pending = nil
	dismissOnPress = false
	wordsOnly = false
	if inputConn then
		inputConn:Disconnect()
		inputConn = nil
	end
	if row then
		(row :: Frame).Visible = false
	end
	if caption then
		(caption :: TextLabel).Visible = false
	end
	if plate then
		(plate :: Frame).Visible = false
	end
	if conn then
		conn:Disconnect()
		conn = nil
	end
end

return KeyHint
