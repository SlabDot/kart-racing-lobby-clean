--@title: InGameHud
--[[@description:
	Driver of the unified in-game HUD, whose sections are authored as named frames spread across the
	existing container ScreenGuis: RaceInfoHud / AbilityBar / MiniLeaderboard on the match layer (MatchUI),
	MobileControls / MobileSteer / KeybindHints on the shared layer (SharedUI). It replaces the older
	scattered race GUIs (RaceTopHud lap/timer, AbilityHUD cards, MobileHud touch pad).

	This coordinator owns the two cross-cutting signals every section keys off — device layout (touch vs
	PC/console) and local-kart presence — plus the display sections' visibility, and mounts the section
	drivers (RaceInfo / AbilitySlots / TouchControls). It activates only where the HUD is authored
	(RaceInfoHud present); a place without it leaves MobileHud / AbilityHUD / RaceHUDController in charge,
	and those self-suppress against the same sentinel.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MatchScene = Import("Scripts/MatchScene")
local HudScale = Import("HudScale")
local Keybinds = Import("Keybinds")
local UI = Import("UI")
local PlayerState = Import("PlayerState")
local Network = require(ReplicatedStorage.Scripts.Network)
local Enums = require(ReplicatedStorage.Scripts.Enums)

local RaceInfo = require(script:WaitForChild("RaceInfo"))
local AbilitySlots = require(script:WaitForChild("AbilitySlots"))
local TouchControls = require(script:WaitForChild("TouchControls"))

local InGameHud = {}

local player = Players.LocalPlayer

-- RaceInfoHud doubles as the "unified HUD is authored here" sentinel the retired drivers check.
local SENTINEL = "RaceInfoHud"
local DISPLAY_SECTIONS = { "RaceInfoHud", "AbilityBar", "MiniLeaderboard" } -- shown while a kart is held
-- Match-only sections: hidden in the training area even with a kart held (you drive there to test
-- abilities, not race, so the lap/timer panel + leaderboard would be meaningless). AbilityBar stays.
local MATCH_ONLY_SECTIONS = { RaceInfoHud = true, MiniLeaderboard = true }
-- ...and only once the race proper is up (Countdown/Racing = "after GO"), so they don't flash on during
-- Selection/Loading while the kart already exists. PostRace hides them for the results/podium.
local RACE_ACTIVE_PHASES = { [Enums.Phase.Countdown] = true, [Enums.Phase.Racing] = true }
-- HUD info panels scale with the shared viewport fit. The control + ability clusters are NOT here: they
-- size themselves natively via their authored UIAspectRatioConstraints (height-proportional in the HUD),
-- so HudScale would double-scale them.
local SCALED_SECTIONS = { "RaceInfoHud", "MiniLeaderboard", "KeybindHints" }

-- StarterGui is always populated at load, so this presence check is race-free (same guard the retired
-- MobileHud / RaceHUDController / MatchHudController use to stand down).
local function hudAuthored(): boolean
	return StarterGui:FindFirstChild(SENTINEL, true) ~= nil
end

local function isTouchLayout(): boolean
	local force = Workspace:GetAttribute("MobileHudForce")
	if typeof(force) == "boolean" then
		return force
	end
	return UserInputService.TouchEnabled and not UserInputService.MouseEnabled
end

-- Minimal fire-once-per-change publisher; the HUD lives for the session so subscribers never detach.
local function signal()
	local subs: { () -> () } = {}
	return {
		subscribe = function(fn: () -> ())
			table.insert(subs, fn)
		end,
		fire = function()
			for _, fn in subs do
				task.spawn(fn)
			end
		end,
	}
end

local enabled = false

-- PC / console keybind legend: the non-obvious action keys (WASD steering is omitted — everyone knows
-- it). Each authored row (named for its action) carries a Keybind chip + a Title; this fills both from
-- the live bind for the ACTIVE device, so a controller shows R1/L3/B and a keyboard shows ⇧/Ctrl/V.
-- Visibility is owned by applyVisibility (kart held + non-touch).
local KEYBIND_ROWS = {
	{ row = "Drift", action = "drift", title = "Drift" },
	{ row = "Brake", action = "slow", title = "Brake" },
	{ row = "LookBehind", action = "lookBehind", title = "Look Behind" },
}

local function hintDevice(): string
	if string.sub(UserInputService:GetLastInputType().Name, 1, 7) == "Gamepad" then
		return "gamepad"
	end
	-- Console (or any pad-only session before the first stick move): show pad glyphs from the start,
	-- not keyboard keys the player has no way to press. LastInputType is unreliable until first input.
	if UserInputService.GamepadEnabled and not UserInputService.KeyboardEnabled then
		return "gamepad"
	end
	return "keyboard"
end

-- The legend spells the modifier keys out (icon + word) so a new player reads the key instead of guessing
-- a lone glyph; letter/named keys (V, Space) and gamepad buttons (R1…) already read fine as-is.
local KEY_GLYPH = { LeftShift = "⇧", RightShift = "⇧", LeftControl = "⌃", RightControl = "⌃", LeftAlt = "⎇", RightAlt = "⎇" }
local KEY_WORD = { LeftShift = "Shift", RightShift = "Shift", LeftControl = "Ctrl", RightControl = "Ctrl", LeftAlt = "Alt", RightAlt = "Alt" }

local function hintKeyLabel(action: string, device: string): string
	if device ~= "keyboard" then
		return Keybinds.label(action, device)
	end
	local first = Keybinds.get(action, "keyboard")[1]
	if not first then
		return Keybinds.label(action, "keyboard")
	end
	local glyph = KEY_GLYPH[first.Name]
	return if glyph then `{glyph} {KEY_WORD[first.Name]}` else first.Name
end

local function bindConsoleHints(find: (string) -> Instance?)
	local frame = find("KeybindHints")
	if not frame then
		return
	end
	local function setLabels(row: Instance?, keyText: string, title: string)
		if not row then
			return
		end
		local base = row:FindFirstChild("Base") or row
		local keybind = base:FindFirstChild("Keybind")
		local titleFrame = base:FindFirstChild("Title")
		if keybind then
			for _, d in keybind:GetDescendants() do
				if d:IsA("TextLabel") then
					d.Text = keyText
				end
			end
		end
		if titleFrame then
			for _, d in titleFrame:GetDescendants() do
				if d:IsA("TextLabel") then
					d.Text = title
				end
			end
		end
	end
	local function refresh()
		local device = hintDevice()
		for _, r in KEYBIND_ROWS do
			setLabels(frame:FindFirstChild(r.row), hintKeyLabel(r.action, device), r.title)
		end
	end
	refresh()
	Keybinds.onChanged(refresh)
	-- Swap the whole legend keyboard<->gamepad the moment the player picks up / plugs in a controller.
	UserInputService.LastInputTypeChanged:Connect(refresh)
	UserInputService.GamepadConnected:Connect(refresh)
	UserInputService.GamepadDisconnected:Connect(refresh)
end

function InGameHud:Init()
	if not hudAuthored() then
		return -- legacy HUDs own the screen in this place
	end

	local playerGui = player:WaitForChild("PlayerGui")
	-- Sections live NESTED inside the MatchUI / SharedUI containers, so wait recursively — a plain
	-- playerGui:WaitForChild only sees DIRECT children and would never resolve (it'd time out and
	-- disable the whole HUD).
	if not UI.wait(SENTINEL, 10) then
		warn(`[InGameHud] {SENTINEL} never appeared in PlayerGui; HUD disabled`)
		return
	end
	enabled = true

	local function find(name: string): Instance?
		return playerGui:FindFirstChild(name, true)
	end

	local device = signal()
	local kart = signal()
	local hud = signal() -- fires when the "driving HUD should be up" composite might have changed

	local function hasKart(): boolean
		return MatchScene.findByOwner(player.UserId) ~= nil
	end

	-- The driving HUD (ability bar, touch controls, keybind hints) is up while the local player holds a
	-- kart AND is actually driving it — the training area, or a live race (Countdown/Racing). It goes down
	-- at PostRace even though the kart lingers for the podium, so the end screen shows clean. The lap/timer
	-- + leaderboard are stricter still (real race only) — see MATCH_ONLY_SECTIONS in applyVisibility.
	local raceActive = false
	local function hudActive(): boolean
		-- The garage opens over training with the kart still held, and these sections write their own
		-- Visible — so without this a kart respawn (switching kart in there) re-raises them over it.
		if UI.contextActive("showcase") then
			return false
		end
		return hasKart() and (PlayerState.isTraining() or raceActive)
	end

	local ctx = {
		player = player,
		find = find,
		isTouch = isTouchLayout,
		onDevice = device.subscribe,
		hasKart = hasKart,
		onKart = kart.subscribe,
		isHudActive = hudActive,
		onHud = hud.subscribe,
	}

	-- Info panels shrink with the shared viewport fit; the control/ability clusters are sized by Layout.
	for _, name in SCALED_SECTIONS do
		local f = find(name)
		if f and f:IsA("GuiObject") then
			HudScale.attach(f, { group = "hud" })
		end
	end

	-- Display sections show whenever the local player holds a kart (hidden in the idle lobby, benched, or
	-- spectating — the UI spectate context also force-hides them as a fallback). Touch clusters are owned
	-- by TouchControls (they carry the InputGather.touch active flag); keybind hints are PC-only.
	local displayFrames: { GuiObject } = {}
	for _, name in DISPLAY_SECTIONS do
		local f = find(name)
		if f and f:IsA("GuiObject") then
			table.insert(displayFrames, f)
		end
	end
	local keybindFrame = find("KeybindHints") :: GuiObject?

	local function applyVisibility()
		local driving = hudActive()
		local raceOnly = hasKart() and raceActive and not PlayerState.isTraining()
		for _, f in displayFrames do
			-- Lap/timer + leaderboard: real race only. Everything else (ability bar): the driving HUD.
			f.Visible = if MATCH_ONLY_SECTIONS[f.Name] then raceOnly else driving
		end
		if keybindFrame then
			keybindFrame.Visible = driving and not isTouchLayout()
		end
	end
	-- One re-evaluation point: repaint the display frames AND poke TouchControls (via `hud`) whenever any
	-- input to the composite changes — device, kart presence, zone (training), or race phase.
	local function refreshAll()
		applyVisibility()
		hud.fire()
	end
	device.subscribe(refreshAll)
	kart.subscribe(refreshAll)
	PlayerState.Changed:Connect(refreshAll)
	-- Connected here in Init (before any Start-phase RoundPhaseSyncRequest) so a mid-race join's replayed
	-- RoundPhase is caught. The whole driving HUD drops at PostRace; the lap/timer + board are race-only.
	task.spawn(function()
		Network.OnClientEvent("RoundPhase"):Connect(function(payload)
			if type(payload) == "table" then
				raceActive = RACE_ACTIVE_PHASES[payload.phase] == true
				refreshAll()
			end
		end)
	end)

	bindConsoleHints(find)
	RaceInfo.mount(ctx)
	AbilitySlots.mount(ctx)
	TouchControls.mount(ctx)

	-- Track kart presence across every match scene (present + future); re-fire when a fresh kart's
	-- OwnerUserId lands a frame after the model.
	MatchScene.observeKarts(function(model: Instance)
		kart.fire()
		if model:IsA("Model") and model:GetAttribute("OwnerUserId") == nil then
			model:GetAttributeChangedSignal("OwnerUserId"):Once(function()
				kart.fire()
			end)
		end
	end, function()
		kart.fire()
	end)

	-- Device layout can flip live via MobileHudForce (Studio testing); swap touch controls / hints.
	Workspace:GetAttributeChangedSignal("MobileHudForce"):Connect(function()
		device.fire()
	end)

	refreshAll()
end

function InGameHud:Start()
	if not enabled then
		return
	end
	RaceInfo.start()
end

return InGameHud
