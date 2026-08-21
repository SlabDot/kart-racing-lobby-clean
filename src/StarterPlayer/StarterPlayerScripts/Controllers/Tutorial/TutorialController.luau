--@title: TutorialController
--[[@description:
	Draws the first race's coaching. Three channels, one instruction at a time:

	  SLOT CUE    pulses the REAL ability card and presses its key. That card already wears its own key
	              badge, so the pulse says WHICH ability and the cap says which button.
	  KEY CUE     one key and up to three words ("[Q] to move forward"), for a few seconds. The server
	              sends a KEYBIND ACTION, never a key — this end resolves it through Keybinds for the
	              player's ACTIVE device and re-draws on a device change, so picking up a pad mid-race
	              can't leave [SHIFT] up.
	  COMBO       two keys held together (the machinery is there; no lesson currently sends one).

	THREE DEVICES, ONE ROW. A key cue is drawn by whichever channel can be honest on this device:
	Tutorial/CueCard (the authored MatchUI.Cue panel) on a keyboard, Shared/KeyHint on a pad — where
	a cap has to wear the engine's own button artwork, since "R2" names a DualSense trigger and nothing
	on an Xbox pad — and on touch a Pointer sat on the on-screen control, because a phone has no key to
	draw. Combos go straight to KeyHint, the only channel that can draw two keys at once.

	WHEN, NOT HOW LONG. Every cue here is a DRIVING cue, so the client gates them on the race PHASE
	(RoundPhase, an event the round already broadcasts) rather than on any timer. One that arrives too
	early is held until its phase starts and dropped if that never comes; leaving those phases takes
	whatever is on screen down. The previous version polled for the ability bar with a wall-clock
	timeout and, on timing out, drew the cue anyway — which put a throttle key cap over the ability
	picker.

	Client-only. Nothing here decides WHEN anything is shown; the server owns that (it is the only side
	that can see the race). ]]

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Network = Import("Scripts/Network")
local Keybinds = Import("Keybinds")
local InputMode = Import("InputMode")
local UiSound = Import("UiSound")
local AbilityHUD = Import("AbilityHUD")
local KeyHint = Import("KeyHint")
local CueCard = Import("CueCard")
local TutorialText = Import("TutorialText")
local Pointer = Import("Pointer")
local SlowMo = Import("SlowMo")
local Log = Import("Scripts/Log")
local TutorialConfig = require(game:GetService("ReplicatedStorage").Config:WaitForChild("TutorialConfig"))
local KeybindConfig = require(game:GetService("ReplicatedStorage").Config:WaitForChild("KeybindConfig"))

local TutorialController = {}

local CUE_DEFAULT = 4
-- Loud enough to pull the eye back to the glyph, quiet enough not to read as a game event.
local CUE_VOLUME, CUE_PITCH = 0.3, 1.7

-- Stops the Pointer sitting on a touch control. Held so the cue that raised it can take it down; the
-- ability card's pointer belongs to AbilitySlots and is cleared through AbilityHUD.highlight(nil).
local touchPointStop: (() -> ())? = nil

-- TOUCH: point at the button, because there is no key to name. The click icon goes ON the control,
-- which is the whole idea behind Pointer — a cursor tapping the gas pedal IS the instruction, where a
-- glyph anywhere else has to be decoded and then mapped onto the screen by a first-timer who is
-- already driving.
-- Returns false when the action has no on-screen control, so the caller can keep falling back.
local function pointAtTouchControl(action: any, seconds: number): boolean
	-- A combo entry may itself be a list ("any one of these"), which names no single control.
	if type(action) ~= "string" then
		return false
	end
	local ok, TouchControls = pcall(Import, "TouchControls")
	if not (ok and type(TouchControls) == "table") then
		return false
	end
	-- THE STICK IS NOT TAPPED. Where the joystick has taken this action (the pedals in Stick Only, the
	-- steering in every mode but arrows), a click cursor parked on the knob teaches the wrong gesture
	-- and says nothing about which way — so the stick mimes the push itself instead.
	local demo = TouchControls.demo(action, seconds)
	if demo then
		if touchPointStop then
			touchPointStop()
		end
		-- No expiry timer here: the demo owns its own window (it keeps looping across a first touch and
		-- release, which is the point of it), and a cue-length timer would cut that short. The retire
		-- paths still take it down early, and stopping twice is a no-op.
		touchPointStop = demo
		Log.printf("[Tutorial/client] touch cue | action=%s -> stick demo", action)
		return true
	end
	local control = TouchControls.controlFor(action)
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

-- ...AND THE WORDS, which a phone can show even though a key cap would be a lie there. The Pointer
-- above says WHERE to press; this says what pressing it does, and it is the same sentence a keyboard
-- reads beside its cap. An ability has no pedal to point at (the pulsing card is the button), so on
-- that cue this is the whole prompt.
--
-- The verb has to match the control the player actually has. In Stick Only there IS no gas button —
-- the joystick's Y axis is the pedal — so "TAP to move forward" points at a button that is not on the
-- screen, and steering is the stick's in every mode but arrows.
local STICK_LEAD: { [string]: string } = {
	throttle = "PUSH THE STICK UP ",
	brake = "PULL THE STICK DOWN ",
	steerLeft = "TILT THE STICK ",
	steerRight = "TILT THE STICK ",
}

local function touchLead(action: any): string
	local ok, TouchControls = pcall(Import, "TouchControls")
	local input = if ok and type(TouchControls) == "table" and type(action) == "string"
		then TouchControls.inputFor(action)
		else nil
	if input == "stick" then
		return STICK_LEAD[action] or "USE THE STICK "
	end
	return "TAP "
end

local function showTouchWords(action: any, text: any, seconds: number): boolean
	if not InputMode.isTouchDevice() or type(text) ~= "string" or #text == 0 then
		return false
	end
	-- A cue's words read ON from the cap ("to move forward"), so alone they are a fragment. The lead-in
	-- is the touch verb; a line already written as a sentence keeps its own opening.
	local lead = if text:sub(1, 1):match("%l") then touchLead(action) else ""
	local words = lead .. text
	-- The AUTHORED panel first, the same one a keyboard reads its cue off. KeyHint.words builds its own
	-- plate in code, which on a phone is a second, different-looking cue for the same sentence.
	if CueCard.words(words, seconds) then
		KeyHint.hide()
		return true
	end
	return KeyHint.words(words, seconds)
end

local function clearTouchPoint()
	if touchPointStop then
		touchPointStop()
		touchPointStop = nil
	end
end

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

-- The key cue currently on screen, so a device change can DRAW IT AGAIN rather than relabel it in
-- place: the three channels are different widgets, and a player who picks up a pad mid-cue needs the
-- pad's artwork, not the keyboard panel with a new letter in it.
local liveCue: { payload: any, expires: number }? = nil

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

local drawCue -- forward declared: the phase watcher below flushes through it

-- Take down whatever is ON SCREEN. Called when the race leaves the phases a cue was allowed in, so a
-- key cap cannot survive into the results.
--
-- It does NOT touch the held queue. Entering a disallowed phase is the normal road to an allowed one
-- — Selection and Loading both sit between the cue being fired and the countdown it is meant for —
-- so clearing the queue here threw away the grid cue on its way to the grid. Held cues expire on
-- their own deadlines and nothing else may drop them.
local function retireAll()
	liveCue = nil
	CueCard.hide()
	KeyHint.hide()
	TutorialText.hide()
	clearTouchPoint()
	AbilityHUD.highlight(nil)
	-- The race ended mid-beat. A grade and a pitch drop that outlive the phase they belong to would
	-- follow the player into the results screen with nothing left to explain them.
	SlowMo.stop()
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

-- The single action a payload teaches, or nil for a combo. `actions` with one entry is one key: the
-- grid cue sends the gas that way, and routing it as a combo would send it to KeyHint and skip the
-- authored panel entirely.
local function loneAction(payload: any): string?
	if type(payload.actions) == "table" then
		if #payload.actions == 1 and type(payload.actions[1]) == "string" then
			return payload.actions[1]
		end
		return nil
	end
	return if type(payload.action) == "string" then payload.action else nil
end

-- One key, on whatever channel this device can be honest on. `tap` for a key that FIRES on the press
-- (an ability) rather than one that is held: a first-timer copies the animation, so a cap that sinks
-- and stays down over an ability key teaches them to hold something that will never answer.
local function drawKey(action: string, seconds: number, text: string?, tap: boolean?): boolean
	-- Each channel takes the others down: they are separate widgets on separate screens, so a combo row
	-- left over from the last cue would sit under the new one saying something else.
	if CueCard.show(action, { text = text, seconds = seconds, tap = tap }) then
		KeyHint.hide()
		return true
	end
	local shown = if tap then KeyHint.press(action, seconds) else KeyHint.show(action, seconds)
	if shown then
		CueCard.hide()
		return true
	end
	-- TOUCH. KeyHint refuses on a phone and CueCard draws no keyboard there either; the control the
	-- player actually taps is on screen, so point at that. Both fallbacks above would otherwise draw
	-- Keybinds' "⊙" — a marker meaning "this action has a touch control somewhere", which as an
	-- instruction to a first-timer is a dot with no address.
	--
	-- Both halves, and either alone is still a cue: the words carry an ability (no pedal to point at),
	-- and the pointer carries a lesson whose row ships no text.
	local pointed = pointAtTouchControl(action, seconds)
	local worded = showTouchWords(action, text, seconds)
	return pointed or worded
end

function drawCue(payload: any)
	local duration = tonumber(payload.duration) or CUE_DEFAULT
	-- A SENTENCE, not a key: the authored TutorialText line, for the beats with no key to press
	-- (the lessons-done "what the race is about"). Rides the same phase gate as every other cue, so
	-- one held across a phase change cannot land on the results screen.
	if payload.kind == "text" then
		TutorialText.show(payload.text, duration)
		return
	end
	-- THE SHOWCASE: point at the real ability card. The pulse holds until the next cue moves it or a
	-- slotless one clears it — the server sends one of those when the lesson sequence finishes, so it
	-- can never be left lit.
	if payload.slot ~= nil or payload.clearHud == true then
		local slot = tonumber(payload.slot)
		Log.printf("[Tutorial/client] card cue | slot=%s", tostring(slot))
		AbilityHUD.highlight(slot)
		liveCue = nil
		CueCard.hide()
		if not slot then
			-- A CLEAR has to reach all three channels, not just the authored panel: a pad drew its cap
			-- through KeyHint and a phone has a Pointer sat on the card, and both would otherwise sit
			-- there until their own timers ran out — which is the same stale prompt on two devices.
			KeyHint.hide()
			clearTouchPoint()
		end
		if slot then
			UiSound.play(UiSound.TICK, CUE_VOLUME, CUE_PITCH)
			-- ...AND THE BUTTON, on a device that has one. The card pulse says WHICH ability; it cannot
			-- say WHICH KEY, and a first-timer who has never pressed one does not read the badge on a
			-- card they are seeing for the first time while driving. On touch there is no key and the
			-- card IS the button, so the pulse (with Pointer's click icon, raised by AbilitySlots) is
			-- already the whole instruction.
			if TutorialConfig.ShowSlotKeyCue ~= false then
				local action = KeybindConfig.abilityAction(slot)
				liveCue = { payload = payload, expires = os.clock() + duration }
				drawKey(action, duration, payload.text, true)
			end
		end
		return
	end

	-- A COMBO goes straight to KeyHint, the only channel that can draw two keys held together. There is
	-- no authored or toast fallback for one — a device that cannot show it has nothing useful to say
	-- instead.
	local action = loneAction(payload)
	if not action then
		CueCard.hide()
		if KeyHint.show(payload.actions, duration, payload.release, payload.next) then
			UiSound.play(UiSound.TICK, CUE_VOLUME, CUE_PITCH)
		elseif pointAtTouchControl((payload.actions or {})[1], duration) then
			-- A phone cannot draw two keys held together, but the FIRST one is the one that matters:
			-- every combo here is "hold this, then that", and the pedal is where the hold starts.
			showTouchWords((payload.actions or {})[1], payload.text, duration)
			UiSound.play(UiSound.TICK, CUE_VOLUME, CUE_PITCH)
		else
			-- Not table.concat: an entry may be a nested "any one of these" group, and concat throws
			-- on a table. The signature KeyHint logs is the readable one anyway.
			Log.printf("[Tutorial/client] combo cue DROPPED on %s", InputMode.bindDevice())
		end
		return
	end

	liveCue = { payload = payload, expires = os.clock() + duration }
	if drawKey(action, duration, payload.text) then
		UiSound.play(UiSound.TICK, CUE_VOLUME, CUE_PITCH)
	else
		-- The action has no bind and no control on this device, so there is nothing to teach. Logged
		-- because from the outside it looks identical to the cue never arriving.
		liveCue = nil
		Log.printf("[Tutorial/client] key cue DROPPED | action=%s has nothing to press on %s",
			action, InputMode.bindDevice())
	end
end

local function onPayload(payload: any)
	if typeof(payload) ~= "table" then
		return
	end
	local kind = payload.kind
	if kind == "slowmo" then
		-- NOT phase-gated and never held. It is the dressing on a speed cap the sim has already
		-- applied, so a window that arrived late would be a grade with no slow behind it; 0 seconds is
		-- the snap-back the player earned by pressing the key.
		local seconds = tonumber(payload.seconds) or 0
		if seconds > 0 then
			SlowMo.start(seconds, if typeof(payload.focus) == "Vector3" then payload.focus else nil)
		else
			SlowMo.stop()
		end
	elseif kind == "objectives" or kind == "speak" then
		-- Neither channel exists any more: the checklist has no authored art and a sentence mid-race is
		-- the one thing this tutorial must never do. Swallowed rather than removed, so an old sender
		-- degrades to silence.
	elseif not phaseAllows(payload) then
		-- Not a moment this cue may be drawn in. HELD with its own deadline rather than dropped now:
		-- the server fires `grid` as soon as the kart exists, which is a phase or two before the
		-- player is looking at the road.
		table.insert(heldCues, { payload = payload, deadline = os.clock() + TutorialConfig.CueHoldTimeout })
		Log.printf("[Tutorial/client] cue %s HELD | phase=%s wants={%s}",
			tostring(payload.id), tostring(currentPhase), table.concat(allowedPhases(payload), ", "))
	else
		-- DRAWN AT ONCE, never queued. Key cues all share one widget and it REPLACES its contents, so
		-- there is nothing to cut off — where queueing actively broke them: the launch cue carries a
		-- long safety duration, so the GO cue behind it was held for the rest of that duration and the
		-- player kept being told to hold a key they were already holding.
		drawCue(payload)
	end
end

function TutorialController:Init() end

function TutorialController:Start()
	Network.onClient("TutorialCue", onPayload)
	Network.onClient("RoundPhase", onPhase)

	-- Someone who picks up a controller mid-race must not be left reading a key they no longer have.
	-- Redrawn rather than relabelled: the pad, the keyboard and the phone are three different widgets.
	local function redraw()
		local held = liveCue
		if not held then
			return
		end
		local left = held.expires - os.clock()
		if left <= 0 then
			liveCue = nil
			return
		end
		CueCard.hide()
		KeyHint.hide()
		clearTouchPoint()
		local copy = table.clone(held.payload)
		copy.duration = left
		drawCue(copy)
	end
	InputMode.changed(redraw)
	Keybinds.onChanged(redraw)
end

return TutorialController
