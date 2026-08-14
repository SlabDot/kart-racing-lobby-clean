--@title: TutorialController
--[[@description:
	Draws the first race's coaching. It never says anything. A driver at 130 studs/s cannot read a
	sentence, so the tutorial shows them the control instead:

	  SLOT CUE    pulses the REAL ability card. That card already wears its own key badge, so the
	              pulse is the whole instruction and nothing else is drawn.
	  KEY CUE     a bare glyph, no words, for a few seconds. The server sends a KEYBIND ACTION, never
	              a key — this end resolves it through Keybinds for the player's ACTIVE device, and
	              re-resolves on device change so picking up a pad mid-race can't leave [SHIFT] up.
	  OBJECTIVES  a short standing checklist that ticks off. The only text in the whole tutorial, and
	              the only thing that says what the race is FOR.

	The `text` a payload carries is deliberately DROPPED here rather than trusted, so no config edit or
	server change can put prose back on a racing player's screen.

	WHEN, NOT HOW LONG. Every cue here is a DRIVING cue, so the client gates them on the race PHASE
	(RoundPhase, an event the round already broadcasts) rather than on any timer. One that arrives too
	early is held until its phase starts and dropped if that never comes; leaving those phases takes
	whatever is on screen down. The previous version polled for the ability bar with a wall-clock
	timeout and, on timing out, drew the cue anyway — which put a throttle key cap over the ability
	picker.

	AUTHORED, NOT BUILT. If StarterGui.TutorialUI exists this drives it and touches nothing else; the
	structure it looks for is in docs/tutorial.md. Without it a key cue falls back to a glyph-only
	Notice toast and a slot cue is carried entirely by the card pulse.

	Client-only. Nothing here decides WHEN anything is shown; the server owns that (it is the only side
	that can see the race). ]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Network = Import("Scripts/Network")
local Notice = Import("Notice")
local IconConfig = Import("Config/IconConfig")
local Keybinds = Import("Keybinds")
local InputMode = Import("InputMode")
local UIAnim = Import("UIAnim")
local UiSound = Import("UiSound")
local AbilityHUD = Import("AbilityHUD")
local KeyHint = Import("KeyHint")
local Pointer = Import("Pointer")
local Log = Import("Scripts/Log")
local TutorialConfig = require(game:GetService("ReplicatedStorage").Config:WaitForChild("TutorialConfig"))
local KeybindConfig = require(game:GetService("ReplicatedStorage").Config:WaitForChild("KeybindConfig"))

local TutorialController = {}

local GUI_NAME = "TutorialUI"
local CUE_DEFAULT = 4
-- Keybinds' "no bind on this device" marker. An action bound to a thumbstick or nothing at all has
-- no glyph to teach, so the badge is hidden rather than showing a dash the player can't press.
local UNBOUND = "—"
-- Loud enough to pull the eye back to the glyph, quiet enough not to read as a game event.
local CUE_VOLUME, CUE_PITCH = 0.3, 1.7
local TICK_VOLUME = 0.45
local POP_SETTLE = 0.3

local player = Players.LocalPlayer

local gui: ScreenGui? = nil
local cueFrame: Frame? = nil
local cueKey: TextLabel? = nil
local cueText: TextLabel? = nil
local objectivesFrame: Frame? = nil
local objectiveTemplate: Frame? = nil
local objectiveRows: { Frame } = {}
local bound = false

local cueToken = 0
local liveAction: string? = nil
local cuePulseStop: (() -> ())? = nil
-- Stops the Pointer sitting on a touch control. Held so the cue that raised it can take it down; the
-- ability card's pointer belongs to AbilitySlots and is cleared through AbilityHUD.highlight(nil).
local touchPointStop: (() -> ())? = nil

-- TOUCH: point at the button, because there is no key to name. KeyHint refuses on a phone (it would be
-- drawing a keyboard cap for a keyboard that isn't there), and this is the fallback its header has
-- always promised. The click icon goes ON the control, which is the whole idea behind Pointer — a
-- cursor tapping the gas pedal IS the instruction, where a glyph anywhere else has to be decoded and
-- then mapped onto the screen by a first-timer who is already driving.
-- Returns false when the action has no on-screen control, so the caller can keep falling back.
local function pointAtTouchControl(action: any, seconds: number): boolean
	-- A combo entry may itself be a list ("any one of these"), which names no single control.
	if type(action) ~= "string" then
		return false
	end
	local ok, TouchControls = pcall(Import, "TouchControls")
	local control = if ok and type(TouchControls) == "table" then TouchControls.controlFor(action) else nil
	if not control then
		return false
	end
	if touchPointStop then
		touchPointStop()
	end
	-- CENTRED on the control, not hung off a corner. A corner is right for a menu card, where the icon
	-- has the whole panel to lean into; a driving pedal has screen EDGE on two sides, so an icon at its
	-- top-right corner floats off into the road above the button on a phone — where the pad is a much
	-- larger share of a much smaller screen. In the middle it reads as "tap here" and cannot drift off
	-- the thing it names. Pointer sizes a centred icon to fit the button (INSIDE_MAX).
	local stop = Pointer.attention(control, { place = "center" })
	touchPointStop = stop
	task.delay(seconds, function()
		-- Identity, not a token: `touchPointStop` is only this closure while THIS cue still owns the
		-- pointer. A newer cue replaced it, or a retire cleared it, and either way the expiry of the
		-- one that has already been taken down must not reach through and clear its successor.
		-- isOn as well, because Pointer is a SINGLETON shared with the ability card's highlight
		-- (AbilitySlots raises its own attention): a lesson that starts inside this cue's window owns
		-- the icon now, and stop() ends with a global clear that would take the card's pointer with it.
		if touchPointStop == stop then
			touchPointStop = nil
			if Pointer.isOn(control) then
				stop()
			end
		end
	end)
	Log.printf("[Tutorial/client] touch cue | action=%s -> %s", action, control.Name)
	return true
end

local function clearTouchPoint()
	if touchPointStop then
		touchPointStop()
		touchPointStop = nil
	end
end

-- Resolve the authored panel once. Absent is a supported state, not an error: every channel falls
-- back to Notice so the tutorial ships before the art does.
local function resolve(): boolean
	if bound then
		return gui ~= nil
	end
	bound = true
	local pg = player:FindFirstChildOfClass("PlayerGui")
	local found = pg and pg:FindFirstChild(GUI_NAME)
	if not (found and found:IsA("ScreenGui")) then
		return false
	end
	gui = found :: ScreenGui
	local g = gui :: ScreenGui
	local cue = g:FindFirstChild("Cue")
	if cue and cue:IsA("Frame") then
		cueFrame = cue :: Frame
		cueKey = cue:FindFirstChild("Key", true) :: TextLabel?
		cueText = cue:FindFirstChild("Text", true) :: TextLabel?
		if cueText then
			-- The authored panel still ships a caption slot. Retire it here rather than asking the art to
			-- change, so whatever placeholder it holds never reaches a racing player.
			cueText.Text = ""
			cueText.Visible = false
		end
		cue.Visible = false
	end
	local obj = g:FindFirstChild("Objectives")
	if obj and obj:IsA("Frame") then
		objectivesFrame = obj :: Frame
		local tpl = obj:FindFirstChild("Template")
		if tpl and tpl:IsA("Frame") then
			objectiveTemplate = tpl :: Frame
			tpl.Visible = false
		end
		obj.Visible = false
	end
	return true
end

-- The glyph this player's CURRENT device shows for an action, or "" when there is nothing to press
-- (steering on a stick). A cue with no glyph draws nothing at all rather than a dash or a caption.
local function glyphFor(action: any): string
	if typeof(action) ~= "string" then
		return ""
	end
	local label = Keybinds.keyLabel(action, InputMode.bindDevice())
	return if label == UNBOUND then "" else label
end

local function hideCue(token: number)
	if token ~= cueToken then
		return
	end
	liveAction = nil
	if cuePulseStop then
		cuePulseStop()
		cuePulseStop = nil
	end
	if cueFrame then
		cueFrame.Visible = false
	end
end

-- The race opens with the camera flying in from behind the kart while the HUD deals itself in. A key
-- cap drawn during that lands on a screen the player is not looking at yet, and is gone by the time
-- they are. The AbilityBar going Visible is the honest "the HUD has arrived" signal — it is the last
-- thing to fly in, and it is a fact rather than a guess at how long the move takes on this machine.
-- THE PHASE GATE. Every cue this tutorial draws is a DRIVING cue, so none of them belong over the
-- vote, the ability picker or the results screen. `RoundPhase` is an event the round already
-- broadcasts, so this is never a guess about timing.
--
-- It replaced a poll that watched for the ability bar with a wall-clock timeout and, on timing out,
-- drew the cue ANYWAY — which is exactly how a throttle key cap ended up over the ability picker.
-- A cue that misses its moment is now dropped rather than shown late: a driving instruction that
-- arrives after the moment it described is worse than silence.
local currentPhase: string? = nil
-- Cues waiting for a phase they are allowed in. Each carries its own deadline, so one that never gets
-- its moment expires on its own rather than queueing behind the next.
type Held = { payload: any, deadline: number }
local heldCues: { Held } = {}

local function allowedPhases(payload: any): { string }
	local list = payload and payload.phases
	return if type(list) == "table" and #list > 0 then list else TutorialConfig.CuePhases
end

local function phaseAllows(payload: any): boolean
	local phase = currentPhase
	if not phase then
		return false -- no phase yet: this is the lobby, or the round has not spoken
	end
	return table.find(allowedPhases(payload), phase) ~= nil
end

-- Bumped by EVERY key cue, so anything still held knows it has been superseded.
local keyToken = 0

local drawCue -- forward declared: the phase watcher below flushes through it

-- Take down whatever is ON SCREEN. Called when the race leaves the phases a cue was allowed in, so a
-- key cap cannot survive into the results.
--
-- It does NOT touch the held queue. Entering a disallowed phase is the normal road to an allowed one
-- — Selection and Loading both sit between the cue being fired and the countdown it is meant for —
-- so clearing the queue here threw away the grid cue on its way to the grid. Held cues expire on
-- their own deadlines and nothing else may drop them.
local function retireAll()
	keyToken += 1
	KeyHint.hide()
	clearTouchPoint()
	AbilityHUD.highlight(nil)
end

local function onPhase(payload: any)
	local phase = if type(payload) == "table" then payload.phase else nil
	if type(phase) ~= "string" or phase == currentPhase then
		return
	end
	currentPhase = phase
	Log.printf("[Tutorial/client] phase = %s (%d held)", phase, #heldCues)
	local now = os.clock()
	local keep: { Held } = {}
	local flush: { any } = {}
	for _, held in heldCues do
		if now > held.deadline then
			Log.printf("[Tutorial/client] held cue %s EXPIRED before its phase",
				tostring(held.payload.id))
		elseif phaseAllows(held.payload) then
			table.insert(flush, held.payload)
		else
			table.insert(keep, held)
		end
	end
	heldCues = keep
	for _, p in flush do
		drawCue(p)
	end
	-- Left every phase a driving cue is allowed in (the race ended, or we are back in a menu).
	if not table.find(TutorialConfig.CuePhases, phase) then
		retireAll()
	end
end

function drawCue(payload: any)
	keyToken += 1
	-- THE SHOWCASE: point at the real ability card and stop there. The card carries its own key badge,
	-- so a second glyph elsewhere on screen would be the same lesson competing with itself. The pulse
	-- holds until the next cue moves it or a slotless one clears it — the server sends one of those
	-- when the lesson sequence finishes, so it can never be left lit.
	if payload.slot ~= nil or payload.clearHud == true then
		local slot = tonumber(payload.slot)
		Log.printf("[Tutorial/client] card cue | slot=%s", tostring(slot))
		AbilityHUD.highlight(slot)
		if slot then
			UiSound.play(UiSound.TICK, CUE_VOLUME, CUE_PITCH)
			-- ...AND THE BUTTON, on a device that has one. The card pulse says WHICH ability; it cannot
			-- say WHICH KEY, and a first-timer who has never pressed one does not read the badge on a
			-- card they are seeing for the first time while driving. This used to be left to the badge
			-- alone on the grounds that two things asking for the eye is how a screen stops being read —
			-- true of two things saying the same thing, which these are not: the pulse points, the cap
			-- presses itself. On touch there is no key and the card IS the button, so the pulse (with
			-- Pointer's click icon, raised by AbilitySlots) is already the whole instruction.
			-- press, not show: an ability fires on the keystroke and does nothing while held, and the
			-- cap's animation is what a first-timer copies.
			if TutorialConfig.ShowSlotKeyCue ~= false then
				KeyHint.press(KeybindConfig.abilityAction(slot), tonumber(payload.duration) or CUE_DEFAULT)
			end
		end
		return
	end

	-- payload.text is ignored on purpose (see the header): a cue is a key or it is nothing.
	-- A COMBO (rocket start: handbrake + gas) goes straight to KeyHint, which is the only channel that
	-- can draw two keys held together. There is no authored or toast fallback for one — a device that
	-- cannot show it has nothing useful to say instead.
	if type(payload.actions) == "table" and #payload.actions > 0 then
		local duration = tonumber(payload.duration) or CUE_DEFAULT
		if KeyHint.show(payload.actions, duration, payload.release, payload.next) then
			UiSound.play(UiSound.TICK, CUE_VOLUME, CUE_PITCH)
		elseif pointAtTouchControl(payload.actions[1], duration) then
			-- A phone cannot draw two keys held together, but the FIRST one is the one that matters:
			-- every combo here is "hold this, then that", and the pedal is where the hold starts.
			UiSound.play(UiSound.TICK, CUE_VOLUME, CUE_PITCH)
		else
			-- Not table.concat: an entry may be a nested "any one of these" group, and concat throws
			-- on a table. The signature KeyHint logs is the readable one anyway.
			Log.printf("[Tutorial/client] combo cue DROPPED on %s", InputMode.bindDevice())
		end
		return
	end

	local glyph = glyphFor(payload.action)
	if #glyph == 0 then
		-- The action has no bind on this device, so there is nothing to teach. Logged because from the
		-- outside it looks identical to the cue never arriving.
		Log.printf("[Tutorial/client] key cue DROPPED | action=%s has no bind on %s",
			tostring(payload.action), InputMode.bindDevice())
		return
	end
	local duration = tonumber(payload.duration) or CUE_DEFAULT
	Log.printf("[Tutorial/client] key cue | action=%s glyph=%s dur=%s",
		tostring(payload.action), glyph, tostring(duration))

	-- THE KEY CAP IS THE CUE, ahead of the authored panel rather than behind it. It presses and HOLDS
	-- itself, so the animation carries what a static glyph cannot — drift is held down, and no amount
	-- of authored art says that. Preferring it also removes a silent failure: a TutorialUI whose Cue
	-- frame exists but is still placeholder art used to win this branch and show the player nothing.
	if KeyHint.show(payload.action, duration) then
		UiSound.play(UiSound.TICK, CUE_VOLUME, CUE_PITCH)
		return
	end
	-- TOUCH FIRST, ahead of both fallbacks below. They draw `glyph`, and on a phone that glyph is
	-- Keybinds' "⊙" — a marker meaning "this action has a touch control somewhere", which as an
	-- instruction to a first-timer is a dot with no address. The control it is talking about is on
	-- screen; point at that instead.
	if pointAtTouchControl(payload.action, duration) then
		UiSound.play(UiSound.TICK, CUE_VOLUME, CUE_PITCH)
		return
	end
	-- No key on this device (steering on a stick) and no button to point at: the authored panel if
	-- there is one, else a glyph toast.
	if not (cueFrame and cueKey) then
		Notice.flash(glyph, { duration = duration, icon = IconConfig.KART })
		UiSound.play(UiSound.TICK, CUE_VOLUME, CUE_PITCH)
		return
	end
	cueToken += 1
	local token = cueToken
	liveAction = payload.action
	local key = cueKey :: TextLabel
	key.Text = glyph
	local holder = key.Parent
	if holder and holder:IsA("GuiObject") then
		holder.Visible = true
	end
	local frame = cueFrame :: Frame
	frame.Visible = true
	if cuePulseStop then
		cuePulseStop()
		cuePulseStop = nil
	end
	UIAnim.popIn(frame)
	UiSound.play(UiSound.TICK, CUE_VOLUME, CUE_PITCH)
	-- A still glyph in the corner of the eye reads as HUD furniture; a breathing one reads as a prompt.
	-- Started after the entrance because pulse drives the same UIScale every frame and would eat it.
	task.delay(POP_SETTLE, function()
		if token == cueToken and frame.Visible then
			cuePulseStop = UIAnim.pulse(frame, 1.08, 0.9)
		end
	end)
	task.delay(duration, function()
		hideCue(token)
	end)
end

local function drawObjectives(list: any)
	if typeof(list) ~= "table" then
		return
	end
	if not (objectivesFrame and objectiveTemplate) then
		return -- the checklist has no fallback: a banner per tick would be worse than no checklist
	end
	local frame = objectivesFrame :: Frame
	local tpl = objectiveTemplate :: Frame
	for i, entry in list do
		local row = objectiveRows[i]
		if not row then
			row = tpl:Clone()
			row.Name = "Objective" .. i
			row.LayoutOrder = i
			row.Parent = frame
			objectiveRows[i] = row
		end
		row.Visible = true
		local label = row:FindFirstChild("Text", true)
		if label and label:IsA("TextLabel") then
			label.Text = tostring(entry.text or "")
		end
		local check = row:FindFirstChild("Check", true)
		if check and check:IsA("GuiObject") then
			local wasDone = check.Visible
			check.Visible = entry.done == true
			if entry.done and not wasDone then
				UIAnim.punch(row) -- the tick is the payoff; let it land
				UiSound.play(UiSound.REWARD, TICK_VOLUME)
			end
		end
	end
	for i = #list + 1, #objectiveRows do
		objectiveRows[i].Visible = false
	end
	frame.Visible = #list > 0
end

local function onPayload(payload: any)
	if typeof(payload) ~= "table" then
		return
	end
	resolve()
	local kind = payload.kind
	if kind == "objectives" then
		drawObjectives(payload.objectives)
	elseif kind == "speak" then
		-- The server has no caller for this, and a sentence mid-race is the one thing this tutorial
		-- must never do. Swallowed rather than removed, so an old sender degrades to silence.
	elseif not phaseAllows(payload) then
		-- Not a moment this cue may be drawn in. HELD with its own deadline rather than dropped now:
		-- the server fires `grid` as soon as the kart exists, which is a phase or two before the
		-- player is looking at the road.
		table.insert(heldCues, { payload = payload, deadline = os.clock() + TutorialConfig.CueHoldTimeout })
		Log.printf("[Tutorial/client] cue %s HELD | phase=%s wants={%s}",
			tostring(payload.id), tostring(currentPhase), table.concat(allowedPhases(payload), ", "))
	elseif payload.slot ~= nil or payload.clearHud == true then
		drawCue(payload) -- the card pulse is its own channel; queueing it behind a glyph delays a lesson
	else
		-- DRAWN AT ONCE, never queued. Key cues all share one widget (KeyHint) and it REPLACES its
		-- contents, so there is nothing to cut off — where queueing actively broke them: the launch
		-- combo carries a long safety duration, so the GO cue behind it was held for the rest of that
		-- duration and the player kept being told to hold the handbrake for most of the race.
		drawCue(payload)
	end
end

function TutorialController:Init() end

function TutorialController:Start()
	-- Off the loader's Start barrier: OnClientEvent waits for the remote, which the server creates in
	-- TutorialService:Init.
	task.spawn(function()
		Network.OnClientEvent("TutorialCue"):Connect(onPayload)
	end)
	-- The phase gate. Bound here rather than in Init for the same reason the cue remote is: the round
	-- creates it, and this controller can load first.
	task.spawn(function()
		Network.OnClientEvent("RoundPhase"):Connect(onPhase)
	end)

	-- Someone who picks up a controller mid-race must not be left reading a key they no longer have.
	local function reglyph()
		if liveAction and cueKey then
			(cueKey :: TextLabel).Text = glyphFor(liveAction)
		end
	end
	InputMode.changed(reglyph)
	Keybinds.onChanged(reglyph)
end

return TutorialController
