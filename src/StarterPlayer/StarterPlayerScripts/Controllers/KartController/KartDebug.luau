--!strict
--@title: KartDebug
--[[
	Unified kart debug system. Single entry point for HUD + in-world
	arrows + event logging.

	Architecture:
	  * HUD = ScreenGui in the corner with text rows (always readable, no
	    occlusion of the kart). Categorized sections — only enabled ones
	    render.
	  * Viz = matte (non-glow) arrows / spheres / lines in the world,
	    drawn via DebugViz primitives. Auto-clean via Debris.
	  * Log = throttled prints to Output, categorized so noise can be
	    filtered.

	Categories (toggle via KartDebug.Categories):
	  movement   yaw, velocity, steering input arrows + HUD speed/slip
	  walls      wall contact spheres + force arrow + HUD wall info
	  ground     ground normal arrow + HUD surface info
	  log        per-event console prints

	Public:
	  KartDebug.setup()                 — one-time HUD init
	  KartDebug.update(opts)            — per render frame
	  KartDebug.logEvent(cat, msg)      — throttled console log
	  KartDebug.setEnabled(bool)        — master switch
	  KartDebug.Categories.<cat> = bool — per-cat toggle (live)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local MathUtil = require(Kart:WaitForChild("MathUtil"))

local DebugViz = require(script.Parent:WaitForChild("DebugViz"))

local KART_PROBE_TAG = "KartProbe"

local KartDebug = {}

KartDebug.Enabled = true

KartDebug.Categories = {
	movement = true,
	walls = true,
	ground = false,
	log = false,
}

local COLORS = {
	yaw       = Color3.fromRGB(255, 150, 50),
	velocity  = Color3.fromRGB(255, 220, 50),
	input     = Color3.fromRGB(80, 200, 255),
	wall      = Color3.fromRGB(255, 60, 60),
	wallFloor = Color3.fromRGB(80, 220, 100),
	slide     = Color3.fromRGB(180, 255, 100),
	ground    = Color3.fromRGB(160, 100, 255),
	hudOk     = Color3.fromRGB(220, 220, 220),
	hudWarn   = Color3.fromRGB(255, 200, 60),
	hudErr    = Color3.fromRGB(255, 80, 80),
}

-- ===== HUD =====
local hud = nil :: any

local function row(parent: Instance, name: string, y: number): TextLabel
	local t = Instance.new("TextLabel")
	t.Name = name
	t.AnchorPoint = Vector2.new(0, 0)
	t.Position = UDim2.fromOffset(8, y)
	t.Size = UDim2.fromOffset(360, 18)
	t.BackgroundTransparency = 1
	t.Font = Enum.Font.RobotoMono
	t.TextSize = 14
	t.TextXAlignment = Enum.TextXAlignment.Left
	t.TextColor3 = COLORS.hudOk
	t.TextStrokeTransparency = 0.3
	t.TextStrokeColor3 = Color3.new(0, 0, 0)
	t.Text = ""
	t.Parent = parent
	return t
end

function KartDebug.setup()
	if hud then return end
	local lp = Players.LocalPlayer
	if not lp then return end
	local pg = lp:WaitForChild("PlayerGui")
	local gui = Instance.new("ScreenGui")
	gui.Name = "KartDebugHUD"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 9999
	gui.Parent = pg
	local frame = Instance.new("Frame")
	frame.Name = "Panel"
	frame.AnchorPoint = Vector2.new(0, 0)
	frame.Position = UDim2.fromOffset(8, 8)
	frame.Size = UDim2.fromOffset(380, 140)
	frame.BackgroundTransparency = 0.5
	frame.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	frame.BorderSizePixel = 0
	frame.Parent = gui

	hud = {
		gui = gui,
		frame = frame,
		title = row(frame, "title", 4),
		speed = row(frame, "speed", 22),
		yaw   = row(frame, "yaw",   40),
		input = row(frame, "input", 58),
		wall  = row(frame, "wall",  76),
		ground = row(frame, "ground", 94),
		extra = row(frame, "extra", 112),
	}
	hud.title.Text = "KART DEBUG"
	hud.title.TextColor3 = Color3.fromRGB(160, 220, 255)
end

-- ===== Vector drawing helpers (matte, non-glow via DebugViz Material change) =====
local function arrow(origin: Vector3, dir: Vector3, length: number, color: Color3, label: string?)
	if dir.Magnitude < 1e-4 then return end
	DebugViz.drawArrow(origin, dir.Unit * length, color, label)
end

-- ===== Per-frame update =====
type UpdateOpts = {
	state: any,
	stats: any,
	input: any,
	kartModel: Model,
	overlapProbe: BasePart?,
	world: any,
	stuckTicks: number?,
}

function KartDebug.update(opts: UpdateOpts)
	if not KartDebug.Enabled then
		if hud and hud.frame.Visible then hud.frame.Visible = false end
		return
	end
	if hud and not hud.frame.Visible then hud.frame.Visible = true end

	local state = opts.state
	local input = opts.input
	local origin = state.position
	local yawDir = Vector3.new(-math.cos(state.yaw), 0, math.sin(state.yaw))

	-- HUD text
	if hud then
		local slipDeg = math.deg(MathUtil.shortestArcDelta(state.velDirAngle, state.yaw))
		hud.speed.Text = string.format("v=%6.1f   slip=%5.1f°", state.velocity, slipDeg)
		hud.yaw.Text = string.format("yaw=%6.1f°   velDir=%6.1f°",
			math.deg(state.yaw), math.deg(state.velDirAngle))
		hud.input.Text = string.format("input  thr=%s brk=%s drift=%s steer=%+.2f",
			tostring(input and input.throttle or false),
			tostring(input and input.brake or false),
			tostring(input and input.drift or false),
			input and input.steer or 0)
		hud.wall.Text = string.format("wall=%s   collided=%s   stuck=%dt",
			tostring(state.wallHitFlag),
			tostring(state.collidedThisTick),
			opts.stuckTicks or 0)
		hud.wall.TextColor3 = if state.wallHitFlag then COLORS.hudWarn else COLORS.hudOk
		hud.ground.Text = string.format("onGround=%s   surface=%s   vY=%6.2f",
			tostring(state.onGround),
			state.surfaceName or "?",
			state.verticalVel or 0)
		hud.extra.Text = string.format("pos=(%.0f, %.1f, %.0f)   bias=%.2f",
			state.position.X, state.position.Y, state.position.Z,
			state.groundYBias or 0)
	end

	-- ── Movement arrows ──
	if KartDebug.Categories.movement then
		-- Yaw (orange): kart's body facing direction, fixed length 5.
		DebugViz.drawArrow(origin + Vector3.new(0, 4, 0), yawDir * 5,
			COLORS.yaw, "yaw")
		-- Velocity (yellow): length proportional to speed.
		if math.abs(state.velocity) > 0.3 then
			local velDir = Vector3.new(-math.cos(state.velDirAngle), 0, math.sin(state.velDirAngle))
			local len = math.clamp(math.abs(state.velocity) * 0.08, 1, 8)
			DebugViz.drawArrow(origin + Vector3.new(0, 5, 0), velDir * len,
				COLORS.velocity, string.format("v %.0f", state.velocity))
		end
		-- Input (cyan): perpendicular to yaw, scales with steer amount.
		local steer = input and input.steer or 0
		if math.abs(steer) > 0.05 then
			local rightOfYaw = Vector3.new(-yawDir.Z, 0, yawDir.X)
			DebugViz.drawArrow(origin + Vector3.new(0, 3, 0), rightOfYaw * steer * 3,
				COLORS.input, "steer")
		end
	end

	-- ── Wall arrows / contacts ──
	if KartDebug.Categories.walls and opts.overlapProbe and opts.overlapProbe.Parent then
		local probe = opts.overlapProbe
		-- Forward sweep ray at probe Y.
		local rcp = RaycastParams.new()
		rcp.FilterType = Enum.RaycastFilterType.Exclude
		rcp.FilterDescendantsInstances = { opts.kartModel,
			Players.LocalPlayer and Players.LocalPlayer.Character or nil }
		local fwdStart = Vector3.new(origin.X, probe.Position.Y, origin.Z)
		local hit = workspace:Raycast(fwdStart, yawDir * 8, rcp)
		if hit then
			local isWall = hit.Normal.Y <= 0.7
			local color = if isWall then COLORS.wall else COLORS.wallFloor
			DebugViz.drawLine(fwdStart, hit.Position, color, 0.08, nil,
				string.format("%s d=%.1f", if isWall then "WALL" else "floor", hit.Distance))
			DebugViz.drawSphere(hit.Position, 0.35, color, 0.2, nil)
			if isWall then
				-- Normal arrow at hit point — the wall's push direction.
				DebugViz.drawArrow(hit.Position, hit.Normal * 2.5, COLORS.wall, "normal")
			end
		else
			DebugViz.drawLine(fwdStart, fwdStart + yawDir * 8,
				Color3.fromRGB(100, 100, 100), 0.04, nil, "clear")
		end

		-- Slide direction arrow when actively scraping (only meaningful
		-- when motion direction differs from yaw direction noticeably).
		if state.wallHitFlag and math.abs(state.velocity) > 1 then
			local velDir = Vector3.new(-math.cos(state.velDirAngle), 0, math.sin(state.velDirAngle))
			DebugViz.drawArrow(origin + Vector3.new(0, 6, 0), velDir * 5,
				COLORS.slide, "slide")
		end

		-- Overlap contact spheres at the actual touched parts.
		if opts.world and opts.world.overlapParams then
			local parts = workspace:GetPartsInPart(probe, opts.world.overlapParams)
			for _, part in parts do
				if part == probe then continue end
				if CollectionService:HasTag(part, KART_PROBE_TAG) then continue end
				local toPart = part.Position - origin
				if toPart.Magnitude < 0.01 then continue end
				local prcp = RaycastParams.new()
				prcp.FilterType = Enum.RaycastFilterType.Include
				prcp.FilterDescendantsInstances = { part }
				local pHit = workspace:Raycast(origin, toPart * 2, prcp)
				local isWall = false
				local label = "?"
				local point = part.Position
				if pHit then
					point = pHit.Position
					if pHit.Normal.Y > 0.7 then
						label = string.format("floor nY=%.2f", pHit.Normal.Y)
					elseif pHit.Normal.Y < -0.3 then
						label = string.format("ceiling nY=%.2f", pHit.Normal.Y)
					elseif pHit.Position.Y > origin.Y + 2.0 then
						label = "overhead"
					else
						isWall = true
						label = string.format("WALL nY=%.2f", pHit.Normal.Y)
					end
				end
				local probeLevel = Vector3.new(point.X, origin.Y, point.Z)
				local color = if isWall then COLORS.wall else COLORS.wallFloor
				DebugViz.drawSphere(probeLevel, 0.35, color, 0.3, label)
				DebugViz.drawLine(origin, probeLevel, color, 0.06, nil)
			end
		end
	end

	-- ── Ground arrows ──
	if KartDebug.Categories.ground then
		local n = state.lastGroundNormal
		if n and n.Magnitude > 1e-3 then
			local color = if state.onGround then COLORS.ground else COLORS.hudErr
			DebugViz.drawArrow(origin, n * 5, color, "ground normal")
		end
	end
end

-- ===== Logging (throttled per-category) =====
local lastLogAt: { [string]: number } = {}
local LOG_INTERVAL = 0.5

function KartDebug.logEvent(category: string, msg: string)
	if not KartDebug.Categories.log then return end
	local now = os.clock()
	local key = category
	local last = lastLogAt[key] or 0
	if now - last < LOG_INTERVAL then return end
	lastLogAt[key] = now
	print(string.format("[KartDebug:%s] %s", category, msg))
end

function KartDebug.setEnabled(b: boolean)
	KartDebug.Enabled = b
end

return KartDebug
