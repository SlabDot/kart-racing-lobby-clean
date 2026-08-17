--@title: TrainingController
--[[@description: Client-side training HUD (SharedUI.TrainingHud), which is two authored bars and we
	show exactly one. `PC` is the hint strip ([M] Garage / [T] Abilities / [L] Leave), whose caps are
	rewritten per device so a pad reads [D←] / [D↑] / [D↓]. `Mobile` is the same three things as real
	buttons — on a phone this bar is the CONTROL, not a hint, and the only route to the garage and the
	ability picker, both of which are otherwise keyboard-only.

	Both bars name the same three actions (ACTIONS), so the tap route and the key route cannot
	drift. Training only; the on-screen exit pill is TrainingButtonController, not this. ]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)

local InteractionController = require(script.Parent.Parent.InteractionController)
local AbilitySwitchPanel = require(script.Parent:WaitForChild("AbilitySwitchPanel"))
local MenuManager = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("MenuManager"))
local UI = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UI"))
local InputMode = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("InputMode"))
local Keybinds = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("Keybinds"))
local UIAnim = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UiSound = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UiSound"))
local PlayerState = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("PlayerState"))

local TrainingController = {}

local player = Players.LocalPlayer
local inTraining = false
local gui: GuiObject? = nil -- SharedUI.TrainingHud frame
local pcBar: GuiObject? = nil
local mobileBar: GuiObject? = nil
-- The PC bar is authored as three PAIRS in one list: a key cap ("[M]") and the word it belongs to
-- ("Garage"). Only the cap is ours to rewrite; the word is the designer's.
local caps: { TextLabel } = {}

-- The DEVICE, not the live input mode: a phone player who brushes a key flips the mode to keyboard,
-- and the bar would put back three key caps they can't press. Same test the race HUD's layout uses.
local function isTouchLayout(): boolean
	return InputMode.isTouch() or InputMode.isTouchDevice()
end

local LEAVE_KEY = Enum.KeyCode.L
-- NOT PadHint.BACK any more. You are sitting in a drivable kart the whole time you are in here, and L1
-- drifts now — so the back button was throwing you out of the area every time you tried to take a
-- corner. Down completes the training D-pad cluster (Up = ability, Left = kart, Down = leave); the
-- lobby shortcut on it stands down while you hold a kart, which in here you always do.
local LEAVE_PAD = Enum.KeyCode.DPadDown
TrainingController.LEAVE_PAD = LEAVE_PAD -- the exit button badges it; one owner for which button this is

-- The bar is authored with the KEYBOARD keys baked into its text, which left a controller reading
-- "[M] Kart [T] Ability" — three keys it does not have. Every entry names the module that owns the
-- binding rather than repeating it, so a key moved there moves here too.
local function hintEntries(): { { key: Enum.KeyCode, pad: Enum.KeyCode, label: string } }
	local kartKey, kartPad = InteractionController.promptKeys("kart-switch")
	return {
		{ key = kartKey, pad = kartPad, label = "Kart" },
		{ key = AbilitySwitchPanel.OPEN_KEY, pad = AbilitySwitchPanel.OPEN_PAD, label = "Ability" },
		{ key = LEAVE_KEY, pad = LEAVE_PAD, label = "Leave" },
	}
end

local function keyCap(e: { key: Enum.KeyCode, pad: Enum.KeyCode, label: string }): string
	return `[{Keybinds.buttonLabel(if InputMode.isGamepad() then e.pad else e.key)}]`
end

local function paintHint()
	local entries = hintEntries()
	for i, cap in caps do
		local e = entries[i]
		if e then
			cap.Text = keyCap(e)
		end
	end
	local touch = isTouchLayout()
	if pcBar then
		pcBar.Visible = not touch
	end
	if mobileBar then
		mobileBar.Visible = touch
	end
end

-- Lobby chrome (hotbar/tasks/etc.) is hidden centrally by the UI module, keyed off the
-- InTraining attribute — see Controllers/UIController + Scripts/UI.

local function applyHud()
	if gui then
		gui.Visible = inTraining
	end
end

-- `inTraining` only drops when the server answers, so a mashed L fires the leave once per keypress for
-- the whole round trip — a rate-limit strike on the way out, and a second exit landing after a re-entry.
local LEAVE_COOLDOWN = 0.75
local lastLeave = -math.huge

local function requestLeave()
	if os.clock() - lastLeave < LEAVE_COOLDOWN then
		return
	end
	lastLeave = os.clock()
	-- The only one of the three that makes no sound of its own: the garage and the picker each cue
	-- their own open. Leaving is a dismissal, so it wears the dismissal cue — and it sits behind the
	-- cooldown, so a mashed L can't buzz.
	UiSound.close()
	Network:FireServer("TrainingLeave")
end

-- What each entry DOES, keyed by the name the Mobile bar's button carries and ordered as the PC bar
-- reads — called through the modules that own each thing, so the tap route and the key route cannot
-- drift apart.
local ACTIONS: { { name: string, run: () -> () } } = {
	{ name = "Garage", run = function() MenuManager.open("Garage") end },
	{ name = "Abilities", run = function() AbilitySwitchPanel.toggle() end },
	{ name = "Leave", run = requestLeave },
}

-- Layered, so the throttle neither eats it nor lets it eat the panel cue that lands a frame later
-- (MenuManager's open, GridSelector's). It is the tap itself, under whatever the tap opens.
local CLICK_VOL, CLICK_PITCH = 0.4, 1.55

-- The caps are the labels the designer wrote in brackets. Ordered by the list's own LayoutOrder, not
-- child order — that is authoring order, and had all three caps arriving before any of the words.
local function resolveCaps()
	local bar = pcBar
	if not bar then
		return
	end
	local labels: { TextLabel } = {}
	for _, d in bar:GetDescendants() do
		if d:IsA("TextLabel") and string.sub(d.Text, 1, 1) == "[" then
			table.insert(labels, d)
		end
	end
	table.sort(labels, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	caps = labels
end

local function bindMobile()
	local bar = mobileBar
	if not bar then
		return
	end
	for _, entry in ACTIONS do
		local btn = bar:FindFirstChild(entry.name, true)
		if not (btn and btn:IsA("GuiButton")) then
			warn(`[TrainingController] TrainingHud.Mobile has no {entry.name} button — that action is touch-unreachable`)
			continue
		end
		UIAnim.bindButton(btn)
		btn.Activated:Connect(function()
			UiSound.play(UiSound.TICK, CLICK_VOL, CLICK_PITCH, true)
			entry.run()
		end)
	end
end

local function setInTraining(state: boolean)
	inTraining = state
	applyHud()
	InteractionController.setContext("trainKart", if state then "Switch Kart" else nil, "kart-switch")
end

function TrainingController:Init()
	-- M sends you to the garage rather than a training-only kart grid, so switching a kart is the same
	-- showroom (skins, stats, buying) everywhere. The server respawns the training kart on equip.
	InteractionController.registerPanel("kart-switch", function()
		MenuManager.open("Garage")
	end)

	-- Authored as a frame inside the SharedUI container (SharedUI.TrainingHud, holding a PC and a Mobile
	-- bar); resolved by name at any depth, and toggled via Visible off the zone (see Start).
	player:WaitForChild("PlayerGui")
	gui = UI.wait("TrainingHud", 10) :: GuiObject?
	if not gui then
		warn("[TrainingController] TrainingHud missing in SharedUI — training hint disabled")
		return
	end
	pcBar = gui:FindFirstChild("PC") :: GuiObject?
	mobileBar = gui:FindFirstChild("Mobile") :: GuiObject?
	resolveCaps()
	bindMobile()
	paintHint()
	applyHud()
	-- Picking up a pad (or a phone) mid-session rewrites the bar under you.
	InputMode.changed(function()
		paintHint()
		applyHud()
	end)
end

function TrainingController:Start()
	-- THE ZONE, not the TrainingState remote. Both the bar and the M prompt below are held until
	-- something says training is over, and the remote only fires when leaveTraining runs — which is the
	-- L key and the exit gate, and nothing else. Every other way out clears InTraining directly
	-- (returnToLobby, and a queue or a party pulling you into a match), so the remote never arrived and
	-- this flag latched on: the hint bar dealt over the race, still offering [L] Leave. The zone is
	-- derived from InTraining by ZoneService and a match outranks it, so it answers for every path in
	-- and out — including the ones nobody has written yet. Fires immediately with the current zone, so
	-- there is no first-frame gap. See docs/zones-and-transitions.md.
	PlayerState.observe(function()
		setInTraining(PlayerState.isTraining())
	end)

	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		-- Pad presses reach past gameProcessed, as everywhere else: the flag rides every face button
		-- while anything is selectable, and a controller has no typing to protect.
		local pad = string.sub(input.UserInputType.Name, 1, 7) == "Gamepad"
		if (gameProcessed and not pad) or not inTraining then
			return
		end
		if input.KeyCode == LEAVE_KEY or (pad and input.KeyCode == LEAVE_PAD) then
			requestLeave()
		end
	end)
end

return TrainingController
