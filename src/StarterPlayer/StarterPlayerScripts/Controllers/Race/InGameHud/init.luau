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
local InputMode = Import("InputMode")
local Keybinds = Import("Keybinds")
local UIAnim = Import("UIAnim")
local UiSound = Import("UiSound")
local UI = Import("UI")
local PlayerState = Import("PlayerState")
local Transitions = Import("Transitions")
local Network = require(ReplicatedStorage.Scripts.Network)
local Enums = require(ReplicatedStorage.Scripts.Enums)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local TutorialConfig = require(ReplicatedStorage.Config.TutorialConfig)

local RaceInfo = require(script:WaitForChild("RaceInfo"))
local AbilitySlots = require(script:WaitForChild("AbilitySlots"))
local TouchControls = require(script:WaitForChild("TouchControls"))

local InGameHud = {}

local player = Players.LocalPlayer

-- RaceInfoHud doubles as the "unified HUD is authored here" sentinel the retired drivers check.
local SENTINEL = "RaceInfoHud"
local DISPLAY_SECTIONS = { "RaceInfoHud", "SeriesTop", "AbilityBar", "MiniLeaderboard" } -- shown while a kart is held
-- Match-only sections: hidden in the training area even with a kart held (you drive there to test
-- abilities, not race, so the lap/timer panel + leaderboard would be meaningless). AbilityBar stays.
local MATCH_ONLY_SECTIONS = { RaceInfoHud = true, MiniLeaderboard = true, Top = true }
-- One more condition on top of that, for the two sections a SERIES rearranges: the plate is dealt only
-- in one (and only for the phases it has something to say in), and the mini leaderboard stands down
-- while it is, because the plate is the board in that mode -- every side, its place and its laps.
local SECTION_GATE: { [string]: () -> boolean } = {
	Top = RaceInfo.seriesWanted,
	MiniLeaderboard = function()
		return not RaceInfo.seriesActive()
	end,
}
-- ...and only from Loading on — the beat the ability picker leaves and the camera hands over to the kart,
-- so the HUD assembles around the player while the flag marshal walks out rather than appearing under the
-- 3-2-1. NOT Selection: the kart already exists there, and the HUD would sit behind the picker.
-- PostRace hides them for the results/podium.
local RACE_ACTIVE_PHASES = {
	[Enums.Phase.Loading] = true,
	[Enums.Phase.Countdown] = true,
	[Enums.Phase.Racing] = true,
}
-- The HUD ASSEMBLES rather than appearing: each section waits its turn, in the order it matters to the
-- player, so the race opens with the loadout you just picked flying up first and the rest building around
-- it. LEAD holds the whole thing off until the ability picker has sunk away and the chase camera is
-- swinging in behind the kart — landing it on the frame the phase flips just looks like a repaint.
-- Sections not listed enter last, with the tail of the cascade. TouchControls reads the lead off ctx so
-- the phone pad joins the same assembly instead of arriving on its own.
-- The bottom edge (ability bar + touch pad) travels as one, then the panels build in around it.
local ENTER_ORDER = { AbilityBar = 0, MobileControls = 0, RaceInfoHud = 1, Top = 1, MiniLeaderboard = 2, KeybindHints = 3 }
local ENTER_LEAD = 0.45
local ENTER_STEP = 0.22 -- long enough that each section is its own beat, not one blur of motion
-- LOW-frequency springs: the panels glide into place over roughly a second instead of snapping, which is
-- the whole point of the entrance — you're meant to watch the HUD build. UIAnim's POP ({0.5, 4.4}) is for
-- menus you've just clicked open and is far too quick to read here. The ability bar gets the looser of
-- the two (less damping = a bigger settle) because it's the payoff: the loadout you just picked.
local ENTER_SPRING = { 0.62, 2.3 }
local HERO_SPRING = { 0.5, 2.5 }
local ENTER_SCALE = 0.9 -- panels come in slightly small, so they arrive with weight
local ENTER_TILT = 3 -- degrees, side-entering panels only: a horizontal fly-in swings square as it lands
local ENTER_FADE = 0.38 -- stretched to cover the travel; the default 0.18 is solid before it's arrived
-- Cue per section as it lands, pitched up the cascade — the assembly is worth hearing. 0 silences it.
local ENTER_CUE_VOLUME = 0.16
-- Sections whose CONTENTS cascade once the panel itself has landed (lap/timer, the three legend rows):
-- a panel that arrives fully drawn reads as a screenshot sliding in, one that fills reads as built.
local ENTER_CASCADE = { RaceInfoHud = true, KeybindHints = true, Top = true }
local CASCADE_LEAD = 0.14
local CASCADE_GAP = 0.07
local CASCADE_SCALE = 0.84

local function enterDelay(name: string): number
	return ENTER_LEAD + ENTER_STEP * (ENTER_ORDER[name] or #DISPLAY_SECTIONS)
end

-- Which screen edge a section belongs to, and the offset that parks it just off that edge.
--
-- Worked out from the AUTHORED Position/Size/AnchorPoint in SCALE space, never from AbsolutePosition:
-- these frames spend nearly all of their life hidden, and a hidden GuiObject's absolute geometry is
-- stale (measured: RaceInfoHud reports a negative Y while parked at its home position). The chosen edge
-- is the one CHEAPEST to clear — the panel leaves and returns the way it is pinned, so the leaderboard
-- flies in off the right rail and the lap panel drops from the top, instead of everything sliding up
-- from the bottom like one sheet.
local EDGE_VEC = {
	up = Vector2.new(0, -1),
	down = Vector2.new(0, 1),
	left = Vector2.new(-1, 0),
	right = Vector2.new(1, 0),
}
local EDGES = { "up", "down", "left", "right" } -- fixed order so a tie always resolves the same way
-- Override where the geometry's answer isn't the design's: the legend is part of the left rail, and its
-- corner is a hair closer to the bottom — which had it climbing in underneath the ability bar.
local ENTER_EDGE = { KeybindHints = "left" }
local ENTER_MARGIN = 26 -- extra px, so a shadow or stroke clears the edge too
local ENTER_MAX = 0.42 -- never travel more than this fraction of the viewport

local function enterOffset(f: GuiObject): Vector2
	local cam = Workspace.CurrentCamera
	local view = if cam then cam.ViewportSize else Vector2.new(1280, 720)
	local vx, vy = math.max(view.X, 1), math.max(view.Y, 1)
	local w = f.Size.X.Scale + f.Size.X.Offset / vx
	local h = f.Size.Y.Scale + f.Size.Y.Offset / vy
	local cx = f.Position.X.Scale + f.Position.X.Offset / vx + (0.5 - f.AnchorPoint.X) * w
	local cy = f.Position.Y.Scale + f.Position.Y.Offset / vy + (0.5 - f.AnchorPoint.Y) * h
	-- Travel to sit fully off each edge = the gap to it, plus the section's own span on that axis.
	local cost = {
		up = (cy - h / 2 + h) * vy,
		down = (1 - cy - h / 2 + h) * vy,
		left = (cx - w / 2 + w) * vx,
		right = (1 - cx - w / 2 + w) * vx,
	}
	local edge = ENTER_EDGE[f.Name]
	if not edge then
		edge = EDGES[1]
		for _, name in EDGES do
			if cost[name] < cost[edge] then
				edge = name
			end
		end
	end
	local span = if edge == "left" or edge == "right" then vx else vy
	return EDGE_VEC[edge] * math.min(math.max(cost[edge], 0) + ENTER_MARGIN, span * ENTER_MAX)
end

local function isSideEntry(offset: Vector2): boolean
	return math.abs(offset.X) > math.abs(offset.Y)
end

-- NOTHING here takes the shared viewport fit. RaceInfoHud / MiniLeaderboard / KeybindHints used to,
-- back when they were plain Scale boxes; they each carry a Width-dominant UIAspectRatioConstraint now,
-- which already makes their footprint a constant fraction of the screen. Fitting on top of that is the
-- double-scale this file excludes the control clusters for (docs/responsive-ui.md), and it lands hardest
-- on phones: the fit bottoms out at its 0.65 clamp there, so the lap/timer block and the leaderboard
-- rendered a third smaller on the device with the least room to read them. The aspect constraints are
-- all they need; nothing binds them.

-- StarterGui is always populated at load, so this presence check is race-free (same guard the retired
-- MobileHud / RaceHUDController / MatchHudController use to stand down).
local function hudAuthored(): boolean
	return StarterGui:FindFirstChild(SENTINEL, true) ~= nil
end

-- The DEVICE, not just the live mode. The mode follows the last input, so a phone player who taps a
-- key (or Studio's emulator, where the kart is still driven from the keyboard) flips to `keyboard` and
-- everything gated on this starts offering keys the hardware has not got — the ability cards put their
-- Q/E/R badges back mid-race. The layout a device gets cannot change because of one keypress.
local function isTouchLayout(): boolean
	return InputMode.isTouch() or InputMode.isTouchDevice()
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

-- The view row names the state the key takes you TO, not the one you are in: a legend reading "First
-- Person" while you are already in it is naming what the key undoes. Same attribute KartCamera reads,
-- same rule (absent = third).
local VIEW_PREF = "Setting_CameraView"

local function viewTitle(): string
	return if player:GetAttribute(VIEW_PREF) == "first" then "Third Person" else "First Person"
end

-- PC / console keybind legend: the non-obvious action keys (WASD steering is omitted — everyone knows
-- it). Each authored row (named for its action) carries a Keybind chip + a Title; this fills both from
-- the live bind for the ACTIVE device, so a controller shows R1/L3/B and a keyboard shows SHIFT/CTRL/V.
-- Visibility is owned by applyVisibility (kart held + non-touch + the Control Hints setting).
--
-- `pad` rows are the CONSOLE-only extras. A keyboard player can see their hands and knows where WASD
-- and the action keys are; a pad player has every control under a thumb they can't look at, so the
-- pedals and the stick clicks are worth naming too. The legend grows upward to fit (rowMetrics).
-- `kbd` is the mirror: an action with no pad bind at all, whose chip would otherwise read as unbound.
-- Is drift theirs to use right now? The tutorial withholds it for its first rounds
-- (TutorialConfig.DriftFromRound) and stamps the kart, and a legend naming a key that does nothing is
-- worse than no legend at all. Read on demand, never per frame: refresh() is edge-driven below.
local function driftWithheld(): boolean
	local own = MatchScene.findByOwner(player.UserId)
	return own ~= nil
		and TutorialConfig.driftWithheld(
			own:GetAttribute(TutorialConfig.DRIFT_LOCK_ATTR) == true, InputMode.isTouch())
end

local KEYBIND_ROWS = {
	{ row = "FirstPerson", action = "cameraView", titleFn = viewTitle, kbd = true },
	{ row = "Drift", action = "drift", title = "Drift", gate = function() return not driftWithheld() end },
	{ row = "Accelerate", action = "throttle", title = "Accelerate", pad = true },
	{ row = "LookBehind", action = "lookBehind", title = "Look Behind" },
}

-- The legend is authored for three rows: each is ROW_H of the frame's height with ROW_PAD between, and
-- the frame's own height comes off its width through a 1.2 aspect constraint. Adding the console rows
-- keeps every row exactly the size the designer drew and makes the FRAME taller instead (it is anchored
-- bottom-left, so it grows up the rail rather than under the ability bar) — hence the aspect, the row
-- heights and the list padding all divide by the same factor.
local HINT_ROW_H = 0.22
local HINT_ROW_PAD = 0.08
local HINT_BASE_ROWS = 3
local HINT_BASE_ASPECT = 1.2

local function hintBlock(n: number): number
	return n * HINT_ROW_H + math.max(n - 1, 0) * HINT_ROW_PAD
end

-- Settings > Interface > Control Hints. Opt-out, so a player who has never opened settings still gets
-- taught the keys; absent means on, like every other opt-out pref.
local HINTS_PREF = "Setting_ControlHints"

local function hintsWanted(): boolean
	return player:GetAttribute(HINTS_PREF) ~= false
end

-- Touch has no legend of its own (the pad IS the legend), so a touch session falls back to keyboard
-- glyphs — but applyVisibility hides the whole frame there anyway.
local function hintDevice(): string
	return if InputMode.isGamepad() then "gamepad" else "keyboard"
end

-- Written out (SHIFT / R2 / L2 / R1 / R3) rather than drawn as a glyph or the engine's button artwork.
-- Those are tiny at chip size, and the pad rows here are all triggers, shoulders and stick clicks --
-- whose names are the SAME on every pad, unlike the face cluster where ✕○□△ vs ABXY diverge.
local function hintKeyLabel(action: string, device: string): string
	return Keybinds.keyLabel(action, device)
end

local function bindConsoleHints(find: (string) -> Instance?, kart: any?)
	local frame = find("KeybindHints")
	if not frame then
		return
	end
	-- A row is authored as <Row>{ wrapper{ Keybind, Title }, art… } — the wrapper is `Main` on the
	-- current design and `Base` on the older one. Reaching past it by name keeps both readable.
	local function contentOf(row: Instance): Instance
		return row:FindFirstChild("Base") or row:FindFirstChild("Main") or row
	end

	local function setLabels(row: Instance?, keyText: string, title: string)
		if not row then
			return
		end
		local base = contentOf(row)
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
			-- The row's Title is a bare TextLabel on this legend and a Frame of labels on the older one, so
			-- paint the node itself as well as its descendants -- the walk alone never touched this design.
			if titleFrame:IsA("TextLabel") then
				titleFrame.Text = title
			end
			for _, d in titleFrame:GetDescendants() do
				if d:IsA("TextLabel") then
					d.Text = title
				end
			end
		end
	end
	-- Re-fit the frame around however many rows the active device shows, keeping each row's drawn size.
	local aspect = frame:FindFirstChildOfClass("UIAspectRatioConstraint")
	local layout = frame:FindFirstChildOfClass("UIListLayout")
	local function rowMetrics(count: number)
		local factor = hintBlock(count) / hintBlock(HINT_BASE_ROWS)
		if aspect then
			aspect.AspectRatio = HINT_BASE_ASPECT / factor
		end
		if layout then
			layout.Padding = UDim.new(HINT_ROW_PAD / factor, 0)
		end
		return HINT_ROW_H / factor
	end

	-- A row the legend has dropped (Reverse) still ships in the art, and nothing below ever touches a
	-- frame no entry names -- so it would sit there wearing the designer's placeholder for the session.
	local listed: { [string]: true } = {}
	for _, r in KEYBIND_ROWS do
		listed[r.row] = true
	end
	for _, ch in frame:GetChildren() do
		if ch:IsA("GuiObject") and not listed[ch.Name] then
			ch.Visible = false
		end
	end

	local function rowShown(r: any, pad: boolean): boolean
		if r.gate and not r.gate() then
			return false
		end
		return (r.pad ~= true or pad) and (r.kbd ~= true or not pad)
	end

	local function refresh()
		local device = hintDevice()
		local pad = device == "gamepad"
		local count = 0
		for _, r in KEYBIND_ROWS do
			if rowShown(r, pad) then
				count += 1
			end
		end
		local rowH = rowMetrics(count)
		local order = 0
		for _, r in KEYBIND_ROWS do
			local row = frame:FindFirstChild(r.row)
			local on = rowShown(r, pad)
			if row and row:IsA("GuiObject") then
				row.Visible = on
				if on then
					order += 1
					row.LayoutOrder = order -- every authored row ships LayoutOrder 1; the list order is ours
					row.Size = UDim2.new(row.Size.X.Scale, row.Size.X.Offset, rowH, 0)
				end
			end
			if not on then
				continue
			end
			setLabels(row, hintKeyLabel(r.action, device), if r.titleFn then r.titleFn() else r.title)
		end
	end
	refresh()

	-- The legend re-fits around however many rows are showing, so a gate that moves has to re-run it.
	-- Edge-driven off the kart's own stamp: the row count only changes when a round hands drift over,
	-- and the kart is rebuilt between rounds so the watch follows it.
	if kart then
		local driftConn: RBXScriptConnection? = nil
		local function watchDrift()
			if driftConn then
				driftConn:Disconnect()
				driftConn = nil
			end
			local own = MatchScene.findByOwner(player.UserId)
			if own then
				driftConn = own:GetAttributeChangedSignal(TutorialConfig.DRIFT_LOCK_ATTR):Connect(refresh)
			end
			refresh()
		end
		kart.subscribe(watchDrift)
		watchDrift()
	end

	-- Light a row while its key is ACTUALLY held. The legend was a static list you had to read and match
	-- up yourself; reacting to the real bind teaches it instead, and doubles as a check that the hint
	-- being shown is the key that fires. Read off Keybinds, so a rebind follows automatically.
	local function chipFor(rowName: string): GuiObject?
		local row = frame:FindFirstChild(rowName)
		local chip = row and contentOf(row):FindFirstChild("Keybind")
		return if chip and chip:IsA("GuiObject") then chip else nil
	end

	-- The chip's glyph, taken as the child that CARRIES the text rather than by name: it is a bare
	-- TextLabel on some rows and a Shadow + label pair inside a wrapper on others, and scaling the
	-- wrapper is what keeps the drop shadow locked to the letter it belongs to.
	local function glyphOf(chip: GuiObject): GuiObject?
		for _, child in chip:GetChildren() do
			if child:IsA("TextLabel") then
				return child
			end
			if child:IsA("GuiObject") and child:FindFirstChildWhichIsA("TextLabel", true) then
				return child
			end
		end
		return nil
	end

	-- UIAnim.flash hangs its own UIStroke on the chip, whose authored corners sit on its Outer/Main
	-- children — without one of its own the lit rim draws as a square around a rounded key.
	local function roundChip(chip: GuiObject)
		if chip:FindFirstChildOfClass("UICorner") then
			return
		end
		local inner = chip:FindFirstChild("Main")
		local authored = inner and inner:FindFirstChildOfClass("UICorner")
		local corner = Instance.new("UICorner")
		if authored then
			corner.CornerRadius = authored.CornerRadius
		end
		corner.Parent = chip
	end

	-- Which bind table an input belongs to. Drift and Brake are HELD, not tapped, so the chip stays lit
	-- for the duration rather than blinking once and going dark while the action is still happening.
	local function deviceOfInput(input: InputObject): string?
		if input.UserInputType == Enum.UserInputType.Keyboard then
			return "keyboard"
		elseif string.sub(input.UserInputType.Name, 1, 7) == "Gamepad" then
			return "gamepad" -- the legend already shows pad glyphs here; it should react to them too
		end
		return nil
	end

	local function rowForInput(input: InputObject): string?
		local device = deviceOfInput(input)
		if not device then
			return nil
		end
		for _, r in KEYBIND_ROWS do
			for _, key in Keybinds.get(r.action, device) do
				if key == input.KeyCode then
					return r.row
				end
			end
		end
		return nil
	end

	local HELD_TINT = Color3.fromRGB(255, 225, 130)
	local HELD_CHIP = 1.16 -- both are multipliers of the authored UIScale on the chip, so the viewport
	local HELD_GLYPH = 1.12 -- fit HudScale publishes as _hudBase still composes underneath

	-- Held, not tapped: the chip and its glyph HOLD their bigger size for as long as the key is down
	-- rather than punching once, so the legend tracks the action instead of the keystroke.
	local function setHeld(rowName: string?, held: boolean)
		local chip = if rowName then chipFor(rowName) else nil
		if not chip then
			return
		end
		UIAnim.scaleTo(chip, if held then HELD_CHIP else 1)
		local glyph = glyphOf(chip)
		if glyph then
			UIAnim.scaleTo(glyph, if held then HELD_GLYPH else 1)
		end
		if held then
			roundChip(chip)
			UIAnim.flash(chip, HELD_TINT)
		end
	end

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then
			return
		end
		setHeld(rowForInput(input), true)
	end)
	-- Not gated on `processed`: a press that began un-processed must always be released, or a chip
	-- stays lit for the rest of the race.
	UserInputService.InputEnded:Connect(function(input)
		setHeld(rowForInput(input), false)
	end)
	Keybinds.onChanged(refresh)
	player:GetAttributeChangedSignal(VIEW_PREF):Connect(refresh) -- the view row's title IS the state
	-- Swap the whole legend keyboard<->gamepad the moment the player picks up / plugs in a controller.
	InputMode.changed(refresh)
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

	-- The sentinel above only proves MATCHUI arrived. The rest of the HUD is split across a SECOND
	-- container (SharedUI: the ability bar, the touch pad, the keybind legend) which replicates
	-- independently — so a plain FindFirstChild here loses a race we never had to run, and the section
	-- that lost it disabled itself for the whole session ("AbilityBar missing; ability row disabled").
	-- One shared deadline, not a timeout each: a missing section must not cost 10s per name.
	local SECTIONS_DEADLINE = 10
	local function awaitSections(names: { string })
		local deadline = os.clock() + SECTIONS_DEADLINE
		for _, name in names do
			if not playerGui:FindFirstChild(name, true) then
				UI.wait(name, math.max(0, deadline - os.clock()))
			end
		end
	end
	awaitSections({ "AbilityBar", "MiniLeaderboard", "MobileControls", "MobileSteer", "MobileJoystick", "KeybindHints" })

	-- Raw name first, the UI registry second. A section is normally found by its own name, but one whose
	-- name is too generic to search for (the series plate is authored `Top`, and a bare "Top" finds the
	-- ranked modal's) is addressed by a registry PATH instead -- see UI.DEEP.
	local function find(name: string): Instance?
		return playerGui:FindFirstChild(name, true) or UI.get(name)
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
		-- Same for the end screen, which owns the whole screen through PostRace: `raceActive` covers the
		-- normal path, but a kart respawn or a device flip re-evaluates this and must not deal the HUD
		-- back in over the results.
		if UI.contextActive("results") then
			return false
		end
		-- The zone is the authority on whether the player is driving AT ALL, and it has to be checked
		-- separately from the two conditions below: both can lie on the way back to the lobby. A kart
		-- model can outlive the match client-side (streaming, a late despawn), and `raceActive` only
		-- moves when a RoundPhase arrives — leaving mid-race never sends one, so it stays true. Either
		-- one alone leaves the whole driving HUD sitting over the lobby.
		if not PlayerState.isKarting() then
			return false
		end
		-- ...and the zone alone is not enough while the showroom is up. The garage opened from training
		-- keeps the Training zone (it outranks Garage), so the whole driving HUD — ability cards, touch
		-- pad, keybind hints — stayed dealt over the podium, and the cards were live.
		if PlayerState.isShowroom() then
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
		enterDelay = enterDelay,
		enterSpring = ENTER_SPRING,
		enterOffset = enterOffset, -- so the touch pad flies in off the same edge maths as everything else
	}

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
	local abilityFrame = find("AbilityBar") :: GuiObject?

	-- SPECTATE — the same sections, reading the WATCHED racer instead of us: lap/clock/standings off the
	-- kart + scene attributes (RaceInfo), the rack off the kart's stamped loadout (AbilitySlots.setMirror).
	-- The row also leaves bottom-centre, which belongs to the spectate bar, and a rack you cannot cast
	-- must not sit where your own one does. UIAnim caches an authored home the first time it animates a
	-- node and springs entrances back to it, so the move has to update that cache too.
	local SPECTATE_BAR_POS = UDim2.fromScale(0.145, 0.9648)
	local abilityHome: UDim2? = nil
	local function placeAbilityBar(watching: boolean)
		if not abilityFrame then
			return
		end
		abilityHome = abilityHome or abilityFrame.Position
		local want = if watching then SPECTATE_BAR_POS else abilityHome
		if abilityFrame.Position ~= want then
			abilityFrame.Position = want
			abilityFrame:SetAttribute("_uiAnimHome", want)
		end
	end

	-- The retract, still vertical and still snappy: it only runs on the way out of a race, where the
	-- point is to be gone before the results screen draws, not to be admired.
	-- The plate travels FURTHER than the lap block it replaces: it is the widest thing on the top edge,
	-- and a short retract on something that size reads as a flicker rather than as leaving.
	local SECTION_DROP = { RaceInfoHud = -95, Top = -140, MiniLeaderboard = 85, KeybindHints = 85, AbilityBar = 90 }
	-- No opacity ramp on the ability bar: a tree fade walks the subtree writing transparency, and the
	-- cards drive their own (the cooldown veil, the ready glow) — it would capture a mid-cooldown value
	-- as the card's "authored" one and restore it on close. Motion without opacity is what these need.
	local SLIDE_ONLY_SECTIONS = { AbilityBar = true }

	-- Cascade a landed panel's contents top-to-bottom. Sorted on ABSOLUTE position, not GetChildren order
	-- (which is authoring order — the legend's rows come back Drift, Brake, LookBehind interleaved with
	-- its constraints) and read after CASCADE_LEAD, by which point the panel is on screen and laid out.
	local function cascade(f: GuiObject)
		local kids: { GuiObject } = {}
		for _, c in f:GetChildren() do
			if c:IsA("GuiObject") and c.Visible then -- the legend parks its console-only rows hidden
				table.insert(kids, c)
			end
		end
		if #kids < 2 then
			return
		end
		table.sort(kids, function(a, b)
			local pa, pb = a.AbsolutePosition, b.AbsolutePosition
			if math.abs(pa.Y - pb.Y) > 2 then
				return pa.Y < pb.Y
			end
			return pa.X < pb.X
		end)
		UIAnim.staggerIn(kids, CASCADE_GAP, { scale = CASCADE_SCALE, preset = ENTER_SPRING })
	end

	local function playEntrance(f: GuiObject)
		f.Visible = true
		local hero = SLIDE_ONLY_SECTIONS[f.Name] == true
		local offset = enterOffset(f)
		UIAnim.slideIn(f, offset, {
			skipFade = hero,
			preset = if hero then HERO_SPRING else ENTER_SPRING,
			scale = ENTER_SCALE,
			-- Sign follows the travel: a panel coming from the right leans in from the right.
			rotate = if isSideEntry(offset) then ENTER_TILT * math.sign(offset.X) else nil,
			fadeTime = ENTER_FADE,
		})
		-- The bar arrives empty and deals its cards in as it flies, so the loadout reads card by card.
		if hero then
			AbilitySlots.dealIn()
		end
		if ENTER_CASCADE[f.Name] then
			task.delay(CASCADE_LEAD, function()
				if f.Visible and f.Parent then
					cascade(f)
				end
			end)
		end
		if ENTER_CUE_VOLUME > 0 then
			UiSound.play(UiSound.TICK, ENTER_CUE_VOLUME, 1.15 + 0.1 * (ENTER_ORDER[f.Name] or 0))
		end
	end

	-- applyVisibility re-runs on every device / kart / zone / phase poke, so drive the motion off the
	-- CHANGE: replaying the entrance on each poke would leave the HUD twitching. The first call has no
	-- previous state and snaps, so booting into a match doesn't play a retract nobody asked for.
	local shown: { [GuiObject]: boolean } = {}
	-- Bumped on every transition, so a section told to hide while still waiting its turn never flies in
	-- afterwards (leaving mid-countdown, the garage opening over training).
	local entryToken: { [GuiObject]: number } = {}
	-- A section is hidden between races, never rebuilt, so it comes back wearing whatever the last one
	-- left on it — a stale lap count, a clock still red from the final seconds, a card mid-cooldown.
	-- Each driver repaints itself from live state here, BEFORE the entrance plays, so the panel that
	-- flies in is already the one the player should be reading.
	local SECTION_RESET: { [string]: () -> () } = {
		RaceInfoHud = RaceInfo.reset,
		MiniLeaderboard = RaceInfo.reset, -- one driver, two sections; repainting twice costs nothing
		Top = RaceInfo.reset, -- ...three, now: the series plate is painted by the same driver
		AbilityBar = AbilitySlots.reset,
	}

	local function setSection(f: GuiObject, visible: boolean)
		if shown[f] == visible then
			-- The `results` blanking snapshots whatever is still on screen when the race ends and hands it
			-- BACK when it clears — and these panels animate out, so they are captured mid-retract and
			-- switched on again over the lobby while our bookkeeping already reads "down". Correct the
			-- drift rather than trusting it.
			if not visible and f.Visible then
				f.Visible = false
			end
			return
		end
		local first = shown[f] == nil
		shown[f] = visible
		entryToken[f] = (entryToken[f] or 0) + 1
		local reset = if visible then SECTION_RESET[f.Name] else nil
		if reset then
			reset()
		end
		if first then
			f.Visible = visible
			return
		end
		if visible then
			local token = entryToken[f]
			f.Visible = false -- held off screen for its turn rather than sitting there un-animated
			task.delay(enterDelay(f.Name), function()
				if shown[f] and entryToken[f] == token and f.Parent then
					playEntrance(f)
				end
			end)
		elseif SLIDE_ONLY_SECTIONS[f.Name] then
			f.Visible = false
		else
			UIAnim.sinkOut(f, SECTION_DROP[f.Name] or 28)
		end
	end

	-- THE RACK ON THE PAD. In Stick Only the joystick takes the pedals, which frees the two button slots
	-- the designer drew the ability cards into — so there the loadout lives beside the drift button,
	-- under the thumb that is already there, and the bottom-centre bar stands down. Never while
	-- spectating: the pad is down (no kart), and the mirrored rack belongs on the bar.
	local function padRack(driving: boolean, watching: boolean): boolean
		return driving and not watching and isTouchLayout() and TouchControls.steerMode() == "stick"
	end

	local function applyVisibility()
		local driving = hudActive()
		local watchedId = MatchLayer.spectatedOwner(player)
		local watching = watchedId ~= nil
		local onPad = padRack(driving, watching)
		AbilitySlots.setLayout(onPad)
		-- Point the row at their rack BEFORE the section is dealt in: the entrance repaints from whatever
		-- the driver currently reads, so a late swap deals our own cards and corrects a frame later.
		AbilitySlots.setMirror(watchedId)
		placeAbilityBar(watching)
		local raceOnly = watching or (hasKart() and raceActive and not PlayerState.isTraining())
		for _, f in displayFrames do
			-- Lap/timer + leaderboard: real race only, or the race we're watching. Everything else (the
			-- ability bar): the driving HUD, plus the mirrored rack while spectating — unless the cards
			-- have moved onto the touch pad, where the bar would be the same loadout drawn twice.
			local want = if MATCH_ONLY_SECTIONS[f.Name] then raceOnly else (driving or watching)
			local gate = SECTION_GATE[f.Name]
			if gate and not gate() then
				want = false
			end
			setSection(f, want and not (onPad and f.Name == "AbilityBar"))
		end
		if keybindFrame then
			setSection(keybindFrame, driving and not isTouchLayout() and hintsWanted())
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
	-- Its own signal, not PlayerState.Changed: opening the garage from training moves no zone.
	PlayerState.ShowroomChanged:Connect(refreshAll)
	-- Entering spectate, cycling to another racer, and the match ending under us all land as these two
	-- attributes (the server owns both), so they are the whole spectate half of the composite.
	player:GetAttributeChangedSignal(HINTS_PREF):Connect(refreshAll)
	-- Settings > Controls (and the bare dev override TouchControls honours): the steer layout decides
	-- which rack the ability cards live on, so it is an input to this composite as well as to the pad.
	player:GetAttributeChangedSignal(TouchControls.SETTING_ATTR):Connect(refreshAll)
	player:GetAttributeChangedSignal("SteerMode"):Connect(refreshAll)
	player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(refreshAll)
	player:GetAttributeChangedSignal(MatchLayer.VIEW_KART_ATTR):Connect(refreshAll)
	-- A context flip is an input to hudActive too, and the end screen's restore pass can put a section
	-- back after we retired it — so re-assert whenever UI re-applies rather than only on our own signals.
	UI.onChanged(refreshAll)
	-- A spectator's series comes off the scene on a poll, not a RoundPhase, so nothing else re-deals the plate.
	RaceInfo.onSeriesWantedChanged(refreshAll)
	PlayerState.Changed:Connect(function()
		-- Drop the phase on the way out of a race, so re-entering can't briefly inherit the last one.
		if not PlayerState.isKarting() then
			raceActive = false
		end
		refreshAll()
	end)
	-- Connected here in Init (before any Start-phase RoundPhaseSyncRequest) so a mid-race join's replayed
	-- RoundPhase is caught. The whole driving HUD drops at PostRace; the lap/timer + board are race-only.
	task.spawn(function()
		Network.onClient("RoundPhase", function(payload)
			if type(payload) == "table" then
				raceActive = RACE_ACTIVE_PHASES[payload.phase] == true
				refreshAll()
			end
		end)
	end)

	-- Audit-only owner: the zone gate in hudActive is the teardown, so there is nothing for an `exit`
	-- to release — but a section still up outside a karting zone is exactly the bug this HUD keeps
	-- having, and the sweep names it instead of leaving it to be noticed in play.
	Transitions.register("InGameHud", {
		-- Spectate belongs here: applyVisibility deliberately keeps RaceInfoHud, MiniLeaderboard and the
		-- ability bar up while watching a racer (it even repositions the bar for it). Leaving the zone out
		-- made the sweep audit this HUD while it was doing its job, so every spectate entry printed a leak
		-- that was not one -- and a warning everyone learns to ignore hides the real ones.
		zones = { Transitions.Zone.Training, Transitions.Zone.Match, Transitions.Zone.Spectate },
		audit = function()
			local up: { string } = {}
			for _, f in displayFrames do
				if f.Visible then
					table.insert(up, f.Name)
				end
			end
			if keybindFrame and keybindFrame.Visible then
				table.insert(up, keybindFrame.Name)
			end
			return if #up > 0 then `sections still visible: {table.concat(up, ", ")}` else nil
		end,
	})

	bindConsoleHints(find, kart)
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

	-- Swap the touch controls / hints whenever the player changes device mid-session — picking up a
	-- phone, plugging in a pad, or flipping MobileHudForce in Studio (InputMode owns all three).
	InputMode.changed(function()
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
