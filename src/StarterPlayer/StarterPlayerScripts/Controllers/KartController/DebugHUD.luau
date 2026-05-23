--!strict
--@title: DebugHUD
--@author: wharkk
--@date: 04/30/26
--[[@description:
	Top-left ScreenGui that displays the live kart state: speed in
	studs/s and km/h (1 stud ~ 0.28 m), drift on/off, slip angle in
	degrees (yaw - velDirAngle), boost remaining, coins, surface name,
	on-ground flag, plus airborne lines for the air system. Netcode
	rows surface stalls and lag for diagnostics.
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

local LABEL_ORDER = {
	"Speed", "Drift", "Slip", "Boost", "Sustain", "Coins",
	"Surface", "OnGround", "Air",
	"Stalls", "Lag", "Rollbacks", "RollbackInfo", "Stale",
	"Sync", "SyncStatus", "SnapAge",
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

function DebugHUD.update(state: Types.KartState)
	if not labels.Speed then return end

	local speed = state.velocity
	local slipDeg = math.deg(MathUtil.shortestArcDelta(state.yaw, state.velDirAngle))

	labels.Speed.Text = string.format("Speed: %6.1f studs/s | %6.1f km/h", speed, speed * STUDS_TO_KMH)
	labels.Drift.Text = "Drift: " .. tostring(state.drift)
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
end

function DebugHUD.updateNetcode(stallCount: number, clientLagOffset: number)
	if not labels.Stalls then return end
	labels.Stalls.Text = "Stalls: " .. tostring(stallCount)
	labels.Lag.Text = string.format("Lag: %d ticks", clientLagOffset)
end

function DebugHUD.updateRollbacks(count: number)
	if not labels.Rollbacks then return end
	labels.Rollbacks.Text = "Rollbacks: " .. tostring(count)
end

function DebugHUD.updateRollbackInfo(reason: string, depth: number, posDelta: number, velDelta: number, dirDelta: number)
	if not labels.RollbackInfo then return end
	labels.RollbackInfo.Text = string.format("RB: %s | depth %d | pos %.2f | vel %.1f | dir %.1f", reason, depth, posDelta, velDelta, math.deg(dirDelta))
end

function DebugHUD.updateStale(count: number)
	if not labels.Stale then return end
	labels.Stale.Text = "Stale: " .. tostring(count)
end

-- Per-snap sync diagnostics. snapBehind = distance from predictor to snap
-- pose (the yellow viz line). depth = clientTick - snap.appliedClientTick
-- (replay window). residual = post-replay vs pre-reconcile drift.
function DebugHUD.updateSync(snapBehind: number, replayAdvance: number, residual: number, depth: number)
	if not labels.Sync then return end
	labels.Sync.Text = string.format(
		"Sync: behind %5.1f | replay %5.1f | residual %4.2f | depth %2d",
		snapBehind, replayAdvance, residual, depth)
end

-- Server-reported status from latest snap.
function DebugHUD.updateSyncStatus(stalled: boolean, stallCount: number)
	if not labels.SyncStatus then return end
	if stalled then
		labels.SyncStatus.Text = string.format("ServerStatus: STALLED (waiting for input) | stalls=%d", stallCount)
		labels.SyncStatus.TextColor3 = Color3.fromRGB(255, 120, 80)
	else
		labels.SyncStatus.Text = string.format("ServerStatus: applying | stalls=%d", stallCount)
		labels.SyncStatus.TextColor3 = Color3.fromRGB(120, 220, 120)
	end
end

-- Wall-clock time since the last snap arrived. Spikes mean snap loss.
function DebugHUD.updateSnapAge(ageMs: number)
	if not labels.SnapAge then return end
	local color = if ageMs > 100 then Color3.fromRGB(255, 200, 80) else Color3.fromRGB(220, 220, 220)
	labels.SnapAge.Text = string.format("SnapAge: %4.0fms (last snap)", ageMs)
	labels.SnapAge.TextColor3 = color
end

return DebugHUD
