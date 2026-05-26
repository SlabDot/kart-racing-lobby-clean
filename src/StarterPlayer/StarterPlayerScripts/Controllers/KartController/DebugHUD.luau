--!strict
--@title: DebugHUD
--@author: wharkk
--@date: 04/30/26
--[[@description:
	Top-left ScreenGui that displays the live kart state: speed in
	studs/s and km/h (1 stud ~ 0.28 m), drift on/off, slip angle in
	degrees (yaw - velDirAngle), boost remaining, coins, surface name,
	on-ground flag, plus airborne lines for the air system.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))

local DebugHUD = {}

local STUDS_TO_KMH = 1.008

local screenGui: ScreenGui? = nil
local labels: { [string]: TextLabel } = {}
local lastGroundYOn: boolean = false

local LABEL_ORDER = {
	"Speed", "Drift", "Slip", "Boost", "Sustain", "Coins",
	"Surface", "OnGround", "Air",
}

-- Optional Ground-Y panel: toggled by workspace attribute "Kart_GroundY"
-- (bound to F5 in InputGather). Lazy-created on first toggle-on so
-- there's no UI cost for players who never enable it. Numbers refresh
-- every DebugHUD.update; visibility is driven off the attribute.
local GROUND_Y_LABEL_ORDER = {
	"GY_KartY", "GY_Normal", "GY_NormalAngle", "GY_Surface",
}

local function makeLabel(parent: ScreenGui, name: string, y: number): TextLabel
	local label = Instance.new("TextLabel")
	label.Name = name
	label.Size = UDim2.fromOffset(380, 22)
	label.Position = UDim2.fromOffset(12, y)
	label.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	label.BackgroundTransparency = 0.4
	label.BorderSizePixel = 0
	label.Font = Enum.Font.Code
	label.TextSize = 16
	label.TextColor3 = Color3.fromRGB(220, 220, 220)
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.Text = name .. ":"
	label.Parent = parent
	return label
end

function DebugHUD.create()
	if screenGui then return end
	local pg = Players.LocalPlayer:WaitForChild("PlayerGui")
	local gui = Instance.new("ScreenGui")
	gui.Name = "KartDebugHUD"
	gui.ResetOnSpawn = false
	gui.Parent = pg
	screenGui = gui

	for i, name in LABEL_ORDER do
		labels[name] = makeLabel(gui, name, 12 + (i - 1) * 26)
	end
end

local function ensureGroundYLabels()
	if not screenGui then return end
	if labels.GY_KartY then return end
	-- Stack the ground-Y panel below the standard labels with a small gap.
	local baseY = 12 + (#LABEL_ORDER + 1) * 26
	for i, name in GROUND_Y_LABEL_ORDER do
		labels[name] = makeLabel(screenGui, name, baseY + (i - 1) * 26)
	end
end

local function setGroundYVisible(visible: boolean)
	for _, name in GROUND_Y_LABEL_ORDER do
		local lbl = labels[name]
		if lbl then lbl.Visible = visible end
	end
end

function DebugHUD.update(state: Types.KartState)
	if not labels.Speed then return end

	local speed = state.velocity
	local slipDeg = math.deg(MathUtil.shortestArcDelta(state.yaw, state.velDirAngle))

	labels.Speed.Text = string.format("Speed: %6.1f studs/s | %6.1f km/h", speed, speed * STUDS_TO_KMH)
	local driftDirLabel = if state.driftDir > 0 then "R" elseif state.driftDir < 0 then "L" else "-"
	labels.Drift.Text = string.format("Drift: %s dir=%s tier=%d chg=%.0f",
		tostring(state.drift), driftDirLabel, state.driftTier, state.driftCharge)
	labels.Slip.Text = string.format("Slip:  %+5.1f deg", slipDeg)
	labels.Boost.Text = string.format("Boost: %.2fs (mag %d)", state.boostTimer, math.floor(state.boostMagnitude + 0.5))
	labels.Sustain.Text = string.format("Sustain: %.2fs bonus %5.2f", state.sustainTimer, state.sustainBonus)
	labels.Coins.Text = "Coins: " .. tostring(state.coins)
	labels.Surface.Text = "Surface: " .. (state.surfaceName or "-")
	labels.OnGround.Text = "OnGround: " .. tostring(state.onGround)

	local airDesc: string
	if state.onGround then
		airDesc = "grounded"
	else
		local airV = state.airHorizontalVel
		local hSpeed = if airV then airV.Magnitude else 0
		airDesc = string.format("airborne | vY %5.1f | h %5.1f", state.verticalVel, hSpeed)
	end
	labels.Air.Text = "Air: " .. airDesc

	-- Ground panel — toggled by P (workspace.Kart_GroundY). Shows the
	-- kart's current Y and the surface normal it's tilting to.
	local groundYOn = workspace:GetAttribute("Kart_GroundY") == true
	if groundYOn ~= lastGroundYOn then
		lastGroundYOn = groundYOn
		print(string.format("[KartDebug] Ground HUD %s",
			if groundYOn then "shown" else "hidden"))
	end
	if groundYOn then
		ensureGroundYLabels()
		setGroundYVisible(true)
		local n = state.lastGroundNormal or Vector3.yAxis
		local angleDeg = math.deg(math.acos(math.clamp(n.Y, -1, 1)))
		labels.GY_KartY.Text       = string.format("KartY:     %8.3f", state.position.Y)
		labels.GY_Normal.Text      = string.format("Normal:    (%+5.3f, %+5.3f, %+5.3f)", n.X, n.Y, n.Z)
		labels.GY_NormalAngle.Text = string.format("Tilt:      %5.2f deg", angleDeg)
		labels.GY_Surface.Text     = "Surface:   " .. (state.surfaceName or "-")
	elseif labels.GY_KartY then
		setGroundYVisible(false)
	end
end

return DebugHUD
