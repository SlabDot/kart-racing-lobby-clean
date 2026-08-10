--!strict
--@title: HitVignette
--[[@description:
	Screen-edge tint that says something is happening TO YOU. Reads the hostile Effect_* windows the
	server already stamps on your own kart, so every ability that lands -- and every bot that casts
	one -- lights the corners without knowing this file exists. pulse() is the manual door, for beats
	with no effect window behind them (the race banners colour their own wash through it).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MatchScene = Import("Scripts/MatchScene")

local HitVignette = {}

-- One row per hostile effect: the colour its window paints and how hard. Weight is what a full-
-- strength window of that effect looks like; the strongest live row wins the screen, so a stun
-- during a slow reads as the stun.
type Row = { attr: string, color: Color3, weight: number }

local ROWS: { Row } = {
	-- Slow is the ICE family (frost, oil, spikes); the cap is the magnet, so it wears the magnet's
	-- yellow. The colour is the only thing telling you WHAT hit you, so a row's tint should match
	-- the ability you saw, not the fact that you're slower.
	{ attr = "Effect_Slow_Until", color = Color3.fromRGB(90, 195, 255), weight = 0.7 },
	{ attr = "Effect_SpeedCap_Until", color = Color3.fromRGB(255, 200, 45), weight = 0.75 },
	{ attr = "Effect_Slip_Until", color = Color3.fromRGB(110, 220, 90), weight = 0.6 },
	{ attr = "Effect_Pull_Until", color = Color3.fromRGB(255, 90, 90), weight = 0.85 },
	{ attr = "Effect_Stun_Until", color = Color3.fromRGB(255, 65, 65), weight = 1 },
	{ attr = "Effect_BrakesCut_Until", color = Color3.fromRGB(255, 120, 40), weight = 0.85 },
	{ attr = "Effect_Levitate_Until", color = Color3.fromRGB(140, 255, 170), weight = 0.8 },
	{ attr = "Effect_Vortex_Until", color = Color3.fromRGB(170, 90, 255), weight = 0.9 },
	{ attr = "Effect_Twister_Until", color = Color3.fromRGB(170, 90, 255), weight = 0.9 },
	{ attr = "Effect_Tumble_Until", color = Color3.fromRGB(255, 210, 60), weight = 0.75 },
	{ attr = "Effect_Disco_Until", color = Color3.fromRGB(255, 90, 220), weight = 0.7 },
}

-- Peak opacity at the very edge of the screen. The falloff below is what keeps the middle of the
-- track readable -- a vignette that dims the racing line is a worse punishment than the ability.
local EDGE_ALPHA = 0.2
local FALLOFF = NumberSequence.new({
	NumberSequenceKeypoint.new(0, EDGE_ALPHA),
	NumberSequenceKeypoint.new(0.45, 0.78),
	NumberSequenceKeypoint.new(1, 1),
})
local BAND_V = 0.3 -- top/bottom band height, fraction of the screen
local BAND_H = 0.24

-- Snap on, ebb away: the hit has to register on the frame it lands, and the long release is what
-- keeps a pack scrap from strobing.
local ATTACK_TAU = 0.05
local RELEASE_TAU = 0.35
local COLOR_TAU = 0.12
-- Attributes are polled rather than watched: nine AttributeChanged connections would have to be
-- rebound every time the local kart respawns, and a tenth-second of lag on a screen tint is free.
local POLL = 0.1

local player = Players.LocalPlayer

local group: CanvasGroup? = nil
local bands: { Frame } = {}
local level = 0
local target = 0
local color = Color3.new(1, 1, 1)
local targetColor = color
local pulseLevel = 0
local pulseColor: Color3? = nil
local pulseHold = 0
local conn: RBXScriptConnection? = nil
local cachedKart: Model? = nil
local sincePoll = 0

local function band(name: string, size: UDim2, pos: UDim2, anchor: Vector2, rotation: number): Frame
	local f = Instance.new("Frame")
	f.Name = name
	f.Size = size
	f.Position = pos
	f.AnchorPoint = anchor
	f.BackgroundColor3 = Color3.new(1, 1, 1)
	f.BorderSizePixel = 0
	f.Active = false -- sits over the whole HUD now; it must never take a tap
	local g = Instance.new("UIGradient")
	g.Rotation = rotation
	g.Transparency = FALLOFF
	g.Parent = f
	return f
end

local function build(): CanvasGroup?
	local g = group
	if g and g.Parent then return g end
	local pg = player and player:FindFirstChildOfClass("PlayerGui")
	if not pg then return nil end

	local screen = Instance.new("ScreenGui")
	screen.Name = "HitVignette"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	-- Above WinPanel (60) and SharedUI (35), so the wash frames the result screen and the banner
	-- instead of being painted over by them -- which is exactly what hid it on VICTORY and +1 LAP.
	-- Still under Settings (200) and the debug overlays (500): a menu should not be tinted.
	screen.DisplayOrder = 90
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	-- A CanvasGroup, not four tweened frames: the whole vignette fades as ONE surface, so the
	-- corners (where two bands overlap) stay a single blended wash instead of double-darkening
	-- their way to black as the level rises.
	g = Instance.new("CanvasGroup")
	g.Name = "Edges"
	g.Size = UDim2.fromScale(1, 1)
	g.BackgroundTransparency = 1
	g.GroupTransparency = 1
	g.Visible = false
	g.Active = false
	g.Parent = screen

	bands = {
		band("Top", UDim2.fromScale(1, BAND_V), UDim2.fromScale(0.5, 0), Vector2.new(0.5, 0), 90),
		band("Bottom", UDim2.fromScale(1, BAND_V), UDim2.fromScale(0.5, 1), Vector2.new(0.5, 1), 270),
		band("Left", UDim2.fromScale(BAND_H, 1), UDim2.fromScale(0, 0.5), Vector2.new(0, 0.5), 0),
		band("Right", UDim2.fromScale(BAND_H, 1), UDim2.fromScale(1, 0.5), Vector2.new(1, 0.5), 180),
	}
	for _, f in bands do
		f.Parent = g
	end
	screen.Parent = pg
	group = g
	return g
end

local function localKart(): Model?
	local k = cachedKart
	if k and k.Parent then return k end
	cachedKart = if player then MatchScene.findByOwner(player.UserId) else nil
	return cachedKart
end

-- Strongest hostile window currently riding the local kart.
local function poll()
	local kart = localKart()
	if not kart then
		target = 0
		return
	end
	local now = workspace:GetServerTimeNow()
	local best, bestColor = 0, targetColor
	for _, row in ROWS do
		local until_ = kart:GetAttribute(row.attr)
		if typeof(until_) == "number" and until_ > now and row.weight > best then
			best, bestColor = row.weight, row.color
		end
	end
	target = best
	if best > 0 then targetColor = bestColor end
end

local function step(dt: number)
	dt = math.clamp(dt, 0, 1 / 15)
	sincePoll += dt
	if sincePoll >= POLL then
		sincePoll = 0
		poll()
	end

	if pulseHold > 0 then
		pulseHold -= dt
	else
		pulseLevel -= pulseLevel * (1 - math.exp(-dt / RELEASE_TAU))
		if pulseLevel < 1e-3 then
			pulseLevel = 0
			pulseColor = nil
		end
	end

	local want = math.max(target, pulseLevel)
	local tau = if want > level then ATTACK_TAU else RELEASE_TAU
	level += (want - level) * (1 - math.exp(-dt / tau))

	local g = group
	if not g then return end
	if level < 5e-3 and want <= 0 then
		level = 0
		g.Visible = false
		return
	end

	local wantColor = if pulseLevel > target and pulseColor then pulseColor else targetColor
	color = color:Lerp(wantColor, 1 - math.exp(-dt / COLOR_TAU))
	for _, f in bands do
		f.BackgroundColor3 = color
	end
	g.GroupTransparency = 1 - level
	g.Visible = true
end

local started = false

local function ensureLoop()
	if conn or not player then return end
	if not build() then
		-- PlayerGui isn't up yet at boot; the first step() that finds it wires the rest.
		task.delay(1, build)
	end
	conn = RunService.RenderStepped:Connect(function(dt)
		if not group or not group.Parent then
			group = nil
			build()
		end
		step(dt)
	end)
end

-- Flare for a beat with no effect window behind it: a hit that leaves no lasting status, or a race
-- moment (a lap tick, the result banner). holdSec keeps it at full before the release, so a verdict
-- can sit under its banner instead of flashing past it.
function HitVignette.pulse(tint: Color3, strength: number, holdSec: number?)
	if strength <= 0 then return end
	ensureLoop()
	if strength >= pulseLevel then
		pulseLevel = math.clamp(strength, 0, 1)
		pulseColor = tint
		pulseHold = math.max(holdSec or 0, 0)
	end
end

function HitVignette.start()
	if started then return end
	started = true
	ensureLoop()
end

function HitVignette.stop()
	if conn then
		conn:Disconnect()
		conn = nil
	end
	started = false
end

return HitVignette
