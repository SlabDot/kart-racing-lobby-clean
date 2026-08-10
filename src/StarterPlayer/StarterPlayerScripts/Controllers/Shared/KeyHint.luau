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

	Returns false when this device has no key for one of those actions, so the caller can fall back.

	NAMES ACTIONS, NEVER KEYS. The caller says "drift"; the glyph is resolved through Keybinds for the
	player's ACTIVE device and re-resolved live, so rebinding mid-race or picking up a controller
	cannot leave a lie on screen.

	IT HOLDS, IT DOES NOT TAP. Drift is held; so is the rocket-start burnout. The cap presses, STAYS
	pressed, then releases — the shape of the animation is the instruction, and Pointer's tap is the
	other half of that idea. Every cap in a combo presses on the SAME beat, because a combo is held
	together: staggering them would read as "press these in order".

	AND IT TEACHES THE LET GO. Both mechanics this exists for PAY OUT ON THE RELEASE — the rocket start
	fires when the handbrake drops, the drift turbo when the drift key does — so a third argument names
	the caps that should now be released. Those run the animation backwards: they sit down where the
	finger already is and LIFT, going green as they rise, and they only nag while the key is genuinely
	still held. Let go and the cap settles and goes quiet, so the animation stopping is the
	confirmation. Showing the release on the SAME row as the hold is the point — swapping to a
	different row just reads as the hint changing its mind.

	ONE WRITER, self-drawn. The press is computed in the frame step, not tweened, and nothing is held
	between frames. No authored art, so it works before StarterGui has a TutorialUI.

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
local UIAnim = require(Shared:WaitForChild("UIAnim"))

local KeyHint = {}

local UNBOUND = "—" -- Keybinds' "no bind on this device" marker

-- Clear of the speedo and the ability bar, but still low enough to be peripheral rather than in the
-- middle of the road. At 0.78 it sat down among the HUD chrome and read as part of it.
local ANCHOR = Vector2.new(0.5, 0.68)
local SIZE_FRAC = 0.125
local SIZE_MIN, SIZE_MAX = 64, 140
local GAP_FRAC = 0.34 -- between caps, in cap widths

-- ABOVE the race HUD (which sits just over VfxKit's victim overlays) and well under the modals at 39+.
local DISPLAY_ORDER = 20

-- THE PRESS: down fast, HELD, up, then a rest. The hold is the point — a key that taps teaches a tap.
local DOWN, HELD, UP, REST = 0.10, 0.85, 0.16, 0.55
local CYCLE = DOWN + HELD + UP + REST
local DEPTH = 0.16 -- how far a cap sinks, in cap heights

local SHADOW = Color3.fromRGB(6, 9, 14)
local FACE = Color3.fromRGB(244, 248, 255)
local TEXT = Color3.fromRGB(16, 20, 28)
-- A ring that expands and fades out of each cap on every press. This is the part that catches the eye
-- of someone looking at the road: a driver's peripheral vision reads MOVEMENT long before a shape.
local RING = Color3.fromRGB(120, 255, 190)
local RING_MAX = 2.1
local RING_TIME = 0.55

type Cap = { shell: Frame, face: Frame, label: TextLabel, ripple: Frame, edge: UIStroke }

local gui: ScreenGui? = nil
local row: Frame? = nil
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
-- A SECOND step, swapped in once every cap in the current row is genuinely held. This is how a combo
-- is taught one key at a time: the gas on its own, then the gas plus the handbrake once the gas is
-- actually down. Driven off the same live input the caps already mirror, so "they are doing it" and
-- "the hint advances" cannot disagree.
local pending: { actions: any, release: { string }? }? = nil

-- 0 = up, 1 = fully pressed. Flat-topped on purpose: the middle of the cycle is a HELD key.
local function pressPhase(t: number): number
	local c = t % CYCLE
	if c < DOWN then
		local p = c / DOWN
		return p * p * (3 - 2 * p)
	elseif c < DOWN + HELD then
		return 1
	elseif c < DOWN + HELD + UP then
		local p = 1 - (c - DOWN - HELD) / UP
		return p * p * (3 - 2 * p)
	end
	return 0
end

local function glyphFor(a: string): string
	return Keybinds.keyLabel(a, InputMode.bindDevice())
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

	return { shell = shell, face = top, label = text, ripple = ring, edge = edge }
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

	gui, row = screen, strip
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
		c.label.Text = glyph
	end
end

local function step()
	local strip = row
	if not (strip and strip.Visible) then
		return
	end
	local now = os.clock()
	if hideAt > 0 and now >= hideAt then
		KeyHint.hide()
		return
	end
	local camera = workspace.CurrentCamera
	local vp = if camera then camera.ViewportSize else Vector2.new(1280, 720)
	local side = math.clamp(math.min(vp.X, vp.Y) * SIZE_FRAC, SIZE_MIN, SIZE_MAX)
	local gap = side * GAP_FRAC
	-- Width has to count the JOINERS as well as the caps: a row sized for caps alone clips its own
	-- last key the moment a "/" appears between two of them.
	local n = #caps
	local joinWidth = side * GAP_FRAC
	strip.Size = UDim2.fromOffset(
		n * side + #joiners * joinWidth + math.max(n + #joiners - 1, 0) * gap, side)
	strip.Position = UDim2.fromScale(ANCHOR.X, ANCHOR.Y)
	local layout = strip:FindFirstChildOfClass("UIListLayout")
	if layout then
		layout.Padding = UDim.new(0, gap)
	end

	local elapsed = now - shownAt
	local phase = pressPhase(elapsed)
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
		local capPhase
		if releasing then
			capPhase = if held then 1 - phase else 0
		else
			capPhase = if held then 1 else phase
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
function KeyHint.show(a: string | { any }, seconds: number?, releaseList: { string }?,
	nextStep: { actions: any, release: { string }? }?): boolean
	local groups = toGroups(a)
	if #groups == 0 then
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
		gui, row = nil, nil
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
	-- Restart the press cycle when the ROW changes too, not just on first show: swapping Space+W for
	-- W alone at GO is a new instruction and should land on a fresh press.
	if changed or not strip.Visible then
		strip.Visible = true
		shownAt = os.clock()
		UIAnim.popIn(strip)
	end
	Log.printf("[KeyHint] %s SHOWN as %s for %ss", sig, table.concat(shown, " "), tostring(seconds or "inf"))
	hideAt = if seconds and seconds > 0 then os.clock() + seconds else 0
	step()
	if not conn then
		conn = RunService.RenderStepped:Connect(step)
	end
	return true
end

function KeyHint.hide()
	hideAt = 0
	pending = nil
	if row then
		(row :: Frame).Visible = false
	end
	if conn then
		conn:Disconnect()
		conn = nil
	end
end

return KeyHint
