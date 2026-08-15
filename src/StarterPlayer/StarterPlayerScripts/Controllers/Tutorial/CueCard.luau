--@title: CueCard
--[[@description:
	The tutorial's authored key prompt: StarterGui.TutorialUI.Cue, a key cap reading into a few words
	("[Q] to move forward"). One key only — a combo goes to Shared/KeyHint, which is the only channel
	that can draw two keys held together.

	TWO CAPS, ONE ENABLED. `Cap` is square and `Long` is wide, so SHIFT gets a shift-shaped key instead
	of a letter's box with a word crammed into it. The glyph picks which; the other is hidden.

	KEYBOARD ONLY, and it refuses otherwise so the caller can fall back: a pad needs the engine's own
	button artwork (KeyHint draws it) and touch has no key at all — the honest prompt there is a click
	icon on the on-screen control.

	The cap MIMES the press and mirrors the real one: hold the key and it stays down instead of
	demoing under the player's finger. The shape of that animation is the instruction, so it is
	KeyHint's own curve rather than a second copy of the timings.

	Pure helper: no Init/Start.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local InputMode = Import("InputMode")
local Keybinds = Import("Keybinds")
local KeyHint = Import("KeyHint")
local UIAnim = Import("UIAnim")
local Log = Import("Scripts/Log")

local CueCard = {}

local GUI_NAME = "TutorialUI"
local UNBOUND = "—"
-- How far the cap travels on a press, in cap heights.
local DEPTH = 0.09

local player = Players.LocalPlayer

local bound = false
local cue: Frame? = nil
local caption: TextLabel? = nil
-- `parts` is every piece that travels on the press: the outline, the face and the letter together.
-- The whole cap moves, because Outer sits exactly on Main's edge — sinking the face alone left the
-- outline behind, drawn around the hole where the key used to be.
type Cap = { root: Frame, key: TextLabel, parts: { { node: GuiObject, home: UDim2 } } }
local caps: { [string]: Cap } = {}

local live: Cap? = nil
local liveAction: string? = nil
local tapMode = false
local shownAt, hideAt = 0, 0
local conn: RBXScriptConnection? = nil

local function readCap(name: string): Cap?
	local frame = cue and (cue :: Frame):FindFirstChild(name)
	if not (frame and frame:IsA("Frame")) then
		return nil
	end
	local key = frame:FindFirstChild("Key", true)
	if not (key and key:IsA("TextLabel")) then
		return nil
	end
	local parts = {}
	for _, node in frame:GetChildren() do
		-- Direct children only: anything inside Main rides along with it, and moving both would double
		-- the travel.
		if node:IsA("GuiObject") then
			table.insert(parts, { node = node, home = node.Position })
		end
	end
	return if #parts > 0 then { root = frame, key = key, parts = parts } else nil
end

local function resolve(): boolean
	if bound then
		return cue ~= nil
	end
	bound = true
	local pg = player:FindFirstChildOfClass("PlayerGui")
	local gui = pg and pg:FindFirstChild(GUI_NAME)
	local frame = gui and gui:FindFirstChild("Cue")
	if not (frame and frame:IsA("Frame")) then
		return false
	end
	cue = frame :: Frame
	caption = frame:FindFirstChild("Text", true) :: TextLabel?
	caps.Cap = readCap("Cap")
	caps.Long = readCap("Long")
	for _, cap in caps do
		cap.root.Visible = false
	end
	frame.Visible = false
	return next(caps) ~= nil
end

-- A letter gets the square cap; anything wider (SHIFT, SPACE, ENTER) gets the long one. Falls back to
-- whichever twin the art actually ships, so half a panel still draws something rather than nothing.
local function capFor(glyph: string): Cap?
	local wide = (utf8.len(glyph) or #glyph) > 1
	local first = if wide then caps.Long else caps.Cap
	return first or caps.Long or caps.Cap
end

local function step()
	local cap = live
	if not cap then
		return
	end
	local now = os.clock()
	if hideAt > 0 and now >= hideAt then
		CueCard.hide()
		return
	end
	-- The player's own key wins over the demo: held means DOWN and stays down, so pressing it reads as
	-- an answer rather than the hint carrying on regardless. A TAP cap never pins — holding an ability
	-- key does nothing, and a cap frozen down over one teaches a hold that will never pay out.
	local held = liveAction ~= nil and Keybinds.isDown(liveAction :: string)
	local phase = if held and not tapMode then 1 else KeyHint.pressPhase(now - shownAt, tapMode)
	local sink = UDim2.fromScale(0, DEPTH * phase)
	for _, part in cap.parts do
		part.node.Position = part.home + sink
	end
end

-- The glyph this player's ACTIVE device shows, or "" when there is nothing to press.
local function glyphFor(action: string): string
	local label = Keybinds.keyLabel(action, InputMode.bindDevice())
	return if label == UNBOUND then "" else label
end

-- Show one key with its words. Returns false when this device or this art cannot draw it, so the
-- caller falls back to KeyHint (a pad's own artwork) or a Pointer on the touch control.
function CueCard.show(action: string, opts: { text: string?, seconds: number?, tap: boolean? }?): boolean
	local o = opts or {}
	-- isTouchDevice as well as the live mode: one keypress on a phone flips InputMode to `keyboard`,
	-- and the next cue would print a keyboard cap on a device that has no keyboard.
	if InputMode.bindDevice() ~= "keyboard" or InputMode.isTouchDevice() then
		return false
	end
	if not resolve() then
		return false
	end
	local glyph = glyphFor(action)
	if #glyph == 0 then
		return false
	end
	local cap = capFor(glyph)
	if not cap then
		return false
	end
	local frame = cue :: Frame

	local swapped = live ~= cap
	if live and swapped then
		(live :: Cap).root.Visible = false
	end
	live = cap
	liveAction = action
	tapMode = o.tap == true
	cap.key.Text = glyph
	cap.root.Visible = true
	if caption then
		local words = o.text or ""
		local label = caption :: TextLabel
		label.Text = words
		label.Visible = #words > 0
	end

	local fresh = swapped or not frame.Visible
	if fresh then
		frame.Visible = true
		shownAt = os.clock()
		UIAnim.popIn(frame)
	end
	hideAt = if o.seconds and o.seconds > 0 then os.clock() + o.seconds else 0
	step()
	if not conn then
		conn = RunService.RenderStepped:Connect(step)
	end
	Log.printf("[CueCard] %s as %s%s for %ss", action, glyph,
		if tapMode then " (press)" else " (hold)", tostring(o.seconds or "inf"))
	return true
end

function CueCard.hide()
	hideAt = 0
	if live then
		local cap = live :: Cap
		for _, part in cap.parts do
			part.node.Position = part.home
		end
		cap.root.Visible = false
	end
	live, liveAction = nil, nil
	if cue then
		(cue :: Frame).Visible = false
	end
	if conn then
		conn:Disconnect()
		conn = nil
	end
end

return CueCard
