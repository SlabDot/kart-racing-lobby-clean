--!strict
--@title: DebugHUD
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Top-left overlay mirroring live kart state for debugging. An extra ground-probe
	panel toggles on the "Kart_GroundY" attribute; its labels build lazily on first show.
	Visuals are authored at StarterGui.KartDebugHUD (Root frame, one TextLabel per row
	named by key; GY_* ground rows hidden). Missing GUI disables the HUD gracefully.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local DebugFlags = require(Kart:WaitForChild("Util"):WaitForChild("DebugFlags"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local HudScale = Import("HudScale")
local Log = Import("Scripts/Log")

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
local root: Instance? = nil
local rowLabels: { [string]: TextLabel } = {}
local groundShown = false
-- Tracks last frame's visibility so the (normal-play) hidden path skips the
-- per-tick Visible writes to every row instead of re-hiding already-hidden labels.
local lastShown = false

function DebugHUD.create()
	if gui then return end
	local pg = Players.LocalPlayer:WaitForChild("PlayerGui")
	-- Authored GUI (StarterGui.KartDebugHUD). Missing → disable the HUD gracefully.
	local g = pg:WaitForChild("DebugUI", 10) and pg:FindFirstChild("KartDebugHUD", true) :: Frame?
	local r = g and g:FindFirstChild("Root")
	if not (g and r) then
		warn("[DebugHUD] DebugUI.KartDebugHUD missing expected structure; HUD disabled")
		return
	end
	gui = g
	root = r
	-- Shrink the stat stack on small / mobile viewports.
	HudScale.attach(r :: GuiObject)
	for _, row in ROWS do
		rowLabels[row.key] = r:FindFirstChild(row.key, true) :: TextLabel
	end
end

local function ensureGroundRows()
	if not root or rowLabels.GY_KartY then return end
	-- Find the authored (hidden) ground rows on first show.
	for _, key in GROUND_ROWS do
		rowLabels[key] = (root :: Instance):FindFirstChild(key, true) :: TextLabel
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
	local show = DebugFlags.read("Viz") or DebugFlags.read("GroundY")
	-- Normal play (hidden): nothing to do once the rows are already hidden — skip the
	-- per-tick Visible writes entirely.
	if not show then
		if lastShown then
			for _, row in ROWS do
				local l = rowLabels[row.key]
				if l then l.Visible = false end
			end
			showGroundRows(false)
			lastShown = false
		end
		return
	end
	lastShown = true
	for _, row in ROWS do
		local l = rowLabels[row.key]
		if l then
			l.Visible = true
			l.Text = row.fmt(state)
		end
	end

	local on = DebugFlags.read("GroundY")
	if on ~= groundShown then
		groundShown = on
		Log.printf("[KartDebug] Ground HUD %s", if on then "shown" else "hidden")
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
