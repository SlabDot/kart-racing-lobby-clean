--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartDebug
--[[
	Unified kart debug: corner HUD text rows + in-world arrows/spheres (via DebugViz,
	auto-cleaned by Debris). Per-category toggles in KartDebug.Categories (movement /
	walls / ground). setup() inits the HUD once; update(opts) runs per frame.
	HUD visuals are authored at StarterGui.KartDebugPanelHUD (Panel frame, named rows
	title/speed/yaw/input/wall/ground/extra). Missing GUI disables only the text
	overlay; in-world DebugViz still runs.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local WallClassify = require(Kart:WaitForChild("Sim"):WaitForChild("Wall"):WaitForChild("WallClassify"))
local WallProbe = require(Kart:WaitForChild("Sim"):WaitForChild("Wall"):WaitForChild("WallProbe"))
local DebugFlags = require(Kart:WaitForChild("Util"):WaitForChild("DebugFlags"))

local DebugViz = require(script.Parent:WaitForChild("DebugViz"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local HudScale = Import("HudScale")
local Log = Import("Scripts/Log")

local KART_PROBE_TAG = "KartProbe"

local KartDebug = {}

KartDebug.Enabled = false -- retired: DebugHUD is the single debug overlay (gate via UiConfig.Debug). Set true to revive.

KartDebug.Categories = {
	movement = false,
	walls = false,
	ground = false,
}

-- Last frame's averaged groundY so the ground-debug block can log jumps.
local lastAvgY: number? = nil
local SNAP_DELTA_THRESHOLD = 0.15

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

local hud = nil :: any

function KartDebug.setup()
	if not KartDebug.Enabled then return end -- retired by default; nothing to build (no warn)
	if hud then return end
	local lp = Players.LocalPlayer
	if not lp then return end
	local pg = lp:WaitForChild("PlayerGui")
	-- Authored GUI (StarterGui.KartDebugPanelHUD). Missing → disable the text HUD gracefully.
	local gui = pg:WaitForChild("KartDebugPanelHUD", 2) :: ScreenGui?
	local frame = gui and gui:FindFirstChild("Panel") :: Frame?
	if not (gui and frame) then
		warn("[KartDebug] StarterGui.KartDebugPanelHUD missing expected structure; text HUD disabled")
		return
	end
	-- Shrink the panel on small / mobile viewports.
	HudScale.attach(frame :: GuiObject)

	local function row(name: string): TextLabel
		return frame:FindFirstChild(name, true) :: TextLabel
	end

	hud = {
		gui = gui,
		frame = frame,
		title = row("title"),
		speed = row("speed"),
		yaw   = row("yaw"),
		input = row("input"),
		wall  = row("wall"),
		ground = row("ground"),
		extra = row("extra"),
	}
	hud.title.Text = "KART DEBUG"
	hud.title.TextColor3 = Color3.fromRGB(160, 220, 255)
end

local function arrow(origin: Vector3, dir: Vector3, length: number, color: Color3, label: string?)
	if dir.Magnitude < 1e-4 then return end
	DebugViz.drawArrow(origin, dir.Unit * length, color, label)
end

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
	local yawDir = MathUtil.forwardFromYaw(state.yaw)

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
		hud.wall.Text = string.format("wall=%s slide=%s push=%s part=%s amt=%.2f",
			tostring(state.wallHitFlag),
			state.wallSlideSource or "-",
			state.wallPushSource or "-",
			state.wallContactPart or "-",
			state.wallResponseAmount or 0)
		hud.wall.TextColor3 = if state.wallHitFlag then COLORS.hudWarn else COLORS.hudOk
		local dv = state.velocityDelta or 0
		local reason = state.stopReason or "-"
		hud.speed.Text = string.format("v=%6.1f  dv=%+5.1f  why=%s",
			state.velocity, dv, reason)
		hud.ground.Text = string.format("onGround=%s   surface=%s   vY=%6.2f",
			tostring(state.onGround),
			state.surfaceName or "?",
			state.verticalVel or 0)
		hud.extra.Text = string.format("pos=(%.0f, %.1f, %.0f)",
			state.position.X, state.position.Y, state.position.Z)
	end

	-- ── Movement arrows ──
	if KartDebug.Categories.movement then
		-- Yaw (orange): kart's body facing direction, fixed length 5.
		DebugViz.drawArrow(origin + Vector3.new(0, 4, 0), yawDir * 5,
			COLORS.yaw, "yaw")
		-- Velocity (yellow): length proportional to speed.
		if math.abs(state.velocity) > 0.3 then
			local velDir = MathUtil.forwardFromYaw(state.velDirAngle)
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
		-- Forward look-ahead sweep: walk rays forward, skipping past each hit to find
		-- the next, labelling each so a misclassified ramp/stair is easy to spot.
		local LOOKAHEAD = 50
		local restingY = (opts.stats and opts.stats.RestingYOffset) or 0
		local rcp = RaycastParams.new()
		rcp.FilterType = Enum.RaycastFilterType.Exclude
		rcp.FilterDescendantsInstances = { opts.kartModel,
			Players.LocalPlayer and Players.LocalPlayer.Character or nil }
		local fwdStart = Vector3.new(origin.X, probe.Position.Y, origin.Z)
		local cursor = fwdStart
		local remaining = LOOKAHEAD
		local foundAny = false
		local seen: {[Instance]: true} = {}
		-- Slope below this (rise/run) is drivable; the kart climbs to meet it.
		local MAX_DRIVE_SLOPE = math.tan(math.rad(75))
		while remaining > 1 do
			local hit = workspace:Raycast(cursor, yawDir * remaining, rcp)
			if not hit then break end
			foundAny = true
			local dist = (hit.Position - fwdStart).Magnitude
			local horizDist = math.max(0.1,
				Vector3.new(hit.Position.X - fwdStart.X, 0, hit.Position.Z - fwdStart.Z).Magnitude)
			local upY = hit.Instance.CFrame.UpVector.Y
			-- Downcast filtered to just this part so step matches the surface at the hit.
			local downRcp = RaycastParams.new()
			downRcp.FilterType = Enum.RaycastFilterType.Include
			downRcp.FilterDescendantsInstances = { hit.Instance }
			local downOrigin = Vector3.new(hit.Position.X, origin.Y + 200, hit.Position.Z)
			local downHit = workspace:Raycast(downOrigin, Vector3.new(0, -400, 0), downRcp)
			local topAtXZ = downHit and downHit.Position.Y or hit.Position.Y
			local step = topAtXZ - (origin.Y - restingY)
			local slope = step / horizDist
			-- Wall iff the wheels-to-top slope is steeper than the kart can climb
			-- (distance-aware: a tall part far away is a hill, not a wall).
			local isWall = slope > MAX_DRIVE_SLOPE
			local color = if isWall then COLORS.wall else COLORS.wallFloor
			DebugViz.drawSphere(hit.Position, 0.4, color, 0.2,
				string.format("%s d=%.0f %s up=%.2f step=%+.2f slope=%.2f",
					if isWall then "WALL" else "ok",
					dist, hit.Instance.Name, upY, step, slope))
			DebugViz.drawLine(cursor, hit.Position, color, 0.08, nil)
			local advance = (hit.Position - cursor).Magnitude + 0.5
			remaining = remaining - advance
			cursor = hit.Position + yawDir * 0.5
			seen[hit.Instance] = true
			-- Filter this instance out of later rays so we walk past it, not re-hit it.
			local exclude = {}
			for inst, _ in seen do table.insert(exclude, inst) end
			table.insert(exclude, opts.kartModel)
			if Players.LocalPlayer and Players.LocalPlayer.Character then
				table.insert(exclude, Players.LocalPlayer.Character)
			end
			rcp.FilterDescendantsInstances = exclude
			if isWall then
				-- Normal arrow at first wall, marks the actual block point.
				DebugViz.drawArrow(hit.Position, hit.Normal * 2.5, COLORS.wall, "normal")
				break  -- stop look-ahead at the first wall; everything behind it is irrelevant
			end
		end
		if not foundAny then
			DebugViz.drawLine(fwdStart, fwdStart + yawDir * LOOKAHEAD,
				Color3.fromRGB(100, 100, 100), 0.04, nil, "clear")
		end

		-- Slide direction arrow while actively scraping.
		if state.wallHitFlag and math.abs(state.velocity) > 1 then
			local velDir = MathUtil.forwardFromYaw(state.velDirAngle)
			DebugViz.drawArrow(origin + Vector3.new(0, 6, 0), velDir * 5,
				COLORS.slide, "slide")
		end

		-- Latch the last wall normal for LATCH_SECONDS: slide fires on alternating
		-- ticks while scraping, so without a latch the arrow strobes unreadably.
		local LATCH_SECONDS = 1.0
		local now = os.clock()
		if state.wallContactNormal and state.wallContactNormal.Magnitude > 1e-3 then
			KartDebug._lastWallN = state.wallContactNormal
			KartDebug._lastWallSrc = state.wallSlideSource
			KartDebug._lastWallPart = state.wallContactPart
			KartDebug._lastWallTime = now
		end
		local lastWN = KartDebug._lastWallN
		local lastTime = KartDebug._lastWallTime or 0
		if lastWN and (now - lastTime) < LATCH_SECONDS then
			local NORMAL_PURPLE = Color3.fromRGB(220, 80, 255)
			DebugViz.drawArrow(origin + Vector3.new(0, 3, 0), lastWN * 10,
				NORMAL_PURPLE, string.format("wallN (%.2f,%.2f,%.2f)",
					lastWN.X, lastWN.Y, lastWN.Z))
			DebugViz.drawSphere(origin + Vector3.new(0, 12, 0), 0.6,
				NORMAL_PURPLE, 0.0,
				string.format("SLIDE: %s / part=%s",
					KartDebug._lastWallSrc or "?",
					KartDebug._lastWallPart or "?"))
		end

		-- WallProbe viz: the EXACT contacts the slide pipeline reacts to. Pass the
		-- same ground reference (kart Y minus ride height) so it filters short
		-- obstacles exactly like the real run.
		if opts.world and opts.world.rcParams and opts.stats then
			local vizGroundY = origin.Y - opts.stats.RestingYOffset
			local contacts = WallProbe.probe(origin, state.yaw, opts.stats, opts.world.rcParams, vizGroundY, state.lastGroundInstance)
			for _, contact in contacts do
				local isTrigger = state.wallContactPart == contact.instance.Name
				local angleDeg = math.deg(math.acos(math.clamp(contact.normal.Y, -1, 1)))
				local label = string.format("%sWALL %s n.Y=%.2f tilt=%.0fdeg d=%.1f",
					if isTrigger then "*BLOCKS* " else "",
					contact.instance.Name, contact.normal.Y, angleDeg, contact.distance)
				local size = if isTrigger then 0.9 else 0.45
				local alpha = if isTrigger then 0.0 else 0.2
				DebugViz.drawSphere(contact.position, size, COLORS.wall, alpha, label)
				DebugViz.drawLine(origin, contact.position, COLORS.wall, 0.08, nil)
				if isTrigger then
					DebugViz.drawLine(
						Vector3.new(contact.position.X, origin.Y - 5, contact.position.Z),
						Vector3.new(contact.position.X, origin.Y + 10, contact.position.Z),
						COLORS.wall, 0.2, nil, "BLOCKER")
					DebugViz.drawArrow(contact.position, contact.normal * 4,
						COLORS.wall, "normal")
				end
			end
		end
	end

	-- SurfaceFollow ray viz (toggled by P / Kart_GroundY). Four corner downcasts:
	-- front blue / back red spheres, cyan-or-magenta normal arrows (tagged road
	-- UpVector vs raw hull), grey arrow for the raw normal the tag suppressed, green
	-- sphere at the averaged groundY the integrator uses, yellow at resting Y target.
	local groundDebugOn = DebugFlags.read("GroundY")
	if groundDebugOn and opts.stats and opts.world and opts.world.rcParams then
		local stats = opts.stats
		local WHEEL_RATIO = 0.7
		local startY = stats.KartHalfHeight
		local probeLen = stats.KartHalfHeight * 2 + stats.GroundProbeExtra
		local fwd = MathUtil.forwardFromYaw(state.yaw)
		local rightDir = Vector3.new(fwd.Z, 0, -fwd.X)
		local halfLength = stats.KartHalfLength * WHEEL_RATIO
		local halfWidth = stats.KartHalfWidth * WHEEL_RATIO

		local flPos = origin + fwd * halfLength - rightDir * halfWidth
		local frPos = origin + fwd * halfLength + rightDir * halfWidth
		local blPos = origin - fwd * halfLength - rightDir * halfWidth
		local brPos = origin - fwd * halfLength + rightDir * halfWidth
		local function originAt(p: Vector3): Vector3
			return Vector3.new(p.X, origin.Y + startY, p.Z)
		end
		local flOrigin, frOrigin, blOrigin, brOrigin =
			originAt(flPos), originAt(frPos), originAt(blPos), originAt(brPos)
		local down = Vector3.new(0, -probeLen, 0)
		local flHit = workspace:Raycast(flOrigin, down, opts.world.rcParams)
		local frHit = workspace:Raycast(frOrigin, down, opts.world.rcParams)
		local blHit = workspace:Raycast(blOrigin, down, opts.world.rcParams)
		local brHit = workspace:Raycast(brOrigin, down, opts.world.rcParams)

		-- Front rays blue/cyan, back rays red/orange so each corner is distinct.
		local FL_COL = Color3.fromRGB(80, 160, 255)
		local FR_COL = Color3.fromRGB(140, 200, 255)
		local BL_COL = Color3.fromRGB(255, 100, 100)
		local BR_COL = Color3.fromRGB(255, 160, 100)
		local AVG_COL = Color3.fromRGB(80, 220, 100)
		local MISS_COL = Color3.fromRGB(120, 120, 120)
		local TAG_NORMAL_COL = Color3.fromRGB(60, 200, 255)
		local RAW_NORMAL_COL = Color3.fromRGB(255, 120, 220)
		local DIFF_NORMAL_COL = Color3.fromRGB(120, 120, 120)

		local function drawRay(name: string, rayOrigin: Vector3, hit: RaycastResult?, rayColor: Color3)
			if hit then
				DebugViz.drawLine(rayOrigin, hit.Position, rayColor, 0.12, nil,
					string.format("%s hit %s Y=%.2f", name, hit.Instance.Name, hit.Position.Y))
				DebugViz.drawSphere(hit.Position, 1.2, rayColor, 0.0,
					string.format("%s", name))
				local isTagged = CollectionService:HasTag(hit.Instance, "RoadSurface")
				local up = hit.Instance.CFrame.UpVector
				local smoothN: Vector3
				local pathLabel: string
				if isTagged and up.Y > 0.1 then
					smoothN = up
					pathLabel = "TAG"
				else
					smoothN = hit.Normal
					pathLabel = "RAW"
				end
				local nColor = if isTagged and up.Y > 0.1 then TAG_NORMAL_COL else RAW_NORMAL_COL
				DebugViz.drawArrow(hit.Position, smoothN * 4, nColor,
					string.format("%s %s n.Y=%.3f", name, pathLabel, smoothN.Y))
				if smoothN ~= hit.Normal and (smoothN - hit.Normal).Magnitude > 0.05 then
					DebugViz.drawArrow(hit.Position + Vector3.new(0.2, 0, 0.2),
						hit.Normal * 3, DIFF_NORMAL_COL,
						string.format("%s raw hull n.Y=%.3f", name, hit.Normal.Y))
				end
			else
				local rayEnd = rayOrigin + down
				DebugViz.drawLine(rayOrigin, rayEnd, MISS_COL, 0.04, nil, name .. " MISS")
			end
		end

		drawRay("FL", flOrigin, flHit, FL_COL)
		drawRay("FR", frOrigin, frHit, FR_COL)
		drawRay("BL", blOrigin, blHit, BL_COL)
		drawRay("BR", brOrigin, brHit, BR_COL)

		-- Averaged hit (what the integrator actually consumes).
		local hits = { flHit, frHit, blHit, brHit }
		local sumY, count = 0, 0
		for _, h in hits do
			if h then sumY += h.Position.Y; count += 1 end
		end
		local avgY: number? = if count > 0 then sumY / count else nil
		if avgY then
			DebugViz.drawSphere(Vector3.new(origin.X, avgY, origin.Z), 1.5, AVG_COL, 0.0,
				string.format("AVG groundY=%.2f", avgY))
			local restingY = avgY + stats.RestingYOffset
			DebugViz.drawSphere(Vector3.new(origin.X, restingY, origin.Z),
				0.35, COLORS.hudWarn, 0.5, "kart resting Y target")
		end

		-- Log the avg Y delta when it crosses SNAP_DELTA_THRESHOLD (avg is what the
		-- integrator uses).
		if avgY and lastAvgY then
			local dAvg = avgY - lastAvgY
			if math.abs(dAvg) >= SNAP_DELTA_THRESHOLD then
				Log.printf(
					"[GroundSnap] dAvg=%+.3f  avg=%.3f kartY=%.3f  hits=%d/4",
					dAvg, avgY, state.position.Y, count)
			end
		end
		lastAvgY = avgY

		-- Smoothed normal currently feeding the tilt math.
		local intN = state.lastGroundNormal or Vector3.yAxis
		DebugViz.drawArrow(origin + Vector3.new(0, 0.5, 0), intN * 4,
			COLORS.ground,
			string.format("state.lastGroundNormal Y=%.3f", intN.Y))

		-- Right-side rod along the RAW surface normal, mirroring OwnKartView's welded
		-- LEFT chassis-tilt rod. If the two agree, tilt math works; if the left stays
		-- vertical while this tips, the chassis isn't following the normal.
		local fwdDir = MathUtil.forwardFromYaw(state.yaw)
		local rightDir = Vector3.new(fwdDir.Z, 0, -fwdDir.X)
		-- Anchor on local +Z, opposite the welded rod (local -Z), so they sit side-by-side.
		local rightAnchor = origin + (-rightDir) * 4
		local rodTip = rightAnchor + intN * 10
		DebugViz.drawLine(rightAnchor, rodTip, Color3.fromRGB(255, 140, 60), 0.4, nil,
			string.format("GROUND NORMAL rod  n.Y=%.3f angle=%.1fdeg",
				intN.Y, math.deg(math.acos(math.clamp(intN.Y, -1, 1)))))
		DebugViz.drawSphere(rodTip, 0.6, Color3.fromRGB(255, 180, 80), 0.0, "ground rod tip")
	end
end

return KartDebug
