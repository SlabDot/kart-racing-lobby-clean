--@title: InGameHud.TouchControls
--[[@description:
	The touch driving controls of the InGameHUD: the bottom-right Gas / Brake / Drift buttons and the
	bottom-left Left / Right steer arrows. Each authored control is inert art, so we overlay a transparent
	button and feed InputGather.touch (OR'd over the keyboard in the sim, exactly like the retired
	MobileHud did). Shown only on a touch layout AND while holding a kart; MobileHudForce forces it for
	PC testing. Fire/unstuck are not here (abilities have their own tap targets; unstuck stays on V/key).
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local InputGather = Import("InputGather")
local UIAnim = Import("UIAnim")
local PressFx = require(script.Parent:WaitForChild("PressFx"))
local Joystick = require(script.Parent:WaitForChild("Joystick"))

local TouchControls = {}

local player = Players.LocalPlayer

-- Steer input style. Joystick is the default on touch; the ‹ › arrows are the alternative. A future
-- Settings toggle just writes player:SetAttribute("SteerMode", "joystick"/"arrows") and this reacts.
local function steerMode(): string
	local m = player:GetAttribute("SteerMode")
	return if m == "arrows" then "arrows" else "joystick"
end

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

function TouchControls.controlFor(action: string): GuiObject?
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
		bindHold(gas, function() InputGather.touch.throttle = true end,
			function() InputGather.touch.throttle = false end)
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

	local function refresh()
		-- isHudActive = holds a kart AND is actually driving (training or a live race) — so the pad drops
		-- at PostRace even though the kart lingers for the podium (matches the ability bar + end screen).
		local show = ctx.isTouch() and ctx.isHudActive()
		local joystick = show and steerMode() == "joystick"
		-- Gas/brake/drift are shown in both steer modes; only the steering control swaps.
		setPad(buttonsFrame, show)
		setPad(arrowsFrame, show and not joystick)
		Joystick.setActive(joystick)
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
	player:GetAttributeChangedSignal("SteerMode"):Connect(refresh)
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
