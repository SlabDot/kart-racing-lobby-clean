--!strict
--@title: AdminMothership
--[[@description:
	Server-only admin "mothership" chaos action. Reuses the UFO ability's authored saucer (scaled up
	into a map-sized mothership): a warning shadow spreads on the ground, the ship descends from the
	sky, lands a shockwave + flash, then holds — beaming up EVERYONE with a pulsing multi-layer
	tractor beam, rising abduction particles and a spotlight, while every kart is lifted AND spun like
	a helicopter — before it banks over, winds up and blasts off sideways across the sky.

	Server-authoritative + server-spawned VFX only: the saucer, beam, particles and lights are
	Anchored parts under one Persistent stage model, moved each Heartbeat, so they replicate to all
	clients however far from the map centre they are (same approach as AdminRocketRain). The levitate/tumble go through the
	shared Effects channel (server-stamped, consumed on each victim's own integrator tick), exactly
	like the UFO ability. Access is gated by AdminActions (AdminAuth.isAdmin).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local Import = require(script:FindFirstAncestor("Services").Import)

local AdminMothership = {}

local CONFIG = {
	Scale = 10, -- authored saucer ~50 studs → ~500: a map-swallowing mothership
	EntryHeight = 1100, -- starts this far above the hover point — it descends from way up in the sky
	EntryTime = 3.4, -- eased drop-in
	HoverHeight = 330, -- looms this high over the map
	HoldSeconds = 6.5, -- hovers + beams everyone up
	ExitTime = 2.2, -- banks over, then blasts off sideways into the distance
	WarnTime = 1.0, -- ground shadow telegraph before/at the descent

	ExitChargeFrac = 0.28, -- fraction of ExitTime spent tilting/winding up before the blast
	ExitDistance = 9000, -- studs of horizontal travel across the blast
	ExitRise = 2200, -- studs of climb across the blast (shallow — it's a fly-by, not a launch)
	ExitTilt = math.rad(52), -- leading-edge-up tilt into the direction of travel
	ExitSpinRad = math.rad(200), -- hull spins up as it charges

	Lift = 85, -- studs every kart is hauled up while the beam holds
	GhostTail = 1.5, -- ghost window past the beam: the release EASES back down, it isn't instant
	TumbleRate = math.rad(260), -- helicopter spin on every abducted kart
	SpinRad = math.rad(30), -- the hull's own slow ominous turn
	BobStuds = 5, -- gentle hover bob amplitude

	BeamWidthFrac = 0.30, -- outer tractor column width as a fraction of the saucer diameter
	CoreWidthFrac = 0.10, -- bright inner core width
	BeamColor = Color3.fromRGB(120, 255, 170),
	CoreColor = Color3.fromRGB(210, 255, 230),
	GlowColor = Color3.fromRGB(150, 255, 200),
	HullColor = Color3.fromRGB(150, 152, 170),
	DomeColor = Color3.fromRGB(140, 230, 255),
	HumVolume = 4,
}

local KART_PROBE_TAG = "KartProbe" -- so kart wall-sweeps never treat the hull/beam as a wall

local function easeOutBack(t: number): number
	local c1, c3 = 1.70158, 2.70158
	local u = t - 1
	return 1 + c3 * u * u * u + c1 * u * u
end

local function prep(p: BasePart)
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	CollectionService:AddTag(p, KART_PROBE_TAG)
end

-- Everything this event draws lives under ONE Persistent model. The ship hangs over the MAP CENTRE
-- while the beam lifts each victim where they stand, so a player out at the edge of a big track is
-- further from it than their streaming radius — the beam hauls them up and the sky is empty.
-- Persistent replicates the whole stage regardless of where the viewer is.
local function buildStage(): Model
	local stage = Instance.new("Model")
	stage.Name = "AdminMothershipStage"
	stage.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
	stage.Parent = workspace
	return stage
end

-- ── one-shot ground/air VFX (all Anchored, stage-parented, auto-cleaned) ────────────────

-- Flat ring on the ground that expands and fades (arrival shockwave / warning pulse).
local function groundRing(stage: Model, pos: Vector3, color: Color3, fromR: number, toR: number, dur: number, thickness: number)
	local ring = Instance.new("Part")
	ring.Shape = Enum.PartType.Cylinder
	ring.Size = Vector3.new(thickness, fromR * 2, fromR * 2)
	ring.Color = color
	ring.Material = Enum.Material.Neon
	ring.Transparency = 0.2
	-- Cylinder long axis is local X → roll it flat onto the ground.
	ring.CFrame = CFrame.new(pos + Vector3.new(0, 0.4, 0)) * CFrame.Angles(0, 0, math.rad(90))
	prep(ring)
	ring.Parent = stage
	TweenService:Create(ring, TweenInfo.new(dur, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(thickness, toR * 2, toR * 2),
		Transparency = 1,
	}):Play()
	Debris:AddItem(ring, dur + 0.1)
end

-- Expanding neon sphere flash.
local function flash(stage: Model, pos: Vector3, color: Color3, toSize: number, dur: number)
	local ball = Instance.new("Part")
	ball.Shape = Enum.PartType.Ball
	ball.Size = Vector3.new(2, 2, 2)
	ball.Color = color
	ball.Material = Enum.Material.Neon
	ball.Transparency = 0.05
	ball.CFrame = CFrame.new(pos)
	prep(ball)
	ball.Parent = stage
	TweenService:Create(ball, TweenInfo.new(dur, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(toSize, toSize, toSize),
		Transparency = 1,
	}):Play()
	Debris:AddItem(ball, dur + 0.1)
end

-- The rising "beam me up" particle column — a flat invisible disc at the map centre emitting glowing
-- motes straight up through the beam. The emitter is returned so the caller can toggle Enabled.
local function buildRisingStream(stage: Model, centre: Vector3, width: number): (Part, ParticleEmitter)
	local host = Instance.new("Part")
	host.Name = "AbductionStream"
	host.Size = Vector3.new(width * 0.85, 1, width * 0.85)
	host.Transparency = 1
	host.CFrame = CFrame.new(centre + Vector3.new(0, 1, 0))
	prep(host)
	host.Parent = stage

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new(CONFIG.BeamColor, CONFIG.CoreColor)
	pe.LightEmission = 1
	pe.LightInfluence = 0
	pe.Lifetime = NumberRange.new(1.8, 3.2)
	pe.Rate = 160
	pe.Speed = NumberRange.new(100, 160)
	pe.EmissionDirection = Enum.NormalId.Top
	pe.SpreadAngle = Vector2.new(6, 6)
	pe.Acceleration = Vector3.new(0, 45, 0)
	pe.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 3),
		NumberSequenceKeypoint.new(1, 0),
	})
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.15),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Enabled = false
	pe.Parent = host
	return host, pe
end

-- Hovering hum from the UFO ability's authored Sounds/Hovering, parented to the hull so it's spatial
-- and follows the ship. Nil when the asset is missing. Looped; the caller fades + cleans it.
local function playHum(parent: BasePart): Sound?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local aa = assets and assets:FindFirstChild("AbilityAssets")
	local ufo = aa and aa:FindFirstChild("UFO")
	local sounds = ufo and ufo:FindFirstChild("Sounds")
	local s = sounds and sounds:FindFirstChild("Hovering")
	if not (s and s:IsA("Sound")) then
		return nil
	end
	local sound = (s :: Sound):Clone()
	sound.Looped = true
	sound.Volume = CONFIG.HumVolume
	sound.RollOffMaxDistance = 4000
	sound.RollOffMinDistance = 120
	sound.Parent = parent
	sound:Play()
	return sound
end

-- ── saucer ──────────────────────────────────────────────────────────────────

local function loadAuthored(): Model?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local aa = assets and assets:FindFirstChild("AbilityAssets")
	local ufo = aa and aa:FindFirstChild("UFO")
	local models = ufo and ufo:FindFirstChild("Models")
	local m = models and models:FindFirstChild("UFO")
	if not (m and m:IsA("Model") and (m :: Model).PrimaryPart) then
		return nil
	end
	local saucer = (m :: Model):Clone()
	saucer:ScaleTo(CONFIG.Scale)
	for _, d in saucer:GetDescendants() do
		if d:IsA("BasePart") then
			prep(d)
		end
	end
	return saucer
end

local function buildProcedural(): (Model, boolean)
	local model = Instance.new("Model")
	model.Name = "AdminMothership"
	local d = 50 * CONFIG.Scale
	local hull = Instance.new("Part")
	hull.Name = "Hull"
	hull.Shape = Enum.PartType.Cylinder
	hull.Size = Vector3.new(d * 0.14, d, d)
	hull.Color = CONFIG.HullColor
	hull.Material = Enum.Material.Metal
	prep(hull)
	hull.Parent = model
	model.PrimaryPart = hull

	local dome = Instance.new("Part")
	dome.Name = "Dome"
	dome.Shape = Enum.PartType.Ball
	dome.Size = Vector3.new(d * 0.5, d * 0.5, d * 0.5)
	dome.Color = CONFIG.DomeColor
	dome.Material = Enum.Material.Neon
	dome.Transparency = 0.35
	prep(dome)
	dome.Parent = model

	-- A ring of glowing rim lights around the hull edge (spin with the model via PivotTo).
	local rimCount = 12
	for i = 1, rimCount do
		local ang = (i / rimCount) * math.pi * 2
		local light = Instance.new("Part")
		light.Name = "Rim" .. i
		light.Shape = Enum.PartType.Ball
		light.Size = Vector3.new(d * 0.05, d * 0.05, d * 0.05)
		light.Color = CONFIG.BeamColor
		light.Material = Enum.Material.Neon
		prep(light)
		light.CFrame = hull.CFrame * CFrame.new(math.cos(ang) * d * 0.48, 0, math.sin(ang) * d * 0.48)
		light.Parent = model
	end
	return model, false -- not upright: the mockup hull is a side-cylinder, needs the 90° roll
end

local function poseSaucer(model: Model, pos: Vector3, spin: number, upright: boolean, tilt: CFrame?)
	local base = CFrame.new(pos) * (tilt or CFrame.identity) * CFrame.Angles(0, spin, 0)
	model:PivotTo(if upright then base else base * CFrame.Angles(0, 0, math.rad(90)))
	local dome = model:FindFirstChild("Dome")
	if dome and dome:IsA("BasePart") then
		dome.CFrame = base * CFrame.new(0, dome.Size.Y * 0.35, 0)
	end
end

local function diameterOf(model: Model): number
	local size = model:GetExtentsSize()
	return math.max(size.X, size.Z)
end

-- Average kart position (pack centroid), or nil if nobody's spawned.
local function packCentroid(): Vector3?
	local sum, n = Vector3.zero, 0
	for _, p in Players:GetPlayers() do
		-- getPos, not Body.Position: the server no longer writes the anchored Body, so its transform
		-- is frozen at spawn and the centroid would land on the start line.
		local pos = Karts.getPos(Karts.findByOwner(p.UserId))
		if pos then
			sum += pos
			n += 1
		end
	end
	return if n > 0 then sum / n else nil
end

local function hasParts(inst: Instance): boolean
	return inst:FindFirstChildWhichIsA("BasePart", true) ~= nil
end

-- The loaded map root: single-map `Workspace.CurrentMap`, else the first arena in
-- `Workspace.Arenas` (multi-match). nil = no map (lobby / hub).
local function mapRoot(): Instance?
	local cm = workspace:FindFirstChild("CurrentMap")
	if cm and hasParts(cm) then
		return cm
	end
	local arenas = workspace:FindFirstChild("Arenas")
	if arenas then
		for _, a in arenas:GetChildren() do
			if hasParts(a) then
				return a
			end
		end
	end
	return nil
end

-- Horizontal centre of the map (AABB of all its parts) at ground level. Falls back to the pack
-- centroid, then `fallback`. Priority: the map centre when a map is loaded (matchmaking/match), so
-- the mothership looms over the middle of the arena rather than wherever the karts happen to cluster.
local function mapCentre(fallback: Vector3?): Vector3
	local root = mapRoot()
	if root then
		local minX, maxX = math.huge, -math.huge
		local minY = math.huge
		local minZ, maxZ = math.huge, -math.huge
		for _, d in root:GetDescendants() do
			if d:IsA("BasePart") then
				local pos = d.Position
				minX, maxX = math.min(minX, pos.X), math.max(maxX, pos.X)
				minZ, maxZ = math.min(minZ, pos.Z), math.max(maxZ, pos.Z)
				minY = math.min(minY, pos.Y - d.Size.Y * 0.5)
			end
		end
		if minX ~= math.huge then
			-- Ground Y = the karts' level if anyone's driving (they're on the track), else the map floor.
			local centroid = packCentroid()
			local groundY = if centroid then centroid.Y else minY + 5
			return Vector3.new((minX + maxX) * 0.5, groundY, (minZ + maxZ) * 0.5)
		end
	end
	return packCentroid() or fallback or Vector3.new(0, 0, 0)
end

local function abductEveryone()
	local RankGuard = Import("RankGuard")
	for _, p in Players:GetPlayers() do
		if RankGuard.protects(p) then
			continue -- ranked and a first race are immune; being beamed off the track is the whole race
		end
		local kart = Karts.findByOwner(p.UserId)
		if kart then
			Effects.levitate(kart, CONFIG.Lift, CONFIG.HoldSeconds)
			Effects.tumble(kart, CONFIG.TumbleRate, CONFIG.HoldSeconds)
			-- Levitate alone only opts out of the CUSTOM contact resolver (RemoteContactProvider gates
			-- on Effect_Levitate_Until); the physics CollisionGroup path is a separate pipeline and
			-- still had every victim solid at the spot they were beamed from, so you'd drive into a
			-- kart that was visibly 85 studs overhead. noCollide is the one that covers both — and it
			-- works here precisely because the mothership takes EVERYONE, so both sides of any pair
			-- are ghosted (a lone UFO victim can't use this: the pair rule needs both).
			Effects.noCollide(kart, CONFIG.HoldSeconds + CONFIG.GhostTail)
		end
	end
end

-- Roll a vertical cylinder column from the ground up to `topY` at the map centre.
local function poseColumn(part: BasePart, centre: Vector3, width: number, topY: number)
	local len = math.max(1, topY - centre.Y)
	part.Size = Vector3.new(len, width, width)
	part.CFrame = CFrame.new(centre.X, centre.Y + len * 0.5, centre.Z) * CFrame.Angles(0, 0, math.rad(90))
end

-- Summon the mothership over the middle of the map (or `fallbackCentre` if no karts are spawned).
-- Idempotent guard: one mothership at a time.
local active = false
-- Returns false when one is already up there: the callers report to an admin, and a silent
-- no-op read as a working button doing nothing.
function AdminMothership.summon(fallbackCentre: Vector3?): boolean
	if active then
		return false
	end
	active = true

	local centre = mapCentre(fallbackCentre)
	local stage = buildStage()
	local authored = loadAuthored()
	local saucer: Model
	local upright: boolean
	if authored then
		saucer, upright = authored, true
	else
		saucer, upright = buildProcedural()
	end
	saucer.Parent = stage

	local diameter = diameterOf(saucer)
	local radius = diameter * 0.5
	local landed = centre + Vector3.new(0, CONFIG.HoverHeight, 0)
	local start = landed + Vector3.new(0, CONFIG.EntryHeight, 0)
	poseSaucer(saucer, start, 0, upright)

	-- Underside glow that swells on arrival.
	local glow = Instance.new("PointLight")
	glow.Color = CONFIG.GlowColor
	glow.Range = 60
	glow.Brightness = 0
	glow.Parent = saucer.PrimaryPart

	-- Downward spotlight cone. Independent (not a model child) + kept identity-rotated under the ship
	-- each frame, so Face=Bottom always aims straight down regardless of the hull's spin/roll.
	local lightHost = Instance.new("Part")
	lightHost.Name = "BeamLight"
	lightHost.Size = Vector3.new(2, 2, 2)
	lightHost.Transparency = 1
	prep(lightHost)
	lightHost.Parent = stage
	local spot = Instance.new("SpotLight")
	spot.Face = Enum.NormalId.Bottom
	spot.Angle = 80
	spot.Range = 60
	spot.Brightness = 0
	spot.Color = CONFIG.BeamColor
	spot.Parent = lightHost

	-- Two-layer tractor beam: a wide translucent column + a bright inner core.
	local beamOuter = Instance.new("Part")
	beamOuter.Name = "TractorBeam"
	beamOuter.Shape = Enum.PartType.Cylinder
	beamOuter.Color = CONFIG.BeamColor
	beamOuter.Material = Enum.Material.Neon
	beamOuter.Transparency = 1
	prep(beamOuter)
	beamOuter.Parent = stage

	local beamCore = Instance.new("Part")
	beamCore.Name = "TractorCore"
	beamCore.Shape = Enum.PartType.Cylinder
	beamCore.Color = CONFIG.CoreColor
	beamCore.Material = Enum.Material.Neon
	beamCore.Transparency = 1
	prep(beamCore)
	beamCore.Parent = stage

	local outerW = diameter * CONFIG.BeamWidthFrac
	local coreW = diameter * CONFIG.CoreWidthFrac

	local _, streamPe = buildRisingStream(stage, centre, outerW)
	local hum = playHum(saucer.PrimaryPart)

	-- Warning telegraph: a shadow ring spreading wider on the ground while it descends.
	groundRing(stage, centre, Color3.fromRGB(40, 60, 50), radius * 0.4, radius * 1.15, CONFIG.WarnTime, 0.6)

	-- Departure heading: away from the pack (or an arbitrary bearing when nobody's spawned), so the
	-- fly-off crosses the players' view instead of vanishing behind them.
	local heading: number
	do
		local away = packCentroid()
		local d = if away then Vector3.new(centre.X - away.X, 0, centre.Z - away.Z) else Vector3.zero
		heading = if d.Magnitude > 1 then math.atan2(d.X, d.Z) else math.rad(35)
	end
	local exitDir = Vector3.new(math.sin(heading), 0, math.cos(heading))
	local tiltAxis = Vector3.new(exitDir.Z, 0, -exitDir.X) -- horizontal, perpendicular to travel

	local totalTime = CONFIG.EntryTime + CONFIG.HoldSeconds + CONFIG.ExitTime
	local t0 = os.clock()
	local arrived = false
	local conn: RBXScriptConnection

	local function onArrive()
		arrived = true
		flash(stage, landed - Vector3.new(0, radius * 0.2, 0), CONFIG.CoreColor, radius * 1.6, 0.6)
		groundRing(stage, centre, CONFIG.BeamColor, radius * 0.3, radius * 2.2, 0.8, 0.8)
		streamPe.Enabled = true
		glow.Brightness = 6
		spot.Brightness = 5
		abductEveryone()
	end

	local booming = false

	conn = RunService.Heartbeat:Connect(function()
		local el = os.clock() - t0
		local spin = el * CONFIG.SpinRad
		local tilt: CFrame? = nil
		local pos: Vector3
		local beamOn = false
		local coreVis = 1

		if el < CONFIG.EntryTime then
			pos = start:Lerp(landed, easeOutBack(math.clamp(el / CONFIG.EntryTime, 0, 1)))
		elseif el < CONFIG.EntryTime + CONFIG.HoldSeconds then
			pos = landed + Vector3.new(0, math.sin(el * 1.6) * CONFIG.BobStuds, 0)
			if not arrived then
				onArrive()
			end
			beamOn = true
			local pulse = 0.5 + 0.5 * math.sin(el * 7)
			beamOuter.Transparency = 0.55 - 0.12 * pulse
			coreVis = 0.28 - 0.16 * pulse
		elseif el < totalTime then
			-- Departure: tilt the leading edge up while winding the spin, then blast off along `exitDir`
			-- on a shallow climb — a ship banking away, not a rocket launch.
			local a = (el - CONFIG.EntryTime - CONFIG.HoldSeconds) / CONFIG.ExitTime
			local charge = math.clamp(a / CONFIG.ExitChargeFrac, 0, 1)
			local blast = math.max(0, (a - CONFIG.ExitChargeFrac) / (1 - CONFIG.ExitChargeFrac))
			blast = blast * blast * blast -- hangs a beat, then rips away

			tilt = CFrame.fromAxisAngle(tiltAxis, CONFIG.ExitTilt * charge)
			spin += CONFIG.ExitSpinRad * charge * (el - CONFIG.EntryTime - CONFIG.HoldSeconds)
			pos = landed
				+ exitDir * (CONFIG.ExitDistance * blast)
				+ Vector3.new(0, CONFIG.ExitRise * blast - 18 * charge * (1 - blast), 0)

			if charge >= 1 and not booming then
				booming = true
				flash(stage, pos, CONFIG.CoreColor, radius * 1.4, 0.45)
				groundRing(stage, centre, CONFIG.BeamColor, radius * 0.5, radius * 3.2, 0.7, 0.8)
			end

			local fade = math.min(1, charge * 0.4 + blast * 3)
			beamOn = blast < 0.02
			beamOuter.Transparency = 0.55 + 0.45 * fade
			coreVis = 0.3 + 0.7 * fade
			glow.Brightness = 6 * (1 - fade)
			spot.Brightness = 5 * (1 - fade)
			if streamPe.Enabled and charge >= 1 then
				streamPe.Enabled = false
			end
			if hum then
				hum.PlaybackSpeed = 1 + 1.6 * charge -- the "vrrmm" wind-up
				hum.Volume = CONFIG.HumVolume * (1 - blast)
			end
		else
			conn:Disconnect()
			stage:Destroy()
			active = false
			return
		end

		poseSaucer(saucer, pos, spin, upright, tilt)
		lightHost.CFrame = CFrame.new(centre.X, pos.Y - radius * 0.3, centre.Z) -- identity → cone points down

		if beamOn then
			local topY = pos.Y - radius * 0.2
			poseColumn(beamOuter, centre, outerW, topY)
			poseColumn(beamCore, centre, coreW, topY)
			beamCore.Transparency = coreVis
		else
			beamOuter.Transparency = 1
			beamCore.Transparency = 1
		end
	end)

	-- Re-stamp levitate/tumble through the hold so a kart that spawns/respawns mid-abduction is caught.
	task.spawn(function()
		local until_ = os.clock() + CONFIG.EntryTime + CONFIG.HoldSeconds
		while os.clock() < until_ do
			if arrived then
				abductEveryone()
			end
			task.wait(1)
		end
	end)

	-- Hard failsafe so a mishap never leaves anything stuck in the sky.
	Debris:AddItem(stage, totalTime + 2)
	task.delay(totalTime + 2, function()
		if conn.Connected then
			conn:Disconnect()
		end
		active = false
	end)
	return true
end

return AdminMothership
