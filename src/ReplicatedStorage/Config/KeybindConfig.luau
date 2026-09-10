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

-- Slot N's default key. Deliberately avoids drive (WASD/arrows), drift (Shift/Space), reverse (S),
-- unstuck (C), the view toggle (V), look-behind (Ctrl), the charged modifier (LeftAlt), the menu close
-- key (X) and every debug key (P/J/H/K/O/F2/F7/1/2) -- V and H used to be here and double-fired with
-- unstuck and the hitbox viz. Slot 5 gave C back to unstuck and took I, the one letter nothing claims.
local ABILITY_KEYS = {
	Enum.KeyCode.Q, Enum.KeyCode.E, Enum.KeyCode.R, Enum.KeyCode.F,
	Enum.KeyCode.I, Enum.KeyCode.Z, Enum.KeyCode.G, Enum.KeyCode.B,
	Enum.KeyCode.T, Enum.KeyCode.Y, Enum.KeyCode.N,
}

-- Square, Triangle, Cross -- one per slot a player actually has. DEFAULT_SLOTS is 3 and the rack is a
-- fixed width, so slots 4+ only exist behind an admin widen; binding the D-pad to them spent four
-- buttons on something nobody can cast and took them away from the panel shortcuts and the training
-- controls, which every pad player needs.
--
-- Cross is the awkward one: ButtonA is the gamepad's UI-activate button, so Roblox delivers it with
-- gameProcessed set whenever anything is selectable, and dropping processed presses is what made it
-- dead here before. AbilityClient now lets pad presses through that check and gates on the real
-- question instead (no picker, no panel open) -- see the InputBegan there. All three double as lobby
-- shortcuts (GamepadNavController), which is safe because those stand down the moment you hold a kart.
local ABILITY_PAD = { Enum.KeyCode.ButtonX, Enum.KeyCode.ButtonY, Enum.KeyCode.ButtonA }

local Actions: { Action } = {
	-- Flips Settings > Camera > View (KartCamera.toggleView), so the key and the dropdown are the same
	-- saved preference rather than two views of it. V, which unstuck gave up for C: the view you drive in
	-- gets reached for mid-race, unstuck does not. MMB is the mouse half, the only button on it nothing
	-- else claims. No pad bind -- the D-pad belongs to the panel shortcuts and the face cluster to the
	-- abilities.
	{ id = "cameraView", title = "First Person", group = "movement",
		keyboard = { Enum.KeyCode.V }, mouse = { Enum.UserInputType.MouseButton3 } },
	-- PAD: triggers are the pedals (R2 gas, L2 brake/reverse), both shoulders drift, and the LEFT STICK IS THE
	-- ONLY STEERING -- the D-pad is deliberately not a fallback, it belongs to the abilities and the
	-- panel shortcuts. Steering and `brake` (REVERSE, a distinct action from `slow`) therefore carry no
	-- gamepad bind at all: both live on stick axes, which InputGather owns directly, since an axis has
	-- no place in a bind list (Keybinds.isDown answers about buttons) and so is not rebindable.
	{ id = "steerLeft", title = "Steer Left", group = "movement", touch = true,
		keyboard = { Enum.KeyCode.A, Enum.KeyCode.Left } },
	{ id = "steerRight", title = "Steer Right", group = "movement", touch = true,
		keyboard = { Enum.KeyCode.D, Enum.KeyCode.Right } },
	{ id = "throttle", title = "Accelerate", group = "movement", touch = true,
		keyboard = { Enum.KeyCode.W, Enum.KeyCode.Up }, gamepad = { Enum.KeyCode.ButtonR2 } },
	-- Every modern console racer (Gran Turismo, Forza) puts the brake on the left trigger and lets it
	-- become reverse once the car has stopped, so reverse never gets a button of its own -- and on a
	-- keyboard these stay separate keys, which is why they are still two actions. See `slow` below for
	-- why the trigger is on THIS action only.
	{ id = "brake", title = "Reverse", group = "movement", touch = true,
		keyboard = { Enum.KeyCode.S, Enum.KeyCode.Down }, gamepad = { Enum.KeyCode.ButtonL2 } },
	-- BOTH shoulders, so the hand that isn't on the stick can drift too. L1 is also the UI back button
	-- (PadHint.BACK), but that one only acts with a menu UP (see MenuManager) — the one binding that read
	-- L1 mid-drive was training's Leave, and it moved to the D-pad with the rest of the training controls.
	-- Space as well as Shift: the handbrake it used to hold is gone (see `slow`), and drift is the one
	-- control a first-timer reaches for with the thumb already on the space bar.
	{ id = "drift", title = "Drift", group = "movement", touch = true,
		keyboard = { Enum.KeyCode.LeftShift, Enum.KeyCode.RightShift, Enum.KeyCode.Space },
		gamepad = { Enum.KeyCode.ButtonR1, Enum.KeyCode.ButtonL1 } },
	-- No pad bind. The handbrake and reverse are the same left trigger on a controller, and `slow` wins
	-- over `brake` in the sim (GroundedStep: "ease to 0 and HOLD, no reverse") — so binding both to L2
	-- meant a pad player braked to a standstill and could never back up. L2 is `brake` alone, which
	-- already decelerates at the same BrakeAccel and then reverses once stopped: the console-racer
	-- behaviour the comment above describes, which the double bind was quietly preventing.
	-- UNBOUND by default, and that is the point: Space is drift now. The action stays because the sim
	-- still runs on it (the brake-to-a-stop below, the grid burnout InputGather forces on) and the touch
	-- pedal still sends it, so a handbrake is one rebind away for anyone who wants one.
	{ id = "slow", title = "Brake", group = "movement", keyboard = {} },
	-- L3, the last free button once the triggers took the pedals, both shoulders took drift and the face
	-- cluster went to abilities. Clicking the STEERING stick would be a bad home for anything you reach
	-- for mid-corner (which is why lookBehind sits on R3, not L3) — but unstuck is pressed when you are
	-- already stopped and stuck, so the one thing it never collides with is steering.
	{ id = "unstuck", title = "Unstuck", group = "movement", touch = true,
		keyboard = { Enum.KeyCode.C }, gamepad = { Enum.KeyCode.ButtonL3 } },
	-- No touch flag on slow/lookBehind: MobileHud only authors steer/gas/brake/drift/unstuck.
	-- R3, not L3: the LEFT stick is the steering stick now, and a peek you have to press it to get is
	-- one you trigger by accident mid-corner and can't reach on purpose. Nothing else uses the right one.
	{ id = "lookBehind", title = "Look Behind", group = "movement",
		keyboard = { Enum.KeyCode.LeftControl, Enum.KeyCode.RightControl }, gamepad = { Enum.KeyCode.ButtonR3 } },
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
-- Pairs that SHARE a default on purpose, keyed "device:action|action" with the two action ids sorted.
-- Empty on purpose: brake|slow used to live here, and the sharing it was excusing is exactly what broke
-- reverse on a pad. Keep it that way unless the sim can actually tell the two apart.
local INTENTIONAL_SHARED: { [string]: true } = {}

for _, device in { "keyboard", "mouse", "gamepad" } do
	local seen: { [string]: string } = {}
	for _, a in Actions do
		local list = (a :: any)[device]
		if type(list) == "table" then
			for _, item in list do
				local prev = seen[item.Name]
				if prev then
					local lo, hi = prev, a.id
					if lo > hi then
						lo, hi = hi, lo
					end
					if not INTENTIONAL_SHARED[`{device}:{lo}|{hi}`] then
						warn(string.format("[KeybindConfig] %s default %q is on BOTH %q and %q",
							device, item.Name, prev, a.id))
					end
				end
				seen[item.Name] = a.id
			end
		end
	end
end

return KeybindConfig
