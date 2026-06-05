--!strict
--@title: DebugHUD
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Top-left overlay mirroring live kart state for debugging. An extra ground-probe
	panel toggles on the "Kart_GroundY" attribute; its labels build lazily on first show.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))

local DebugHUD = {}

local KMH_PER_STUD = 1.008
local ROW_HEIGHT = 26
local TOP_PAD = 12

-- Main rows, in display order, each with a formatter from the state.
local ROWS: { { key: string, fmt: (Types.KartState) -> string } } = {
	{ key = "Speed", fmt = function(s)
		return string.format("Speed: %6.1f studs/s | %6.1f km/h", s.velocity, s.velocity * KMH_PER_STUD)
	end },
	{ key = "Drift", fmt = function(s)
		local dir = if s.driftDir > 0 then "R" elseif s.driftDir < 0 then "L" else "-"
		return string.format("Drift: %s dir=%s tier=%d chg=%.0f", tostring(s.drift), dir, s.driftTier, s.driftCharge)
	end },
	{ key = "Slip", fmt = function(s)
		return string.format("Slip:  %+5.1f deg", math.deg(MathUtil.shortestArcDelta(s.yaw, s.velDirAngle)))
	end },
	{ key = "Boost", fmt = function(s)
		return string.format("Boost: %.2fs (mag %d)", s.boostTimer, math.floor(s.boostMagnitude + 0.5))
	end },
	{ key = "Sustain", fmt = function(s)
		return string.format("Sustain: %.2fs bonus %5.2f", s.sustainTimer, s.sustainBonus)
	end },
	{ key = "Coins", fmt = function(s) return "Coins: " .. tostring(s.coins) end },
	{ key = "Surface", fmt = function(s) return "Surface: " .. (s.surfaceName or "-") end },
	{ key = "OnGround", fmt = function(s) return "OnGround: " .. tostring(s.onGround) end },
	{ key = "Air", fmt = function(s)
		if s.onGround then return "Air: grounded" end
		local h = if s.airHorizontalVel then s.airHorizontalVel.Magnitude else 0
		return string.format("Air: airborne | vY %5.1f | h %5.1f", s.verticalVel, h)
	end },
}

-- Ground-probe panel rows.
local GROUND_ROWS = { "GY_KartY", "GY_Normal", "GY_NormalAngle", "GY_Surface" }

local gui: ScreenGui? = nil
local rowLabels: { [string]: TextLabel } = {}
local groundShown = false

local function newRow(parent: ScreenGui, key: string, y: number): TextLabel
	local l = Instance.new("TextLabel")
	l.Name = key
	l.Size = UDim2.fromOffset(380, 22)
	l.Position = UDim2.fromOffset(12, y)
	l.BackgroundColor3 = Color3.new(0, 0, 0)
	l.BackgroundTransparency = 0.4
	l.BorderSizePixel = 0
	l.Font = Enum.Font.Code
	l.TextSize = 16
	l.TextColor3 = Color3.fromRGB(220, 220, 220)
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.Text = key .. ":"
	l.Parent = parent
	return l
end

function DebugHUD.create()
	if gui then return end
	local pg = Players.LocalPlayer:WaitForChild("PlayerGui")
	local g = Instance.new("ScreenGui")
	g.Name = "KartDebugHUD"
	g.ResetOnSpawn = false
	g.Parent = pg
	gui = g
	for i, row in ROWS do
		rowLabels[row.key] = newRow(g, row.key, TOP_PAD + (i - 1) * ROW_HEIGHT)
	end
end

local function ensureGroundRows()
	if not gui or rowLabels.GY_KartY then return end
	-- Stacked under the main rows with a one-row gap.
	local baseY = TOP_PAD + (#ROWS + 1) * ROW_HEIGHT
	for i, key in GROUND_ROWS do
		rowLabels[key] = newRow(gui, key, baseY + (i - 1) * ROW_HEIGHT)
	end
end

local function showGroundRows(visible: boolean)
	for _, key in GROUND_ROWS do
		local l = rowLabels[key]
		if l then l.Visible = visible end
	end
end

function DebugHUD.update(state: Types.KartState)
	if not rowLabels.Speed then return end

	-- Gated on a debug flag so it's off during normal play; format only while visible.
	local show = workspace:GetAttribute("Kart_Viz") == true
		or workspace:GetAttribute("Kart_GroundY") == true
	for _, row in ROWS do
		local l = rowLabels[row.key]
		if l then
			l.Visible = show
			if show then l.Text = row.fmt(state) end
		end
	end
	if not show then
		showGroundRows(false)
		return
	end

	local on = workspace:GetAttribute("Kart_GroundY") == true
	if on ~= groundShown then
		groundShown = on
		print(string.format("[KartDebug] Ground HUD %s", if on then "shown" else "hidden"))
	end
	if on then
		ensureGroundRows()
		showGroundRows(true)
		local n = state.lastGroundNormal or Vector3.yAxis
		rowLabels.GY_KartY.Text = string.format("KartY:     %8.3f", state.position.Y)
		rowLabels.GY_Normal.Text = string.format("Normal:    (%+5.3f, %+5.3f, %+5.3f)", n.X, n.Y, n.Z)
		rowLabels.GY_NormalAngle.Text = string.format("Tilt:      %5.2f deg", math.deg(math.acos(math.clamp(n.Y, -1, 1))))
		rowLabels.GY_Surface.Text = "Surface:   " .. (state.surfaceName or "-")
	elseif rowLabels.GY_KartY then
		showGroundRows(false)
	end
end

return DebugHUD
