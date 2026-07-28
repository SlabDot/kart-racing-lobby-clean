--!strict
--@title: KeybindConfig
--[[@description:
	Every rebindable PLAYER action -- movement plus one per ability slot -- and its per-device
	defaults, shared by Keybinds (the client store) and the Settings > Controls tab. Debug/dev keys
	are deliberately absent: they stay hardcoded in InputGather/AdminPanel/StatsMenu, aren't shown,
	and are exempt from conflict checks. Each action carries one bind list per device; the tab renders
	one column per Devices entry, in order.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AbilitySlotConfig = require(ReplicatedStorage.Scripts.Abilities.Util.AbilitySlotConfig)

export type Device = { id: string, icon: string, title: string }
export type Action = {
	id: string,
	title: string,
	group: string, -- "movement" | "ability"
	slot: number?, -- ability actions only
	keyboard: { Enum.KeyCode }?,
	mouse: { Enum.UserInputType }?,
	gamepad: { Enum.KeyCode }?,
	touch: boolean?,
}

local KeybindConfig = {}

KeybindConfig.Devices = {
	{ id = "keyboard", icon = "⌨", title = "Keyboard" },
	{ id = "mouse", icon = "🖱", title = "Mouse" },
	{ id = "gamepad", icon = "🎮", title = "Gamepad" },
	{ id = "touch", icon = "📱", title = "Touch" },
} :: { Device }

-- Touch comes from on-screen buttons (MobileHud's pedals, AbilityHUD's per-card FireBtn), not a
-- bind, so its cells are read-only and the per-action `touch` flag only says one exists.
KeybindConfig.FixedDevices = { touch = true } :: { [string]: boolean }

-- Slot N's default key. Deliberately avoids drive (WASD/arrows), drift (Shift), brake (Space),
-- unstuck (V), look-behind (Ctrl), the charged modifier (LeftAlt), the menu close key (X) and every
-- debug key (P/J/H/K/O/F2/F7/1/2) -- V and H used to be here and double-fired with unstuck and the
-- hitbox viz.
local ABILITY_KEYS = {
	Enum.KeyCode.Q, Enum.KeyCode.E, Enum.KeyCode.R, Enum.KeyCode.F,
	Enum.KeyCode.C, Enum.KeyCode.Z, Enum.KeyCode.G, Enum.KeyCode.B,
	Enum.KeyCode.T, Enum.KeyCode.Y, Enum.KeyCode.N,
}

-- Only the first few slots get a pad button; a controller runs out of free buttons past that.
local ABILITY_PAD = { Enum.KeyCode.ButtonX, Enum.KeyCode.ButtonA, Enum.KeyCode.ButtonL1 }

local Actions: { Action } = {
	{ id = "steerLeft", title = "Steer Left", group = "movement", touch = true,
		keyboard = { Enum.KeyCode.A, Enum.KeyCode.Left }, gamepad = { Enum.KeyCode.DPadLeft } },
	{ id = "steerRight", title = "Steer Right", group = "movement", touch = true,
		keyboard = { Enum.KeyCode.D, Enum.KeyCode.Right }, gamepad = { Enum.KeyCode.DPadRight } },
	{ id = "throttle", title = "Accelerate", group = "movement", touch = true,
		keyboard = { Enum.KeyCode.W, Enum.KeyCode.Up }, gamepad = { Enum.KeyCode.ButtonR2 } },
	{ id = "brake", title = "Reverse", group = "movement", touch = true,
		keyboard = { Enum.KeyCode.S, Enum.KeyCode.Down }, gamepad = { Enum.KeyCode.ButtonL2 } },
	{ id = "drift", title = "Drift", group = "movement", touch = true,
		keyboard = { Enum.KeyCode.LeftShift, Enum.KeyCode.RightShift }, gamepad = { Enum.KeyCode.ButtonR1 } },
	{ id = "slow", title = "Brake", group = "movement",
		keyboard = { Enum.KeyCode.Space }, gamepad = { Enum.KeyCode.ButtonB } },
	{ id = "unstuck", title = "Unstuck", group = "movement", touch = true,
		keyboard = { Enum.KeyCode.V }, gamepad = { Enum.KeyCode.ButtonY } },
	-- No touch flag on slow/lookBehind: MobileHud only authors steer/gas/brake/drift/unstuck.
	{ id = "lookBehind", title = "Look Behind", group = "movement",
		keyboard = { Enum.KeyCode.LeftControl, Enum.KeyCode.RightControl }, gamepad = { Enum.KeyCode.ButtonL3 } },
}

for slot = 1, AbilitySlotConfig.MAX_SLOTS do
	local key = ABILITY_KEYS[slot]
	if not key then
		warn(string.format("[KeybindConfig] ability slot %d has no default key; it starts unbound", slot))
	end
	table.insert(Actions, {
		id = "ability" .. slot,
		title = "Ability " .. slot,
		group = "ability",
		slot = slot,
		touch = true, -- each AbilityHUD card carries its own FireBtn
		keyboard = if key then { key } else nil,
		gamepad = if ABILITY_PAD[slot] then { ABILITY_PAD[slot] } else nil,
	})
end

KeybindConfig.Actions = Actions

local index: { [string]: Action } = {}
for _, a in Actions do
	index[a.id] = a
end

function KeybindConfig.byId(id: string): Action?
	return index[id]
end

function KeybindConfig.abilityAction(slot: number): string
	return "ability" .. slot
end

-- Shipping a key on two actions means one press fires both, which is exactly how V ended up on both
-- unstuck and ability 6. Rebinding is guarded at runtime (Keybinds.set steals); this guards the
-- defaults, at load, where a typo is cheap to find.
for _, device in { "keyboard", "mouse", "gamepad" } do
	local seen: { [string]: string } = {}
	for _, a in Actions do
		local list = (a :: any)[device]
		if type(list) == "table" then
			for _, item in list do
				local prev = seen[item.Name]
				if prev then
					warn(string.format("[KeybindConfig] %s default %q is on BOTH %q and %q",
						device, item.Name, prev, a.id))
				end
				seen[item.Name] = a.id
			end
		end
	end
end

return KeybindConfig
