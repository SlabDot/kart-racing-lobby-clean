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

	AUTHORED, NOT BUILT. If StarterGui.TutorialUI exists this drives it and touches nothing else; the
	structure it looks for is in docs/tutorial.md. Without it a key cue falls back to a glyph-only
	Notice toast and a slot cue is carried entirely by the card pulse.

	Client-only. Nothing here decides WHEN anything is shown; the server owns that (it is the only side
	that can see the race). ]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Network = Import("Scripts/Network")
local Notice = Import("Notice")
local Keybinds = Import("Keybinds")
local InputMode = Import("InputMode")
local UIAnim = Import("UIAnim")
local UiSound = Import("UiSound")
local AbilityHUD = Import("AbilityHUD")
local KeyHint = Import("KeyHint")
local Log = Import("Scripts/Log")
local UI = Import("UI")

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
local HUD_WAIT = 12
local HUD_POLL = 0.15

local function awaitHud(): boolean
	local deadline = os.clock() + HUD_WAIT
	while os.clock() < deadline do
		local bar = UI.get("AbilityBar")
		if bar and bar:IsA("GuiObject") and bar.Visible then
			return true
		end
		task.wait(HUD_POLL)
	end
	-- Timed out: show it anyway. A cue the player might not be looking at beats no cue at all, and a
	-- HUD that never arrives is a bigger problem than this one.
	Log.print("[Tutorial/client] HUD never appeared; showing the cue regardless")
	return false
end

-- Bumped by EVERY key cue, so a combo still waiting on the HUD knows it has been superseded.
local keyToken = 0

local function drawCue(payload: any)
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
		end
		return
	end

	-- payload.text is ignored on purpose (see the header): a cue is a key or it is nothing.
	-- A COMBO (rocket start: handbrake + gas) goes straight to KeyHint, which is the only channel that
	-- can draw two keys held together. There is no authored or toast fallback for one — a device that
	-- cannot show it has nothing useful to say instead.
	if type(payload.actions) == "table" and #payload.actions > 0 then
		local duration = tonumber(payload.duration) or CUE_DEFAULT
		local token = keyToken
		local function present()
			-- A newer cue landed while we were waiting for the HUD (the GO cue, most likely). Drop
			-- this one rather than drawing the previous instruction over the current one.
			if token ~= keyToken then
				Log.print("[Tutorial/client] combo cue superseded while waiting for the HUD")
				return
			end
			if KeyHint.show(payload.actions, duration, payload.release, payload.next) then
				UiSound.play(UiSound.TICK, CUE_VOLUME, CUE_PITCH)
			else
				-- Not table.concat: an entry may be a nested "any one of these" group, and concat
				-- throws on a table. The signature KeyHint logs is the readable one anyway.
				Log.printf("[Tutorial/client] combo cue DROPPED on %s", InputMode.bindDevice())
			end
		end
		if payload.awaitHud == true then
			task.spawn(function()
				awaitHud()
				present()
			end)
		else
			present()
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
	-- No key on this device (steering on a stick, anything on touch): the authored panel if there is
	-- one, else a glyph toast.
	if not (cueFrame and cueKey) then
		Notice.flash(glyph, { duration = duration })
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
