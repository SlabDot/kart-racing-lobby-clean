--@title: TrainingController
--[[@description: Client-side training HUD. While the player is in the Training zone, shows the
	key-hint bar ([M] Kart / [T] Ability / [L] Leave — rewritten per device, so a pad reads
	[D←] / [D↑] / [○]); pressing L fires TrainingLeave and M opens the garage. The on-screen
	exit button is the lobby toggle (TrainingButtonController), not this bar.

	ON TOUCH the same bar is the CONTROL rather than the hint: the key caps go (they name keys the
	device hasn't got) and each word becomes the button that does the thing — the only way in to the
	garage and the ability picker on a phone, both of which were keyboard-only. Training only. ]]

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
local PlayerState = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("PlayerState"))

local TrainingController = {}

local player = Players.LocalPlayer
local inTraining = false
local gui: GuiObject? = nil -- SharedUI.TrainingHud frame
-- The bar is authored as three PAIRS in one list: a key cap ("[M]") and the word it belongs to
-- ("Garage"). The cap is ours to rewrite per device; the word is the designer's, and on touch it is
-- also the button. `legacyHint` is the older one-label bar, whose whole string is written at once.
type Row = { cap: TextLabel?, word: TextLabel }
local rows: { Row } = {}
local legacyHint: TextLabel? = nil
local taps: { TextButton } = {}
local strip: GuiObject? = nil -- the row the labels are laid out in; grown on touch
local stripHome: UDim2? = nil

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

-- A hint is read at a glance; a control has to be hit with a thumb. The authored strip is 16% of the
-- width (~17px tall on a phone), which is right for three key caps and far too small for three
-- buttons — so on touch the whole row grows, BOTH axes by the same factor: its aspect constraint is
-- FitWithinMaxSize, so widening alone would just be clamped back by the authored height.
local TOUCH_GROW = 2.1

local function applyStripSize()
	local home = stripHome
	if not (strip and home) then
		return
	end
	local grow = if isTouchLayout() then TOUCH_GROW else 1
	strip.Size = UDim2.new(home.X.Scale * grow, home.X.Offset * grow,
		home.Y.Scale * grow, home.Y.Offset * grow)
end

local function paintHint()
	local entries = hintEntries()
	if legacyHint then
		local parts: { string } = {}
		for _, e in entries do
			table.insert(parts, `{keyCap(e)} {e.label}`)
		end
		legacyHint.Text = table.concat(parts, "   ")
		return
	end
	local touch = isTouchLayout()
	for i, row in rows do
		if row.cap then
			-- A cap is a promise about the hardware, so on touch it goes entirely rather than being
			-- blanked: the list closes up and the three words space themselves as the row.
			row.cap.Visible = not touch
			local e = entries[i]
			if e then
				row.cap.Text = keyCap(e)
			end
		end
	end
	for _, btn in taps do
		btn.Visible = touch
	end
	applyStripSize()
end

-- Lobby chrome (hotbar/tasks/etc.) is hidden centrally by the UI module, keyed off the
-- InTraining attribute — see Controllers/UIController + Scripts/UI.

local function applyHud()
	if gui then
		-- Up on touch too now: the words ARE the buttons there (see bindTaps), and they are the only
		-- route to the garage and the ability picker on a phone.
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
	Network:FireServer("TrainingLeave")
end

-- What each row DOES, in the bar's own order — the same three things the keys do, called through the
-- modules that own them so the touch route and the key route cannot drift apart.
local function rowActions(): { () -> () }
	return {
		function() MenuManager.open("Garage") end,
		AbilitySwitchPanel.toggle,
		requestLeave,
	}
end

-- Pair the labels up: caps are the ones the designer wrote in brackets, and each is followed by the
-- word it belongs to. Ordered by the list's own LayoutOrder rather than child order, which is
-- authoring order and had the three caps arriving before any of the words.
local function resolveRows()
	local labels: { TextLabel } = {}
	for _, d in (gui :: Instance):GetDescendants() do
		if d:IsA("TextLabel") then
			table.insert(labels, d)
		end
	end
	table.sort(labels, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	local pending: TextLabel? = nil
	for _, label in labels do
		if string.sub(label.Text, 1, 1) == "[" then
			pending = label
		else
			table.insert(rows, { cap = pending, word = label })
			pending = nil
		end
	end
	-- Nothing paired up: this is the one-label bar, which holds the whole string instead.
	if #rows == 0 then
		legacyHint = labels[1]
	end
	local host = labels[1] and labels[1].Parent
	if host and host:IsA("GuiObject") then
		strip = host
		stripHome = host.Size
	end
end

-- The invisible target, a little past the word it sits on — modest, because the row itself is what
-- got bigger (TOUCH_GROW); an oversized sheet up here would swallow drags meant for the camera. It
-- grows DOWNWARD only: the strip is pinned to the top edge, so height added above it lands off-screen
-- (or under the platform's own top bar, which eats the tap) rather than under the finger.
local TAP_W, TAP_H = 1.2, 1.9

local function bindTaps()
	local actions = rowActions()
	for i, row in rows do
		local action = actions[i]
		if not action then
			continue
		end
		local btn = Instance.new("TextButton")
		btn.Name = "TouchHit"
		btn.AnchorPoint = Vector2.new(0.5, 0)
		btn.Position = UDim2.fromScale(0.5, 0)
		btn.Size = UDim2.fromScale(TAP_W, TAP_H)
		btn.BackgroundTransparency = 1
		btn.Text = ""
		btn.ZIndex = row.word.ZIndex + 5
		btn.Visible = false -- paintHint owns this: shown on touch, gone on a keyboard
		btn.Parent = row.word
		-- The word itself takes the press, so the thing that moves is the thing you hit.
		UIAnim.bindButton(btn, { target = row.word, press = 0.9 })
		btn.Activated:Connect(action)
		table.insert(taps, btn)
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

	-- Authored as a frame inside the SharedUI container (SharedUI.TrainingHud, whose labels are all named
	-- Hint); resolved by name at any depth, and toggled via Visible off the zone (see Start).
	player:WaitForChild("PlayerGui")
	gui = UI.wait("TrainingHud", 10) :: GuiObject?
	if not gui then
		warn("[TrainingController] TrainingHud missing in SharedUI — training hint disabled")
		return
	end
	resolveRows()
	bindTaps()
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
