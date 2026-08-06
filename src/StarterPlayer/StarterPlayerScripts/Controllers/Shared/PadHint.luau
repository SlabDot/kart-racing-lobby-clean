--!strict
--@title: PadHint
--[[@description:
	The controller-button badge that sits on the corner of a button, and optionally the binding behind
	it. Glyphs come from UserInputService:GetImageForKeyCode, so the same call draws ✕○□△ on a
	DualSense and ABXY on an Xbox pad without this knowing which is plugged in. Badges show only in
	gamepad mode and repaint when the pad changes.

		PadHint.attach(node, PadHint.BACK)                     -- badge only (the key is already bound)
		PadHint.bind(node, Enum.KeyCode.ButtonA, fn)          -- badge + press the button with it
]]

local UserInputService = game:GetService("UserInputService")

local InputMode = require(script.Parent:WaitForChild("InputMode"))

local PadHint = {}

-- THE back button, named once so every close badge, every panel and the training bar agree. L1 rather
-- than Circle: in a kart the face cluster is spoken for (Square/Triangle/Cross cast abilities 1-3 and
-- Circle answers the interaction prompt you are stood on), which left "back" sharing a button with
-- whatever else was under your thumb. L1 is free now that drift is R1 alone, and it sits opposite L2 —
-- brake and back are the two things the left hand does.
PadHint.BACK = Enum.KeyCode.ButtonL1

local BADGE_NAME = "_PadHint"

export type Options = {
	scale: number?, -- badge size as a fraction of the node's SMALLER side (default 0.5)
	anchor: Vector2?, -- where on the node the badge centres, in scale (default top-right corner)
	zIndex: number?,
}

local DEFAULT_SCALE = 0.5
local DEFAULT_ANCHOR = Vector2.new(1, 0)

-- A node is pressable only if it and every ancestor up to the ScreenGui are actually on screen. Checking
-- `node.Visible` alone binds a button inside a panel that is closed — the whole panel is hidden by its
-- own root, and the child never stopped being Visible in its own right.
local function onScreen(node: GuiObject): boolean
	if node.AbsoluteSize.X <= 0 or node.AbsoluteSize.Y <= 0 then
		return false
	end
	local cur: Instance? = node
	while cur do
		if cur:IsA("GuiObject") and not (cur :: GuiObject).Visible then
			return false
		end
		if cur:IsA("ScreenGui") then
			return (cur :: ScreenGui).Enabled
		end
		cur = cur.Parent
	end
	return false
end

-- A clipping node cuts a corner badge in half (the hotbar card is a CanvasGroup with ClipsDescendants,
-- so a badge hung there is simply never seen), so climb to the nearest ancestor that will show it.
-- Bounded: a runaway walk must stop at the ScreenGui, not at the DataModel.
local function badgeHost(node: GuiObject): GuiObject
	local host = node
	for _ = 1, 4 do
		if not host.ClipsDescendants then
			break
		end
		local parent = host.Parent
		if not (parent and parent:IsA("GuiObject")) then
			break
		end
		host = parent :: GuiObject
	end
	return host
end

local function glyph(keyCode: Enum.KeyCode): string
	local ok, image = pcall(function()
		return UserInputService:GetImageForKeyCode(keyCode)
	end)
	return if ok and type(image) == "string" then image else ""
end

-- The engine glyph for a pad button, or "" if there is none. Public because a TEXT key badge cannot
-- tell the truth about a controller: Keybinds.PRETTY is Xbox-lettered, so `ButtonX` prints "X" — which
-- on a DualSense names Cross while the bind is actually Square. Anything drawing a pad bind should
-- draw this image instead of a letter.
function PadHint.glyphFor(keyCode: Enum.KeyCode): string
	return glyph(keyCode)
end

-- Returns a disconnect fn. The badge itself is parented to `node`, so destroying the node takes it too.
function PadHint.attach(node: GuiObject, keyCode: Enum.KeyCode, opts: Options?): () -> ()
	local o: Options = opts or {}
	local host = badgeHost(node)
	local existing = host:FindFirstChild(BADGE_NAME)
	if existing then
		existing:Destroy() -- re-attaching (a rebound button) replaces rather than stacks
	end

	local badge = Instance.new("ImageLabel")
	badge.Name = BADGE_NAME
	badge.BackgroundTransparency = 1
	badge.AnchorPoint = Vector2.new(0.5, 0.5)
	local anchor = o.anchor or DEFAULT_ANCHOR
	badge.Position = UDim2.fromScale(anchor.X, anchor.Y)
	-- BOTH axes scale off the host's HEIGHT (RelativeYY), which is what makes the badge square without
	-- an aspect constraint — and a wide CTA button gets the same badge as a square icon rather than one
	-- stretched the width of the button. Do NOT go back to a 0 X-scale plus UIAspectRatioConstraint:
	-- that constraint defaults to DominantAxis.Width, so it drives the height from the zero width and
	-- collapses the badge to nothing.
	local scale = o.scale or DEFAULT_SCALE
	badge.Size = UDim2.fromScale(scale, scale)
	badge.SizeConstraint = Enum.SizeConstraint.RelativeYY
	badge.ZIndex = o.zIndex or (host.ZIndex + 10)
	badge.Visible = false
	badge.Parent = host

	local function refresh()
		local on = InputMode.isGamepad()
		if on then
			local image = glyph(keyCode)
			badge.Image = image
			badge.Visible = image ~= ""
		else
			badge.Visible = false
		end
	end

	local stopMode = InputMode.bind(refresh)
	-- Swapping an Xbox pad for a DualSense mid-session changes the ARTWORK without changing the mode,
	-- so the glyph has to follow the connection as well as the mode.
	local conn = UserInputService.GamepadConnected:Connect(refresh)

	return function()
		stopMode()
		conn:Disconnect()
		if badge.Parent then
			badge:Destroy()
		end
	end
end

-- A key CHIP that swaps between text and a pad glyph, for the "press Q" style badges scattered over
-- the HUD and the world panels. Distinct from attach(): that hangs a badge on the CORNER of a button
-- to advertise a shortcut; this REPLACES the chip's own contents, because on a controller the chip is
-- the wrong key rather than a key with something extra next to it.
--
-- Returns true when the glyph is showing, so the caller knows whether to write its text fallback.
-- The label is blanked rather than hidden: authored strings are shadow twins (Foo[Shadow] + Foo), and
-- hiding one leaves the drop shadow of a key that is no longer drawn.
local GLYPH_NAME = "_PadGlyph"

function PadHint.setKeyGlyph(chip: GuiObject, keyCode: Enum.KeyCode?): boolean
	local image = if keyCode and InputMode.isGamepad() then glyph(keyCode) else ""
	local existing = chip:FindFirstChild(GLYPH_NAME)
	if image == "" then
		if existing then
			(existing :: ImageLabel).Visible = false
		end
		return false
	end
	local img: ImageLabel
	if existing and existing:IsA("ImageLabel") then
		img = existing
	else
		img = Instance.new("ImageLabel")
		img.Name = GLYPH_NAME
		img.BackgroundTransparency = 1
		img.AnchorPoint = Vector2.new(0.5, 0.5)
		img.Position = UDim2.fromScale(0.5, 0.5)
		img.Size = UDim2.fromScale(1, 1)
		img.SizeConstraint = Enum.SizeConstraint.RelativeYY
		img.ZIndex = chip.ZIndex + 5
		img.Parent = chip
	end
	img.Image = image
	img.Visible = true
	return true
end

-- Badge + the press behind it, for a button whose action has no KeybindConfig entry (a panel's own
-- close / equip / tab buttons). Scoped to the node being on screen, so two panels may claim the same
-- pad button as long as they are never up together.
function PadHint.bind(node: GuiObject, keyCode: Enum.KeyCode, activate: () -> (), opts: Options?): () -> ()
	local detach = PadHint.attach(node, keyCode, opts)

	-- NOT gated on gameProcessed: the gamepad virtual cursor is parked over a button whenever it is up,
	-- which marks every press processed and would make these fire only when the pointer is off the UI.
	local conn = UserInputService.InputBegan:Connect(function(input)
		-- Judged on the EVENT, not on the remembered device: `isGamepad()` follows LastInputTypeChanged,
		-- which is not ordered against this handler, so the first press after reaching for the pad was
		-- being answered about the mouse and dropped. See InputMode.isGamepadEvent.
		if input.KeyCode ~= keyCode or not InputMode.isGamepadEvent(input) then
			return
		end
		if not (node.Parent and onScreen(node)) then
			return
		end
		activate()
	end)

	return function()
		detach()
		conn:Disconnect()
	end
end

return PadHint
