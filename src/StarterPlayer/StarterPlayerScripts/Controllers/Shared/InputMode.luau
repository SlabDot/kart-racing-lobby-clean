--!strict
--@title: InputMode
--[[@description:
	The client's ONE answer to "what is the player holding right now" -- keyboard, gamepad or touch --
	and a changed() signal so every device-dependent screen follows a live swap. Detection sites used to
	be copy-pasted per controller and read once at Start, so plugging in a controller (or picking a phone
	back up) left the HUD, the key badges and the touch pad showing the wrong device for the session.
]]

local GuiService = game:GetService("GuiService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local InputMode = {}

export type Mode = "keyboard" | "gamepad" | "touch"

InputMode.KEYBOARD = "keyboard" :: Mode
InputMode.GAMEPAD = "gamepad" :: Mode
InputMode.TOUCH = "touch" :: Mode

-- Studio testing override: `true` forces the touch layout, `false` forces it off, absent = detect.
local FORCE_ATTR = "MobileHudForce"

-- Input types that say nothing about which device is in the player's hands. Focus/TextInput fire when
-- a textbox takes over, and phones stream Gyro/Accelerometer constantly -- honouring any of them would
-- flip the mode on its own every frame.
local IGNORED: { [Enum.UserInputType]: boolean } = {
	[Enum.UserInputType.Focus] = true,
	[Enum.UserInputType.TextInput] = true,
	[Enum.UserInputType.InputMethod] = true,
	[Enum.UserInputType.Gyro] = true,
	[Enum.UserInputType.Accelerometer] = true,
	[Enum.UserInputType.None] = true,
}

local function isGamepadType(t: Enum.UserInputType): boolean
	return string.sub(t.Name, 1, 7) == "Gamepad"
end

-- What the session STARTS as, before the player has touched anything: LastInputType is unreliable until
-- the first real input, so a console would spend its first seconds showing keyboard keys nobody can press.
local function bootMode(): Mode
	if GuiService:IsTenFootInterface() then
		return InputMode.GAMEPAD
	end
	if UserInputService.GamepadEnabled and not UserInputService.KeyboardEnabled then
		return InputMode.GAMEPAD
	end
	-- `not MouseEnabled` rather than `not KeyboardEnabled`: phones and Studio's emulator both still
	-- report a keyboard, which made the keyboard test never fire.
	if UserInputService.TouchEnabled and not UserInputService.MouseEnabled then
		return InputMode.TOUCH
	end
	return InputMode.KEYBOARD
end

local mode: Mode = bootMode()
local listeners: { (Mode) -> () } = {}

local function forcedTouch(): boolean?
	local force = Workspace:GetAttribute(FORCE_ATTR)
	return if typeof(force) == "boolean" then force else nil
end

local function resolve(last: Enum.UserInputType?): Mode
	local forced = forcedTouch()
	if forced == true then
		return InputMode.TOUCH
	end
	local detected: Mode
	local t = last or UserInputService:GetLastInputType()
	if IGNORED[t] then
		detected = mode -- keep whatever we had; a focus/gyro event is not a device swap
	elseif t == Enum.UserInputType.Touch then
		detected = InputMode.TOUCH
	elseif isGamepadType(t) then
		detected = InputMode.GAMEPAD
	else
		detected = InputMode.KEYBOARD
	end
	-- force=false means "never the touch layout" (PC testing on a touchscreen laptop), not "keyboard":
	-- a pad plugged into that same machine must still read as a gamepad.
	if forced == false and detected == InputMode.TOUCH then
		return InputMode.KEYBOARD
	end
	return detected
end

local function apply(next: Mode)
	if next == mode then
		return
	end
	mode = next
	for _, fn in listeners do
		task.spawn(fn, next)
	end
end

-- PUBLIC -------------------------------------------------------------------

function InputMode.get(): Mode
	return mode
end

function InputMode.isTouch(): boolean
	return mode == InputMode.TOUCH
end

-- Is this HARDWARE a touch device — as opposed to `isTouch()`, which is the mode the player is using
-- *right now*? The two differ, and the difference is a real bug: `mode` follows LastInputType, so one
-- keypress on a phone (or in Studio's emulator, where the keyboard still drives the kart) flips it to
-- `keyboard` and everything gated on isTouch() starts offering keys the device does not have. That is
-- how the tutorial ended up teaching "press E" mid-lesson on mobile.
-- `not MouseEnabled` rather than `not KeyboardEnabled`, for the same reason bootMode uses it: phones
-- and the emulator both report a keyboard. The forced-touch attribute counts too — it exists to say
-- "treat this as a phone".
function InputMode.isTouchDevice(): boolean
	if forcedTouch() == true then
		return true
	end
	return UserInputService.TouchEnabled and not UserInputService.MouseEnabled
end

function InputMode.isGamepad(): boolean
	return mode == InputMode.GAMEPAD
end

-- Is THIS event from a pad? For handlers that must not lose the FIRST press after a device swap.
-- `mode` is driven by LastInputTypeChanged, a SEPARATE event with no ordering guarantee against another
-- script's InputBegan — so a handler asking isGamepad() during the first pad press can still be told
-- about the device the player just put down, and swallow it. Every button in the lobby is like that: you
-- open a panel with the mouse, reach for the pad, and its first press does nothing. The event itself is
-- never ambiguous, so ask it instead.
function InputMode.isGamepadEvent(input: InputObject): boolean
	return isGamepadType(input.UserInputType)
end

function InputMode.isKeyboard(): boolean
	return mode == InputMode.KEYBOARD
end

-- A dedicated console (ten-foot UI), as opposed to a pad plugged into a PC. Both are `gamepad` for
-- input purposes; only layout/safe-area decisions should care about the difference.
function InputMode.isConsole(): boolean
	return GuiService:IsTenFootInterface()
end

-- The KeybindConfig device column whose binds the player can actually press, for key badges and hints.
function InputMode.bindDevice(): string
	return mode
end

function InputMode.changed(fn: (Mode) -> ()): () -> ()
	table.insert(listeners, fn)
	return function()
		local i = table.find(listeners, fn)
		if i then
			table.remove(listeners, i)
		end
	end
end

-- Run `fn` now and on every change; the shape almost every caller wants (paint, then repaint).
function InputMode.bind(fn: (Mode) -> ()): () -> ()
	local disconnect = InputMode.changed(fn)
	fn(mode)
	return disconnect
end

UserInputService.LastInputTypeChanged:Connect(function(last)
	apply(resolve(last))
end)
-- The same swap, read off the press itself. LastInputTypeChanged is not ordered against other scripts'
-- InputBegan handlers, so this makes the mode right as early as it can be for everything that asks
-- during that first press — glyphs included, which is why the badges used to update a press late.
UserInputService.InputBegan:Connect(function(input)
	if not IGNORED[input.UserInputType] then
		apply(resolve(input.UserInputType))
	end
end)
-- A pad connecting is a device swap the player makes with their hands, before any input arrives; a
-- disconnect has to fall back off LastInputType or a console-less PC stays stuck on gamepad glyphs.
UserInputService.GamepadConnected:Connect(function()
	apply(InputMode.GAMEPAD)
end)
UserInputService.GamepadDisconnected:Connect(function()
	if not UserInputService.GamepadEnabled then
		apply(resolve(nil))
	end
end)
for _, prop in { "TouchEnabled", "KeyboardEnabled", "MouseEnabled", "GamepadEnabled" } do
	UserInputService:GetPropertyChangedSignal(prop):Connect(function()
		apply(resolve(nil))
	end)
end
Workspace:GetAttributeChangedSignal(FORCE_ATTR):Connect(function()
	apply(resolve(nil))
end)

return InputMode
