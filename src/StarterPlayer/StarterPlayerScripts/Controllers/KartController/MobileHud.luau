--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: KartController.MobileHud
--[[
	MOCK on-screen touch HUD for phones / tablets. Renders driving controls
	(steer, gas, brake, drift = Shift, slow = Space) plus an Unstuck button, and
	feeds them into InputGather.touch — the merge seam added to InputGather, OR'd
	on top of the keyboard. The kart sim reads InputGather.snapshot() exactly as
	before; nothing else had to change.

	Design for "swap the real UI in later":
	  * buildUI() owns EVERY visual (colors/sizes live in THEME). Replace it with
	    authored art and keep the same control ids — the wiring below doesn't care
	    what the buttons look like.
	  * bindHold() maps a button to a press/release pair; the control logic only
	    ever writes InputGather.touch fields. No physics or ability code here.

	Toggling on/off:
	  * Auto-on when the device is touch-only (UserInputService.TouchEnabled and
	    not KeyboardEnabled).
	  * Force on/off at runtime for PC testing via the workspace attribute
	    "MobileHudForce" (true / false) — watched live.
	  * Or call MobileHud.setEnabled(bool) / MobileHud.toggle() from anywhere.

	Ability activation is intentionally NOT here — AbilityHUD already shows a
	tappable fire button that works on touch.
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local InputGather = require(script.Parent:WaitForChild("InputGather"))

-- ───────────────────────── theme (restyle here) ─────────────────────────
local THEME = {
	Pad = 24, -- screen-edge padding
	Btn = 96, -- standard button diameter (px)
	BigBtn = 120, -- gas pedal
	Gap = 14,

	Idle = Color3.fromRGB(24, 26, 34),
	IdleAlpha = 0.35,
	Held = Color3.fromRGB(120, 200, 255),
	HeldAlpha = 0.1,
	Accent = Color3.fromRGB(120, 200, 255),
	GasColor = Color3.fromRGB(70, 200, 120),
	BrakeColor = Color3.fromRGB(235, 90, 80),
	Text = Color3.fromRGB(235, 240, 250),
	Font = Enum.Font.GothamBold,
}

-- ───────────────────────── module state ─────────────────────────
local state = {
	gui = nil :: ScreenGui?,
	conns = {} :: { RBXScriptConnection },
	enabled = false, -- master switch (auto / forced)
	driving = false, -- local kart present
	held = { left = false, right = false },
}

-- ───────────────────────── input wiring (decoupled from visuals) ─────────
local function clearTouch()
	state.held.left = false
	state.held.right = false
	local t = InputGather.touch
	t.steer = 0
	t.throttle = false
	t.brake = false
	t.drift = false
	t.slow = false
end

local function recomputeSteer()
	local s = 0
	if state.held.left then s -= 1 end
	if state.held.right then s += 1 end
	InputGather.touch.steer = s
end

-- Press/release binding that survives a finger sliding off the button: we latch
-- the specific InputObject on InputBegan and release on its global InputEnded.
local function bindHold(button: GuiButton, onDown: () -> (), onUp: () -> ())
	local activeInput: InputObject? = nil
	local function press(io: InputObject)
		if activeInput then return end
		if io.UserInputType ~= Enum.UserInputType.Touch
			and io.UserInputType ~= Enum.UserInputType.MouseButton1 then
			return
		end
		activeInput = io
		button.BackgroundColor3 = THEME.Held
		button.BackgroundTransparency = THEME.HeldAlpha
		onDown()
	end
	local function release()
		activeInput = nil
		button.BackgroundColor3 = THEME.Idle
		button.BackgroundTransparency = THEME.IdleAlpha
		onUp()
	end
	table.insert(state.conns, button.InputBegan:Connect(press))
	table.insert(state.conns, UserInputService.InputEnded:Connect(function(io)
		if activeInput and io == activeInput then release() end
	end))
end

-- Momentary tap (no hold state) — for Unstuck.
local function bindTap(button: GuiButton, onTap: () -> ())
	table.insert(state.conns, button.Activated:Connect(onTap))
end

-- ───────────────────────── visuals (swap this whole fn for real art) ─────
local function styleButton(btn: TextButton, label: string, color: Color3?)
	btn.AutoButtonColor = false
	btn.BackgroundColor3 = THEME.Idle
	btn.BackgroundTransparency = THEME.IdleAlpha
	btn.BorderSizePixel = 0
	btn.Text = label
	btn.TextColor3 = color or THEME.Text
	btn.TextScaled = true
	btn.Font = THEME.Font

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0) -- circular
	corner.Parent = btn

	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 2
	stroke.Color = color or THEME.Accent
	stroke.Transparency = 0.3
	stroke.Parent = btn

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 14)
	pad.PaddingBottom = UDim.new(0, 14)
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.Parent = btn
end

local function mkButton(name: string, label: string, size: number, anchor: Vector2, pos: UDim2, color: Color3?): TextButton
	local btn = Instance.new("TextButton")
	btn.Name = name
	btn.Size = UDim2.fromOffset(size, size)
	btn.AnchorPoint = anchor
	btn.Position = pos
	styleButton(btn, label, color)
	return btn
end

-- Builds the ScreenGui + every control, wires each to InputGather.touch.
-- Returns the ScreenGui. All layout/look is confined to this function.
local function buildUI(): ScreenGui
	local gui = Instance.new("ScreenGui")
	gui.Name = "MobileHud"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 15 -- under AbilityHUD(?) — adjust when wiring real UI
	gui.Enabled = false

	local P, B, G = THEME.Pad, THEME.Btn, THEME.Gap

	-- Steering (bottom-left): ◀ ▶
	local steerL = mkButton("SteerLeft", "◀", B, Vector2.new(0, 1), UDim2.new(0, P, 1, -P))
	local steerR = mkButton("SteerRight", "▶", B, Vector2.new(0, 1), UDim2.new(0, P + B + G, 1, -P))

	-- Gas / brake (bottom-right): GAS big, BRAKE left of it
	local gas = mkButton("Gas", "GAS", THEME.BigBtn, Vector2.new(1, 1), UDim2.new(1, -P, 1, -P), THEME.GasColor)
	local brake = mkButton("Brake", "BRAKE", B, Vector2.new(1, 1), UDim2.new(1, -P - THEME.BigBtn - G, 1, -P), THEME.BrakeColor)

	-- Drift / slow (stacked above the gas pedal)
	local drift = mkButton("Drift", "DRIFT", B, Vector2.new(1, 1), UDim2.new(1, -P, 1, -P - THEME.BigBtn - G), THEME.Accent)
	local slow = mkButton("Slow", "SLOW", B, Vector2.new(1, 1), UDim2.new(1, -P - B - G, 1, -P - THEME.BigBtn - G))

	-- Unstuck (small, top-right corner; momentary)
	local unstuck = mkButton("Unstuck", "↺", 56, Vector2.new(1, 0), UDim2.new(1, -P, 0, P))

	for _, b in { steerL, steerR, gas, brake, drift, slow, unstuck } do
		b.Parent = gui
	end

	-- Wire controls -> input. (Logic only; nothing visual past this point.)
	bindHold(steerL, function() state.held.left = true; recomputeSteer() end,
		function() state.held.left = false; recomputeSteer() end)
	bindHold(steerR, function() state.held.right = true; recomputeSteer() end,
		function() state.held.right = false; recomputeSteer() end)
	bindHold(gas, function() InputGather.touch.throttle = true end,
		function() InputGather.touch.throttle = false end)
	bindHold(brake, function() InputGather.touch.brake = true end,
		function() InputGather.touch.brake = false end)
	bindHold(drift, function() InputGather.touch.drift = true end,
		function() InputGather.touch.drift = false end)
	bindHold(slow, function() InputGather.touch.slow = true end,
		function() InputGather.touch.slow = false end)
	bindTap(unstuck, function() InputGather.requestUnstuck() end)

	return gui
end

-- ───────────────────────── show / hide / enable ─────────────────────────
local function getLocalKart(): Model?
	local lp = Players.LocalPlayer
	if not lp then return nil end
	local folder = Workspace:FindFirstChild("Karts")
	if not folder then return nil end
	for _, m in folder:GetChildren() do
		if m:IsA("Model") and m:GetAttribute("OwnerUserId") == lp.UserId then
			return m
		end
	end
	return nil
end

-- Visible when enabled AND (driving, OR force-enabled for testing). Gating
-- normal play on "driving" means a hidden HUD never leaves a phantom input held;
-- the MobileHudForce override bypasses that so you can see it on PC outside a kart.
local function refresh()
	local forced = Workspace:GetAttribute("MobileHudForce") == true
	local show = state.enabled and (state.driving or forced)
	if state.gui then state.gui.Enabled = show end
	InputGather.touch.active = show
	if not show then clearTouch() end
end

local function applyEnabled(on: boolean)
	state.enabled = on
	refresh()
end

-- ───────────────────────── public API ─────────────────────────
local MobileHud = {}

function MobileHud.setEnabled(on: boolean)
	applyEnabled(on)
end

function MobileHud.toggle()
	applyEnabled(not state.enabled)
end

function MobileHud.isEnabled(): boolean
	return state.enabled
end

-- Default policy: on for touch devices; the "MobileHudForce" workspace attribute
-- overrides (true forces on, false forces off) for testing on any device.
-- We use `not MouseEnabled` (true mobile + Studio's device emulator both report
-- MouseEnabled=false) rather than `not KeyboardEnabled` — phones and the emulator
-- often still report a keyboard, which made the old check never fire.
local function resolveEnabled(): boolean
	local force = Workspace:GetAttribute("MobileHudForce")
	if typeof(force) == "boolean" then return force end
	return UserInputService.TouchEnabled and not UserInputService.MouseEnabled
end

function MobileHud.attach()
	if state.gui then return end -- already attached
	local lp = Players.LocalPlayer
	if not lp then return end
	local playerGui = lp:WaitForChild("PlayerGui")

	state.gui = buildUI()
	state.gui.Parent = playerGui

	-- Track whether we're driving (mirrors AbilityHUD's kart-folder watch).
	local function updateDriving()
		state.driving = getLocalKart() ~= nil
		refresh()
	end

	-- Bind the Karts folder without YIELDING (a WaitForChild here would block the
	-- whole controller Init phase until karts exist). Resolve it now if present,
	-- otherwise wait for it to appear via a non-blocking ChildAdded listener.
	local function bindFolder(folder: Instance)
		table.insert(state.conns, folder.ChildAdded:Connect(updateDriving))
		table.insert(state.conns, folder.ChildRemoved:Connect(updateDriving))
		updateDriving()
	end
	local existing = Workspace:FindFirstChild("Karts")
	if existing then
		bindFolder(existing)
	else
		local c: RBXScriptConnection
		c = Workspace.ChildAdded:Connect(function(child)
			if child.Name == "Karts" then
				c:Disconnect()
				bindFolder(child)
			end
		end)
		table.insert(state.conns, c)
	end

	-- Live toggle from the workspace attribute (Studio-friendly).
	table.insert(state.conns, Workspace:GetAttributeChangedSignal("MobileHudForce"):Connect(function()
		state.enabled = resolveEnabled()
		refresh()
	end))

	state.enabled = resolveEnabled()
	refresh()
end

function MobileHud.detach()
	for _, c in state.conns do c:Disconnect() end
	state.conns = {}
	if state.gui then state.gui:Destroy(); state.gui = nil end
	clearTouch()
	InputGather.touch.active = false
end

return MobileHud
