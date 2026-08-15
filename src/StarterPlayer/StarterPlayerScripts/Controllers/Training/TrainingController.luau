--@title: TrainingController
--[[@description: Client-side training HUD. While the player is in the Training zone, shows the
	key-hint bar ([M] Kart / [T] Ability / [L] Leave — rewritten per device, so a pad reads
	[D←] / [D↑] / [○]); pressing L fires TrainingLeave and M opens the garage. The on-screen
	exit button is the lobby toggle (TrainingButtonController), not this bar. ]]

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
local PlayerState = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("PlayerState"))

local TrainingController = {}

local player = Players.LocalPlayer
local inTraining = false
local gui: GuiObject? = nil -- SharedUI.TrainingHud frame
local hint: TextLabel? = nil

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

local function paintHint()
	if not hint then
		return
	end
	local pad = InputMode.isGamepad()
	local parts: { string } = {}
	for _, e in hintEntries() do
		table.insert(parts, `[{Keybinds.buttonLabel(if pad then e.pad else e.key)}] {e.label}`)
	end
	hint.Text = table.concat(parts, "   ")
end

-- Lobby chrome (hotbar/tasks/etc.) is hidden centrally by the UI module, keyed off the
-- InTraining attribute — see Controllers/UIController + Scripts/UI.

local function applyHud()
	if gui then
		-- Nothing on this bar is pressable on a phone (the exit button and the picker's own close own
		-- that), so naming three keys there is just three keys the player does not have.
		gui.Visible = inTraining and not InputMode.isTouch()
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

	-- Authored as a frame inside the SharedUI container (SharedUI.TrainingHud > Hint); resolved by name at
	-- any depth, and toggled via Visible off the zone (see Start).
	player:WaitForChild("PlayerGui")
	gui = UI.wait("TrainingHud", 10) :: GuiObject?
	if not gui then
		warn("[TrainingController] TrainingHud missing in SharedUI — training hint disabled")
		return
	end
	local label = gui:FindFirstChild("Hint")
	hint = if label and label:IsA("TextLabel") then label else nil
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
