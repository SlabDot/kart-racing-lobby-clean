--@title: InGameHud.TouchControls
--[[@description:
	The touch driving controls of the InGameHUD: the bottom-right Gas / Brake / Drift buttons and the
	bottom-left Left / Right steer arrows. Each authored control is inert art, so we overlay a transparent
	button and feed InputGather.touch (OR'd over the keyboard in the sim, exactly like the retired
	MobileHud did). Shown only on a touch layout AND while holding a kart; MobileHudForce forces it for
	PC testing. Which controls are up is the Setting_SteerMode choice (see steerMode) — in "stick" the
	Gas / Brake frames are hidden and the joystick's Y axis drives them instead. Fire/unstuck are not here (abilities have their own tap targets; unstuck stays on V/key).
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local InputGather = Import("InputGather")
local InputMode = Import("InputMode")
local UIAnim = Import("UIAnim")
local PressFx = require(script.Parent:WaitForChild("PressFx"))
local Joystick = require(script.Parent:WaitForChild("Joystick"))
local RobloxStick = require(script.Parent:WaitForChild("RobloxStick"))
local MobileAssist = Import("MobileAssist")

local TouchControls = {}

local player = Players.LocalPlayer

-- Steer input style, from Settings > Controls (Setting_SteerMode). The bare `SteerMode` attribute stays
-- readable as a dev override so a mode can be tried from the command bar without the panel.
--   joystick — steering stick + Gas / Brake / Drift buttons (desktop default)
--   stick    — one two-axis stick drives AND pedals; only Drift stays a button (touch default)
--   arrows   — ‹ › steer buttons + the same pedals
local SETTING_ATTR = "Setting_SteerMode"
local MODES = { joystick = true, stick = true, arrows = true }

-- The default a player who never opened Settings drives with. Touch gets Stick Only: it frees the two
-- pedal slots for the ability rack, which is the layout the phone HUD is designed around. Keyed off the
-- HARDWARE, not the live input mode — a phone player who taps a keyboard must not have the pad relayout.
function TouchControls.defaultMode(): string
	return if InputMode.isTouchDevice() then "stick" else "joystick"
end

-- Public: the coordinator reads it too, because "stick" is also what moves the ability rack onto the pad.
function TouchControls.steerMode(): string
	local m = player:GetAttribute("SteerMode") or player:GetAttribute(SETTING_ATTR)
	return if typeof(m) == "string" and MODES[m] then m else TouchControls.defaultMode()
end

TouchControls.SETTING_ATTR = SETTING_ATTR

local held = { left = false, right = false }

local buttonsFrame: GuiObject?
local arrowsFrame: GuiObject?

-- Roblox's built-in walk controls (mobile thumbstick + jump button) come from the PlayerModule and
-- overlay our kart HUD while driving. We disable them whenever the touch HUD is up and re-enable in the
-- lobby; a fresh character re-enables them, so setDefault re-asserts from CharacterAdded.
local controlsCache: any = nil
local defaultDisabled = false

local function getControls(): any
	if controlsCache then
		return controlsCache
	end
	local ps = player:FindFirstChild("PlayerScripts")
	local pm = ps and ps:FindFirstChild("PlayerModule")
	if not pm then
		return nil
	end
	local ok, module = pcall(require, pm)
	if not ok then
		return nil
	end
	local ok2, controls = pcall(function()
		return module:GetControls()
	end)
	controlsCache = ok2 and controls or nil
	return controlsCache
end

local function setDefaultMovement(on: boolean)
	defaultDisabled = not on
	local controls = getControls()
	if not controls then
		return
	end
	pcall(function()
		if on then
			controls:Enable()
		else
			controls:Disable()
		end
	end)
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
	Gas = Color3.fromRGB(120, 235, 150),
	Brake = Color3.fromRGB(255, 120, 120),
	Drift = Color3.fromRGB(255, 205, 95),
	Left = Color3.fromRGB(150, 205, 255),
	Right = Color3.fromRGB(150, 205, 255),
}

local function bindHold(frame: Frame, onDown: () -> (), onUp: () -> ())
	local btn = overlay(frame)
	local fx = PressFx.attach(frame, { holdTint = HOLD_TINT[frame.Name] })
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

-- Has the joystick swallowed this action in the CURRENT steer mode? Stick Only puts the pedals on its
-- Y axis, and every mode but arrows steers with it, so those actions have no button on the pad.
local function stickDrives(action: string): boolean
	local mode = TouchControls.steerMode()
	if action == "throttle" or action == "brake" then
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

	if gas then
		-- throttleBtn, not throttle: the two-axis stick owns `throttle` and rewrites it every frame it
		-- moves, so a shared field let the stick wipe this button between presses.
		bindHold(gas, function() InputGather.touch.throttleBtn = true end,
			function() InputGather.touch.throttleBtn = false end)
	end
	if brake then
		bindHold(brake, function() InputGather.touch.brake = true end,
			function() InputGather.touch.brake = false end)
	end
	if drift then
		bindHold(drift, function() InputGather.touch.drift = true end,
			function() InputGather.touch.drift = false end)
	end
	if left then
		bindHold(left, function() held.left = true; recomputeSteer() end,
			function() held.left = false; recomputeSteer() end)
	end
	if right then
		bindHold(right, function() held.right = true; recomputeSteer() end,
			function() held.right = false; recomputeSteer() end)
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

	-- Stick mode hides Gas, and Drift must not stay parked in the upper slot with the thumb's natural
	-- resting spot empty below it — it takes over the gas pedal's place instead. Authored values are
	-- captured once so the other modes get the designer's layout back untouched. A UIListLayout owner
	-- would ignore these writes and reflow on its own, which is the same outcome.
	local driftHome = drift and {
		Position = drift.Position,
		AnchorPoint = drift.AnchorPoint,
		Size = drift.Size,
		LayoutOrder = drift.LayoutOrder,
	}

	local function placeDrift(onGasSlot: boolean)
		if not (drift and driftHome) then
			return
		end
		if onGasSlot and gas then
			drift.Position = gas.Position
			drift.AnchorPoint = gas.AnchorPoint
			drift.Size = gas.Size
			drift.LayoutOrder = gas.LayoutOrder
		else
			drift.Position = driftHome.Position
			drift.AnchorPoint = driftHome.AnchorPoint
			drift.Size = driftHome.Size
			drift.LayoutOrder = driftHome.LayoutOrder
		end
	end

	local lastMode: string? = nil
	local function refresh()
		-- isHudActive = holds a kart AND is actually driving (training or a live race) — so the pad drops
		-- at PostRace even though the kart lingers for the podium (matches the ability bar + end screen).
		local show = ctx.isTouch() and ctx.isHudActive()
		local mode = TouchControls.steerMode()
		local pedalsOnStick = mode == "stick"
		-- The staff scheme picks WHICH stick answers the thumb; the steer mode still decides what is on
		-- the pad beside it. "roblox" hands steering to the PlayerModule's own dynamic thumbstick, which
		-- means the built-in controls have to stay switched on below.
		local scheme = MobileAssist.scheme()
		local useRoblox = show and scheme == "roblox"
		setPad(buttonsFrame, show)
		setPad(arrowsFrame, show and mode == "arrows" and not useRoblox)
		-- Drift stays on the pad in every mode; the stick only ever takes the pedals. Asserted rather than
		-- left to the art: the pad is authored with Drift (and Brake) switched OFF so the other layouts can
		-- be drawn, and nothing here ever turned it back on — the drift button was invisible on every phone.
		-- No drift on this device: the Drift control comes off the pad and a GAS pedal takes the slot,
		-- which is why gas ignores pedalsOnStick here. The stick still drives the throttle off its Y
		-- axis -- they write different fields and are OR'd, so either thumb works.
		-- Auto-drift also takes the button away, for the opposite reason: MobileAssist arms the slide off
		-- the corner, so the control would do nothing.
		local driftOff = MobileAssist.driftDisabled()
		local driftOnPad = not driftOff and MobileAssist.driftMode() ~= "auto"
		if gas then gas.Visible = (not pedalsOnStick) or driftOff end
		if brake then brake.Visible = not pedalsOnStick end
		if drift then drift.Visible = driftOnPad end
		placeDrift(pedalsOnStick and driftOnPad)
		-- Only on a real mode change: refresh() re-runs on every kart / zone / phase poke, and clearing
		-- here unconditionally would drop the throttle of a thumb resting still on the stick (no
		-- InputChanged is coming to put it back) every time one fired.
		if pedalsOnStick and lastMode ~= nil and lastMode ~= mode then
			-- A finger still down on Gas when the mode flips never gets its InputEnded read as a release.
			InputGather.touch.throttle = false
			InputGather.touch.throttleBtn = false
			InputGather.touch.brake = false
		end
		lastMode = mode
		-- Joystick first, then RobloxStick: standing the authored stick down clears touch.stickPedals,
		-- which the incoming one has to set again afterwards.
		Joystick.setActive(show and mode ~= "arrows" and not useRoblox, pedalsOnStick)
		Joystick.setFloating(show and scheme == "custom")
		RobloxStick.setActive(useRoblox, pedalsOnStick)
		InputGather.touch.active = show
		-- Kill the built-in walk controls while our pad is up so the thumbstick/jump don't overlap it --
		-- unless the built-in stick IS the control we are driving with.
		setDefaultMovement(not show or useRoblox)
		if not show then
			clearTouch()
		end
	end

	-- onHud fires on every input to isHudActive (kart presence, device, zone, race phase), so this one
	-- subscription covers what onKart + onDevice used to, plus the training/PostRace transitions.
	ctx.onHud(refresh)
	player:GetAttributeChangedSignal("SteerMode"):Connect(refresh)
	player:GetAttributeChangedSignal(SETTING_ATTR):Connect(refresh)
	MobileAssist.changed(refresh)
	-- A respawn re-enables the default controls; re-assert if we'd disabled them.
	player.CharacterAdded:Connect(function()
		if defaultDisabled then
			task.defer(function()
				local controls = getControls()
				if controls then
					pcall(function() controls:Disable() end)
				end
			end)
		end
	end)
	refresh()
end

return TouchControls
