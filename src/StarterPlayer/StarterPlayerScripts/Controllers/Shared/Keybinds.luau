--!strict
--@title: Keybinds
--[[@description:
	Client keybind store + resolver for the KeybindConfig drive actions. Overrides persist as
	LocalPlayer attributes (Keybind_<action>_<device>, a comma-joined list of EnumItem names) like
	the rest of the settings prefs; InputGather asks isDown()/matches() instead of naming keys.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local KeybindConfig = require(ReplicatedStorage.Config.KeybindConfig)
local InputMode = require(script.Parent:WaitForChild("InputMode"))

local Keybinds = {}

local player = Players.LocalPlayer

local ATTR_PREFIX = "Keybind_"
local UNBOUND = "—"

-- Published so the settings panel can persist these alongside its own prefs: both live as player
-- attributes, and one prefix test there covers both (SettingsController.isPrefAttr).
Keybinds.ATTR_PREFIX = ATTR_PREFIX

-- Gamepad buttons are KeyCodes but IsKeyDown never reports them, so hold state is tracked here.
local heldGamepad: { [Enum.KeyCode]: boolean } = {}
local listeners: { () -> () } = {}

-- The left/right twins of a modifier read as ONE key to a player, so both sides print the same word.
-- Spelt out rather than drawn (⇧): the glyph is a guess at chip size, and the side marker it used to
-- carry (⇧ᴿ) named a distinction nobody makes.
local PRETTY: { [string]: string } = {
	Left = "←", Right = "→", Up = "↑", Down = "↓",
	Space = "SPACE",
	LeftShift = "SHIFT", RightShift = "SHIFT",
	LeftControl = "CTRL", RightControl = "CTRL",
	LeftAlt = "ALT", RightAlt = "ALT",
	MouseButton1 = "LMB", MouseButton2 = "RMB", MouseButton3 = "MMB",
	ButtonA = "A", ButtonB = "B", ButtonX = "X", ButtonY = "Y",
	ButtonL1 = "L1", ButtonL2 = "L2", ButtonL3 = "L3",
	ButtonR1 = "R1", ButtonR2 = "R2", ButtonR3 = "R3",
	DPadLeft = "D←", DPadRight = "D→", DPadUp = "D↑", DPadDown = "D↓",
}

-- What the pad PRINTS on its face buttons. PRETTY is Xbox-lettered for the Settings > Controls grid,
-- where the column header says which device you are reading; a prompt in the world has no such header,
-- and "B" there names the wrong button on the DualSense half of the playerbase.
local PAD_SHAPES: { [Enum.KeyCode]: string } = {
	[Enum.KeyCode.ButtonA] = "✕",
	[Enum.KeyCode.ButtonB] = "○",
	[Enum.KeyCode.ButtonX] = "□",
	[Enum.KeyCode.ButtonY] = "△",
}

-- One key, drawn the way a player would name it, whatever device it belongs to. For the hardcoded
-- prompts (M / T / ○ / D←) that have no KeybindConfig action to look up.
function Keybinds.buttonLabel(keyCode: Enum.KeyCode): string
	return PAD_SHAPES[keyCode] or PRETTY[keyCode.Name] or keyCode.Name
end

-- The devices a bind can actually be stored for, precomputed: isDown() walks this every snapshot.
local BINDABLE: { string } = {}
for _, d in KeybindConfig.Devices do
	if not KeybindConfig.FixedDevices[d.id] then
		table.insert(BINDABLE, d.id)
	end
end

-- attrKey -> resolved binds. snapshot() polls ~6 actions x 3 devices a frame, and resolving means
-- an attribute read plus a string split, so the answer is cached until an attribute actually moves.
local cache: { [string]: { EnumItem } } = {}
-- Declared alongside `cache` because the invalidation below closes over both.
local flatBinds: { [string]: { EnumItem } } = {}

local function attrKey(action: string, device: string): string
	return `{ATTR_PREFIX}{action}_{device}`
end

-- keyboard/gamepad binds are KeyCodes; mouse binds are one of three UserInputTypes. Names are
-- matched against the enum rather than indexed into it: indexing with an unknown name THROWS, and a
-- stale attribute from a renamed action would then take the whole client boot down.
local MOUSE_ITEMS: { EnumItem } = { Enum.UserInputType.MouseButton1, Enum.UserInputType.MouseButton2, Enum.UserInputType.MouseButton3 }

local function decode(device: string, name: string): EnumItem?
	local items: { EnumItem } = if device == "mouse" then MOUSE_ITEMS else Enum.KeyCode:GetEnumItems()
	for _, item in items do
		if item.Name == name then
			return item
		end
	end
	return nil
end

-- Copied, not handed out by reference: get() caches whatever this returns, and a caller mutating
-- that table would be editing KeybindConfig's defaults for the rest of the session.
local function defaultsFor(action: string, device: string): { EnumItem }
	local a = KeybindConfig.byId(action)
	local list = a and (a :: any)[device]
	return if type(list) == "table" then table.clone(list) else {}
end

local function fire()
	for _, fn in listeners do
		task.spawn(fn)
	end
end

-- PUBLIC -------------------------------------------------------------------

-- The binds in effect for one cell: the stored override if there is one, else the config default.
-- A stored empty string is a real "unbound", distinct from "never touched" (no attribute).
function Keybinds.get(action: string, device: string): { EnumItem }
	local key = attrKey(action, device)
	local hit = cache[key]
	if hit then
		return hit
	end
	local out: { EnumItem }
	local stored = player:GetAttribute(key)
	if type(stored) ~= "string" then
		out = defaultsFor(action, device)
	else
		out = {}
		for name in string.gmatch(stored, "[^,]+") do
			local item = decode(device, name)
			if item then
				table.insert(out, item)
			end
		end
	end
	cache[key] = out
	return out
end

local function write(action: string, device: string, items: { EnumItem })
	local names: { string } = {}
	for _, i in items do
		table.insert(names, i.Name)
	end
	player:SetAttribute(attrKey(action, device), table.concat(names, ","))
end

-- Take `items` away from every OTHER action on this device, so a key can never fire two things.
-- The loser keeps its remaining binds and only reads "unbound" if that was its last one; either way
-- the change is written, so the Controls tab repaints it and the player sees what they took.
local function evict(keep: string, device: string, items: { EnumItem })
	for _, other in KeybindConfig.Actions do
		if other.id == keep then
			continue
		end
		local current = Keybinds.get(other.id, device)
		local kept: { EnumItem } = {}
		for _, held in current do
			if not table.find(items, held) then
				table.insert(kept, held)
			end
		end
		if #kept ~= #current then
			write(other.id, device, kept)
		end
	end
end

function Keybinds.set(action: string, device: string, items: { EnumItem })
	if KeybindConfig.FixedDevices[device] then
		return
	end
	evict(action, device, items)
	write(action, device, items)
end

function Keybinds.reset(action: string, device: string)
	player:SetAttribute(attrKey(action, device), nil)
end

function Keybinds.resetAll()
	for _, a in KeybindConfig.Actions do
		for _, d in KeybindConfig.Devices do
			player:SetAttribute(attrKey(a.id, d.id), nil)
		end
	end
end

-- One invalidation point for every write path (including a rejoin restoring saved attributes),
-- so set/reset never have to remember to clear the cache or notify.
player.AttributeChanged:Connect(function(name: string)
	if string.sub(name, 1, #ATTR_PREFIX) == ATTR_PREFIX then
		table.clear(cache)
		table.clear(flatBinds)
		fire()
	end
end)

function Keybinds.label(action: string, device: string): string
	if device == "touch" then
		local a = KeybindConfig.byId(action)
		return if a and a.touch then "⊙" else UNBOUND
	end
	local parts: { string } = {}
	for _, item in Keybinds.get(action, device) do
		table.insert(parts, PRETTY[item.Name] or item.Name)
	end
	return if #parts == 0 then UNBOUND else table.concat(parts, "/")
end

-- The PRIMARY bind, for a chip with room for one key: drift is LeftShift OR RightShift, and label()'s
-- "SHIFT/SHIFT" reads as a chord you have to press both of. This is what every surface uses, the
-- Controls tab included -- label() survives for the touch answer it falls back to.
function Keybinds.keyLabel(action: string, device: string): string
	local first = Keybinds.get(action, device)[1]
	return if first then (PRETTY[first.Name] or first.Name) else Keybinds.label(action, device)
end

-- The ability HUD/pickers show a single short key badge, so this is the primary bind only (not the
-- "/"-joined list) and falls back to the slot number when the player has unbound it. Follows the
-- ACTIVE device: a controller reading "Q / E / R" over its ability cards is naming keys it hasn't got.
function Keybinds.slotLabel(slot: number): string
	-- EMPTY ON TOUCH. There is no key to name — the card itself is the button — and the fallbacks below
	-- both lie on a phone: the keyboard column reads "Q / E / R" for keys that are not on the device,
	-- and the slot number names nothing the player can press. The in-race cards already hide their
	-- badge on touch (AbilitySlots.paintKeybind); this is the same answer for every other surface.
	-- isTouchDevice, not isTouch: the live mode follows the last input, so one keypress on a phone would
	-- put "Q / E / R" back on cards that have no such keys. The hardware is the honest test.
	if InputMode.isTouch() or InputMode.isTouchDevice() then
		return ""
	end
	local device = if InputMode.isGamepad() then "gamepad" else "keyboard"
	local first = Keybinds.get(KeybindConfig.abilityAction(slot), device)[1]
	return if first then Keybinds.buttonLabel(first) else tostring(slot)
end

function Keybinds.onChanged(fn: () -> ()): () -> ()
	table.insert(listeners, fn)
	return function()
		local i = table.find(listeners, fn)
		if i then
			table.remove(listeners, i)
		end
	end
end

local function itemDown(item: EnumItem): boolean
	if item.EnumType == Enum.KeyCode then
		local kc = item :: any
		return UserInputService:IsKeyDown(kc) or heldGamepad[kc] == true
	elseif item.EnumType == Enum.UserInputType then
		return UserInputService:IsMouseButtonPressed(item :: any)
	end
	return false
end

-- One flat list of every bindable item for an action, across devices. isDown() is polled for ~6
-- actions per input snapshot and the snapshot is taken every sim tick AND every camera frame, so
-- walking BINDABLE there meant a per-device string key built and hashed a few hundred times a
-- second for an answer that only moves when a player rebinds. Dropped with `cache`.
local function bindsFor(action: string): { EnumItem }
	local hit = flatBinds[action]
	if hit then
		return hit
	end
	local out: { EnumItem } = {}
	for _, device in BINDABLE do
		for _, item in Keybinds.get(action, device) do
			table.insert(out, item)
		end
	end
	flatBinds[action] = out
	return out
end

-- Polled every kart snapshot: true while ANY bind for the action, on any device, is held.
function Keybinds.isDown(action: string): boolean
	for _, item in bindsFor(action) do
		if itemDown(item) then
			return true
		end
	end
	return false
end

-- Does this InputObject fire the action? For the edge-triggered binds (unstuck).
function Keybinds.matches(action: string, input: InputObject): boolean
	for _, device in BINDABLE do
		for _, item in Keybinds.get(action, device) do
			if item.EnumType == Enum.KeyCode then
				if input.KeyCode == item then
					return true
				end
			elseif input.UserInputType == item then
				return true
			end
		end
	end
	return false
end

-- Grab the next input from `device` and hand it back, so a Settings cell can rebind to it.
-- Returns a cancel function. `done(item, cleared)`: an item to bind it, cleared = true to UNBIND,
-- both nil = cancelled.
--
-- Backspace/Delete clear. Without a way to unbind, a bind you regret is a trap: the only way out of
-- (say) right-click on look-behind was to press another mouse button, which just moves the problem —
-- and Escape only cancels, leaving what was already there.
function Keybinds.capture(device: string, done: (EnumItem?, boolean?) -> ()): () -> ()
	local conn: RBXScriptConnection? = nil
	local finished = false
	local function finish(item: EnumItem?, cleared: boolean?)
		if finished then
			return
		end
		finished = true
		if conn then
			conn:Disconnect()
		end
		done(item, cleared)
	end
	conn = UserInputService.InputBegan:Connect(function(input)
		local uit = input.UserInputType
		local kc = input.KeyCode
		if kc == Enum.KeyCode.Escape then
			return finish(nil, nil)
		end
		if kc == Enum.KeyCode.Backspace or kc == Enum.KeyCode.Delete then
			return finish(nil, true)
		end
		if device == "keyboard" and uit == Enum.UserInputType.Keyboard then
			finish(kc)
		elseif device == "mouse" and (uit == Enum.UserInputType.MouseButton1
			or uit == Enum.UserInputType.MouseButton2 or uit == Enum.UserInputType.MouseButton3) then
			finish(uit)
		elseif device == "gamepad" and string.sub(uit.Name, 1, 7) == "Gamepad" then
			finish(kc)
		end
	end)
	return function()
		finish(nil, nil)
	end
end

UserInputService.InputBegan:Connect(function(input)
	if string.sub(input.UserInputType.Name, 1, 7) == "Gamepad" then
		heldGamepad[input.KeyCode] = true
	end
end)
UserInputService.InputEnded:Connect(function(input)
	if string.sub(input.UserInputType.Name, 1, 7) == "Gamepad" then
		heldGamepad[input.KeyCode] = nil
	end
end)
-- A gamepad unplugged mid-hold never sends InputEnded, which would strand throttle on.
UserInputService.GamepadDisconnected:Connect(function()
	table.clear(heldGamepad)
end)

return Keybinds
