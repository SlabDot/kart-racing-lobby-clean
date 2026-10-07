--@title: InGameHud.TouchControls
--[[@description:
	The touch driving controls of the InGameHUD: the two-axis stick (steer + gas + brake), the Drift
	button and the pad's ability rack beside it. Each authored control is inert art, so we overlay a
	transparent button and feed InputGather.touch (OR'd over the keyboard in the sim). Shown only on a
	touch layout AND while holding a kart; MobileHudForce forces it for PC testing.
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local InputGather = Import("InputGather")
local InputMode = Import("InputMode")
local UIAnim = Import("UIAnim")
local PressFx = require(script.Parent:WaitForChild("PressFx"))
local Joystick = require(script.Parent:WaitForChild("Joystick"))
local MobileAssist = Import("MobileAssist")
local MatchScene = Import("Scripts/MatchScene")
local TutorialConfig = Import("Config/TutorialConfig")
local MenuManager = Import("MenuManager")

local TouchControls = {}

local player = Players.LocalPlayer

-- A button that is drawn and does nothing is worse than one that is not there yet.
local function driftWithheld(): boolean
	local own = MatchScene.findByOwner(player.UserId)
	return own ~= nil
		and TutorialConfig.driftWithheld(own:GetAttribute(TutorialConfig.DRIFT_LOCK_ATTR))
end

-- Settings > Controls still writes this; kept until its row is retired, but no mode but "stick" drives.
local SETTING_ATTR = "Setting_SteerMode"

function TouchControls.defaultMode(): string
	return if InputMode.isTouchDevice() then "stick" else "joystick"
end

-- Always "stick": the pad has no pedals any more, so the stick's Y axis is the only gas a phone has.
-- Public: the coordinator reads it too, because "stick" is also what moves the ability rack onto the pad.
function TouchControls.steerMode(): string
	return "stick"
end

TouchControls.SETTING_ATTR = SETTING_ATTR

local held = { left = false, right = false }

local buttonsFrame: GuiObject?
local arrowsFrame: GuiObject?

-- Roblox's built-in walk controls (mobile thumbstick + jump button) come from the PlayerModule and
-- overlay our kart HUD while driving, so the pad asks for them to be down while it is up. Asked as a
-- HOLD rather than switched here: MenuManager owns that switch, and a second writer flipping it back
-- on is what left Player:Move firing every frame against a stowed body -- for the whole race, on
-- every PC player, where `show` is false and this re-enabled controls nothing here had disabled.
local HOLD = "touchpad"

local function setDefaultMovement(on: boolean)
	MenuManager.setMovementHold(HOLD, not on)
end

local function clearTouch()
	held.left = false
	held.right = false
	local t = InputGather.touch
	t.steer = 0
	t.throttle = false
	t.throttleBtn = false
	t.brake = false
	t.drift = false
	t.slow = false
end

local function recomputeSteer()
	local s = 0
	if held.left then s -= 1 end
	if held.right then s += 1 end
	InputGather.touch.steer = s
end

-- Transparent, full-size input target over an authored (inert) control frame. The visible press
-- feedback is PressFx on the authored frame itself (scale depress + shine outline), so this only sinks
-- the touch.
local function overlay(frame: Frame): TextButton
	local btn = Instance.new("TextButton")
	btn.Name = "TouchHit"
	btn.Size = UDim2.fromScale(1, 1)
	btn.BackgroundTransparency = 1
	btn.Text = ""
	btn.Active = true
	btn.ZIndex = 80
	btn.Parent = frame
	return btn
end

-- Press/release that survives a finger sliding off the button: latch the specific InputObject on
-- InputBegan and release on its global InputEnded (mirrors the retired MobileHud). PressFx animates the
-- authored frame while held.
-- Held colour per control, so a glance at the pad says what the kart is doing: go, stop, drift.
local HOLD_TINT = {
	Drift = Color3.fromRGB(255, 205, 95),
	Left = Color3.fromRGB(150, 205, 255),
	Right = Color3.fromRGB(150, 205, 255),
}

local function bindHold(frame: Frame, onDown: () -> (), onUp: () -> (), shine: UIStroke?)
	local btn = overlay(frame)
	local fx = PressFx.attach(frame, { holdTint = HOLD_TINT[frame.Name], shine = shine })
	local active: InputObject? = nil
	btn.InputBegan:Connect(function(io)
		if active then return end
		if io.UserInputType ~= Enum.UserInputType.Touch
			and io.UserInputType ~= Enum.UserInputType.MouseButton1 then
			return
		end
		active = io
		fx.down()
		onDown()
	end)
	UserInputService.InputEnded:Connect(function(io)
		if active and io == active then
			active = nil
			fx.up()
			onUp()
		end
	end)
end

-- The on-screen button a KeybindConfig action is pressed with, for anything that needs to POINT at a
-- control rather than name a key — the tutorial on a phone, where a key cap would be a lie (KeyHint
-- refuses there outright). nil when this action has no touch control, which is the honest answer for
-- `slow`: the pad authors no handbrake.
-- Lives here because this module already owns the mapping from an action to the frame it binds; the
-- names below are the same ones mount() looks up, so a rename breaks one file rather than two.
local TOUCH_CONTROL: { [string]: { frame: string, child: string } } = {
	throttle = { frame = "MobileControls", child = "Gas" },
	brake = { frame = "MobileControls", child = "Brake" },
	drift = { frame = "MobileControls", child = "Drift" },
	steerLeft = { frame = "MobileSteer", child = "Left" },
	steerRight = { frame = "MobileSteer", child = "Right" },
}

-- Has the joystick swallowed this action in the CURRENT steer mode?
local function stickDrives(action: string): boolean
	local mode = TouchControls.steerMode()
	if action == "brake" or action == "throttle" then
		return mode == "stick"
	end
	return (action == "steerLeft" or action == "steerRight") and mode ~= "arrows"
end

local function buttonFor(action: string): GuiObject?
	local entry = TOUCH_CONTROL[action]
	if not entry then
		return nil
	end
	local parent = if entry.frame == "MobileSteer" then arrowsFrame else buttonsFrame
	-- Visible, not merely present: the steering arrows are hidden outright in joystick mode, and a
	-- pointer parked on a hidden frame is an icon floating over the road pointing at nothing.
	if not (parent and parent.Visible) then
		return nil
	end
	local f = parent:FindFirstChild(entry.child)
	return if f and f:IsA("GuiObject") and f.Visible then f else nil
end

-- WHICH touch input the player presses for this action right now: "button" or "stick", nil when the
-- device offers neither. A cue that says "tap" for a gas pedal living on the stick's Y axis names a
-- button that is not on the screen, so the caller words itself off this.
function TouchControls.inputFor(action: string): string?
	if stickDrives(action) then
		return if Joystick.control() then "stick" else nil
	end
	return if buttonFor(action) then "button" else nil
end

function TouchControls.controlFor(action: string): GuiObject?
	if stickDrives(action) then
		return Joystick.control()
	end
	return buttonFor(action)
end

-- A stick action DEMONSTRATED instead of pointed at: the knob rides out the way the thumb should go.
-- Returns a stop function, nil when this action is a button (point at that) or is not on screen.
local STICK_DIRECTION = { throttle = "up", brake = "down", steerLeft = "left", steerRight = "right" }

function TouchControls.demo(action: string, seconds: number?): (() -> ())?
	if not stickDrives(action) then
		return nil
	end
	local dir = STICK_DIRECTION[action]
	return if dir then Joystick.demo(dir, seconds) else nil
end

function TouchControls.mount(ctx: any)
	buttonsFrame = ctx.find("MobileControls") :: GuiObject?
	arrowsFrame = ctx.find("MobileSteer") :: GuiObject?

	local function ctrl(parent: Instance?, name: string): Frame?
		local f = parent and parent:FindFirstChild(name)
		return if f and f:IsA("Frame") then f else nil
	end

	local gas = ctrl(buttonsFrame, "Gas")
	local brake = ctrl(buttonsFrame, "Brake")
	local drift = ctrl(buttonsFrame, "Drift")
	local left = ctrl(arrowsFrame, "Left")
	local right = ctrl(arrowsFrame, "Right")

	if drift then
		local outlines = drift:FindFirstChild("Outlines")
		local rim = outlines and outlines:FindFirstChild("Outer")
		bindHold(drift, function() InputGather.touch.drift = true end,
			function() InputGather.touch.drift = false end,
			if rim and rim:IsA("UIStroke") then rim else nil)
	end
	if left then
		bindHold(left, function() held.left = true; recomputeSteer() end,
			function() held.left = false; recomputeSteer() end)
	end
	if right then
		bindHold(right, function() held.right = true; recomputeSteer() end,
			function() held.right = false; recomputeSteer() end)
	end

	-- The rack shares this frame with the pedals, and a Sibling-behaviour subtree sorts by its TOP-LEVEL
	-- ZIndex: authored at 1 against Brake's 30 it lost the whole overlap, and Brake's TouchHit ate 96% of
	-- the third card. Asserted here, not in the art, because the art is where the last one came back.
	local bar = buttonsFrame and buttonsFrame:FindFirstChild("AbilityBar")
	local rack: GuiObject? = if bar and bar:IsA("GuiObject") then bar else nil
	if rack then
		local top = rack.ZIndex - 1
		for _, f in { gas, brake, drift } do
			top = math.max(top, f.ZIndex)
		end
		rack.ZIndex = top + 1
	end

	-- With drift withheld (the tutorial) its slot is empty, so the rack moves into it rather than
	-- leaving a hole under the thumb.
	local rackHome = rack and rack.Position
	local function placeRack(inDriftSlot: boolean)
		if not (rack and rackHome and drift) then
			return
		end
		local want = if inDriftSlot
			then UDim2.new(drift.Position.X.Scale, drift.Position.X.Offset, rackHome.Y.Scale, rackHome.Y.Offset)
			else rackHome
		if rack.Position ~= want then
			rack.Position = want
			rack:SetAttribute("_uiAnimHome", want) -- UIAnim springs entrances back to its cached home
		end
	end

	Joystick.mount(ctx)

	-- The pad slides up from the bottom edge it sits on rather than blinking into existence, and waits for
	-- its place in the coordinator's HUD entrance (ctx.enterDelay) so it arrives with the ability bar
	-- rather than ahead of the assembly. Driven off the CHANGE: refresh() re-runs on every kart / device /
	-- zone / phase poke, so an unguarded entrance would replay constantly. Motion only, no fade — these
	-- frames carry PressFx's own shine transparency and a tree fade over them would fight it (and leave a
	-- rim stuck lit).
	local shown: { [GuiObject]: boolean } = {}
	local entryToken: { [GuiObject]: number } = {}
	local function setPad(f: GuiObject?, visible: boolean)
		if not f then
			return
		end
		if shown[f] == visible then
			-- The end screen's blanking hands back exactly what it hid; if it caught the pad still up, it
			-- returns it to the lobby behind our bookkeeping. See setSection in the coordinator.
			if not visible and f.Visible then
				f.Visible = false
			end
			return
		end
		local first = shown[f] == nil
		shown[f] = visible
		entryToken[f] = (entryToken[f] or 0) + 1
		if not visible or first then
			f.Visible = visible
			return
		end
		local token = entryToken[f]
		f.Visible = false -- held off screen for its turn rather than sitting there un-animated
		task.delay(if ctx.enterDelay then ctx.enterDelay("MobileControls") else 0, function()
			if shown[f] and entryToken[f] == token and f.Parent then
				f.Visible = true
				-- Off the same edge maths the HUD sections use (the pad is pinned to a corner, so it
				-- flies in sideways rather than climbing over the ability bar); own height as a fallback.
				local offset = if ctx.enterOffset
					then ctx.enterOffset(f)
					else Vector2.new(0, math.max(f.AbsoluteSize.Y, 80) + 40)
				UIAnim.slideIn(f, offset, { skipFade = true, preset = ctx.enterSpring })
			end
		end)
	end

	local lastMode: string? = nil
	local function refresh()
		-- isHudActive = holds a kart AND is actually driving (training or a live race) — so the pad drops
		-- at PostRace even though the kart lingers for the podium (matches the ability bar + end screen).
		local show = ctx.isTouch() and ctx.isHudActive()
		local mode = TouchControls.steerMode()
		local pedalsOnStick = mode == "stick"
		setPad(buttonsFrame, show)
		setPad(arrowsFrame, show and mode == "arrows")
		-- Asserted rather than left to the art, which keeps the retired pedals around switched off.
		local driftOnPad = not MobileAssist.driftDisabled() and not driftWithheld()
		if gas then gas.Visible = false end
		if brake then brake.Visible = false end
		if drift then drift.Visible = driftOnPad end
		placeRack(not driftOnPad)
		-- Only on a real mode change: refresh() re-runs on every kart / zone / phase poke, and clearing
		-- here unconditionally would drop the throttle of a thumb resting still on the stick (no
		-- InputChanged is coming to put it back) every time one fired.
		if pedalsOnStick and lastMode ~= nil and lastMode ~= mode then
			InputGather.touch.throttle = false
			InputGather.touch.throttleBtn = false
			InputGather.touch.brake = false
		end
		lastMode = mode
		Joystick.setActive(show and mode ~= "arrows", pedalsOnStick)
		InputGather.touch.active = show
		-- Kill the built-in walk controls while our pad is up so the thumbstick/jump don't overlap it.
		setDefaultMovement(not show)
		if not show then
			clearTouch()
		end
	end

	-- onHud fires on every input to isHudActive (kart presence, device, zone, race phase), so this one
	-- subscription covers what onKart + onDevice used to, plus the training/PostRace transitions.
	ctx.onHud(refresh)
	-- onHud covers kart presence, device, zone and phase, but not the stamp that hands drift over
	-- mid-tutorial -- and the kart is rebuilt each round, so the watch has to follow it.
	do
		local conn: RBXScriptConnection? = nil
		local function watchDrift()
			if conn then
				conn:Disconnect()
				conn = nil
			end
			local own = MatchScene.findByOwner(player.UserId)
			if own then
				conn = own:GetAttributeChangedSignal(TutorialConfig.DRIFT_LOCK_ATTR):Connect(refresh)
			end
			refresh()
		end
		ctx.onHud(watchDrift)
		watchDrift()
	end
	player:GetAttributeChangedSignal("SteerMode"):Connect(refresh)
	player:GetAttributeChangedSignal(SETTING_ATTR):Connect(refresh)
	MobileAssist.changed(refresh)
	refresh()
end

return TouchControls
