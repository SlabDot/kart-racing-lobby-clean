--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: KartController.MobileHud
--[[
	On-screen touch HUD for phones/tablets: steer/gas/brake/drift + Unstuck, feeding
	InputGather.touch (OR'd on top of the keyboard, so the sim is unchanged). The VISUALS
	are now AUTHORED at StarterGui.MobileHud (6 styled TextButtons named SteerLeft/SteerRight/
	Gas/Brake/Drift/Unstuck) — swap art there freely. This driver only finds those buttons
	and wires each to InputGather.touch via bindHold(); a missing GUI just disables the HUD.
	Shown on touch devices; the "MobileHudForce" attribute forces on/off for testing. Ability
	fire is NOT here -- AbilityHUD already has a touch button.
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local InputGather = require(script.Parent:WaitForChild("InputGather"))
local HudScale = require(script.Parent.Parent:WaitForChild("HudScale"))

-- Press/release tint applied to the authored buttons (the rest of each button's look
-- lives in StarterGui.MobileHud).
local HELD = Color3.fromRGB(34, 200, 255) -- cyan accent on press
local HELD_ALPHA = 0.1
local IDLE = Color3.fromRGB(20, 23, 30)
local IDLE_ALPHA = 0.35

local state = {
	gui = nil :: ScreenGui?,
	conns = {} :: { RBXScriptConnection },
	enabled = false, -- master switch (auto / forced)
	driving = false, -- local kart present
	held = { left = false, right = false },
}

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
		button.BackgroundColor3 = HELD
		button.BackgroundTransparency = HELD_ALPHA
		onDown()
	end
	local function release()
		activeInput = nil
		button.BackgroundColor3 = IDLE
		button.BackgroundTransparency = IDLE_ALPHA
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

-- Find the authored buttons and wire each to InputGather.touch. Each button is
-- optional, so a partial GUI still wires whatever exists.
local function wireControls(gui: ScreenGui)
	local function btn(name: string): GuiButton?
		local b = gui:FindFirstChild(name, true) -- recursive: buttons live under Controls
		return if b and b:IsA("GuiButton") then b else nil
	end
	local steerL, steerR = btn("SteerLeft"), btn("SteerRight")
	local gas, brake, drift, unstuck = btn("Gas"), btn("Brake"), btn("Drift"), btn("Unstuck")
	if steerL then
		bindHold(steerL, function() state.held.left = true; recomputeSteer() end,
			function() state.held.left = false; recomputeSteer() end)
	end
	if steerR then
		bindHold(steerR, function() state.held.right = true; recomputeSteer() end,
			function() state.held.right = false; recomputeSteer() end)
	end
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
	if unstuck then
		bindTap(unstuck, function() InputGather.requestUnstuck() end)
	end
end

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

-- Visible when enabled AND (driving OR forced). Gating on "driving" means a hidden
-- HUD never leaves a phantom input held; MobileHudForce bypasses it for PC testing.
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

-- On for touch devices, overridden by MobileHudForce. Uses `not MouseEnabled`
-- (true on mobile + Studio's emulator), not `not KeyboardEnabled`: phones and the
-- emulator often still report a keyboard, which made that check never fire.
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

	local gui = playerGui:WaitForChild("MobileHud", 10) :: ScreenGui?
	if not gui then
		warn("[MobileHud] StarterGui.MobileHud not found; touch HUD disabled")
		return
	end
	state.gui = gui
	gui.Enabled = false
	-- Scale the whole control cluster to the viewport (kept tappable on phones).
	local controls = gui:FindFirstChild("Controls")
	if controls and controls:IsA("GuiObject") then
		HudScale.attach(controls, { min = 0.7, max = 1.1 })
	end
	wireControls(gui)

	-- Track whether we're driving (mirrors AbilityHUD's kart-folder watch).
	local function updateDriving()
		state.driving = getLocalKart() ~= nil
		refresh()
	end

	-- Bind the Karts folder without yielding (a WaitForChild would block controller
	-- Init until karts exist); resolve now if present, else via a ChildAdded listener.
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
	-- The GUI is authored (StarterGui), not ours to destroy — just hide it.
	if state.gui then state.gui.Enabled = false end
	state.gui = nil
	clearTouch()
	InputGather.touch.active = false
end

return MobileHud
