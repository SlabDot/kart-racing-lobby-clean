--!strict
--@title: AdminMothership
--[[@description:
	Server-only admin "mothership" chaos action. Reuses the UFO ability's authored saucer (scaled up
	5-10x into a map-sized mothership), drops it in from way up in the sky over the middle of the map,
	holds it hovering there, and beams up EVERYONE — every kart on the server is levitated for the hold.

	Server-authoritative + server-spawned VFX only: the saucer + tractor beam are Anchored parts
	parented to workspace, moved each Heartbeat, so they replicate to all clients with no client
	module (same approach as AdminRocketRain). The levitate goes through the shared Effects channel
	(server-stamped, consumed on each victim's own integrator tick), exactly like the UFO ability.
	Access is gated by AdminActions (AdminAuth.isAdmin) — this module just runs the show.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)

local AdminMothership = {}

local CONFIG = {
	Scale = 6, -- authored saucer is ~50 studs wide → ~300: a proper mothership (5-10x the ability's UFO)
	EntryHeight = 700, -- starts this far above the hover point — it descends from the sky
	EntryTime = 3.0, -- eased drop-in
	HoverHeight = 200, -- looms this high over the map
	HoldSeconds = 6.0, -- hovers + beams everyone up
	ExitTime = 2.5, -- climbs back out
	Lift = 55, -- studs every kart is hauled up while the beam holds
	SpinRad = math.rad(28), -- slow ominous turn
	BeamColor = Color3.fromRGB(120, 255, 170),
	BeamWidthFrac = 0.28, -- tractor column width as a fraction of the saucer's diameter
	HullColor = Color3.fromRGB(150, 152, 170),
	DomeColor = Color3.fromRGB(140, 230, 255),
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

-- The authored UFO saucer (ReplicatedStorage.Assets.AbilityAssets.UFO.Models.UFO), scaled up. Read
-- straight off the tree so this module doesn't pull the client-side Assets util. Nil when missing.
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

-- Fallback big saucer if the authored asset isn't present: a wide neon disc + dome.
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
	local light = Instance.new("PointLight")
	light.Color = CONFIG.BeamColor
	light.Range = 60
	light.Brightness = 4
	light.Parent = hull
	return model, false -- not upright: the mockup hull is a side-cylinder, needs the 90° roll
end

-- `upright` for the authored mesh (already stands correctly); the procedural hull is a side-cylinder.
local function poseSaucer(model: Model, pos: Vector3, spin: number, upright: boolean)
	local base = CFrame.new(pos) * CFrame.Angles(0, spin, 0)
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

-- Pin the caster kart's world centre; use the whole pack's centroid as "the middle of the map".
local function mapCentre(fallback: Vector3?): Vector3
	local sum, n = Vector3.zero, 0
	for _, p in Players:GetPlayers() do
		local body = Karts.getBody(Karts.findByOwner(p.UserId))
		if body then
			sum += body.Position
			n += 1
		end
	end
	if n > 0 then
		return sum / n
	end
	return fallback or Vector3.new(0, 0, 0)
end

local function beamEveryone()
	for _, p in Players:GetPlayers() do
		local kart = Karts.findByOwner(p.UserId)
		if kart then
			Effects.levitate(kart, CONFIG.Lift, CONFIG.HoldSeconds)
		end
	end
end

-- Summon the mothership over the middle of the map (or `fallbackCentre` if no karts are spawned).
-- Idempotent guard: one mothership at a time.
local active = false
function AdminMothership.summon(fallbackCentre: Vector3?)
	if active then
		return
	end
	active = true

	local centre = mapCentre(fallbackCentre)
	local authored = loadAuthored()
	local saucer: Model
	local upright: boolean
	if authored then
		saucer, upright = authored, true
	else
		saucer, upright = buildProcedural()
	end
	saucer.Parent = workspace

	local radius = diameterOf(saucer) * 0.5
	local landed = centre + Vector3.new(0, CONFIG.HoverHeight, 0)
	local start = landed + Vector3.new(0, CONFIG.EntryHeight, 0)
	poseSaucer(saucer, start, 0, upright) -- pose before the first Heartbeat so it doesn't flash at origin

	-- Tractor column from the ground up into the saucer.
	local beam = Instance.new("Part")
	beam.Name = "TractorBeam"
	beam.Shape = Enum.PartType.Cylinder
	beam.Color = CONFIG.BeamColor
	beam.Material = Enum.Material.Neon
	beam.Transparency = 1 -- hidden until the ship arrives
	prep(beam)
	beam.Parent = workspace

	local width = diameterOf(saucer) * CONFIG.BeamWidthFrac

	local totalTime = CONFIG.EntryTime + CONFIG.HoldSeconds + CONFIG.ExitTime
	local t0 = os.clock()
	local arrived = false
	local conn: RBXScriptConnection

	conn = RunService.Heartbeat:Connect(function()
		local el = os.clock() - t0
		local spin = el * CONFIG.SpinRad
		local pos: Vector3

		if el < CONFIG.EntryTime then
			pos = start:Lerp(landed, easeOutBack(math.clamp(el / CONFIG.EntryTime, 0, 1)))
			beam.Transparency = 1 -- no beam until it arrives
		elseif el < CONFIG.EntryTime + CONFIG.HoldSeconds then
			pos = landed
			beam.Transparency = 0.6
			if not arrived then
				arrived = true
				beamEveryone()
			end
		elseif el < totalTime then
			local a = (el - CONFIG.EntryTime - CONFIG.HoldSeconds) / CONFIG.ExitTime
			pos = landed:Lerp(start, a) -- climb back into the sky
			beam.Transparency = 0.6 + 0.4 * a
		else
			conn:Disconnect()
			saucer:Destroy()
			beam:Destroy()
			active = false
			return
		end

		poseSaucer(saucer, pos, spin, upright)

		-- Vertical column from the ground straight up into the saucer belly (both share the map
		-- centre's X/Z, so it's purely vertical). Cylinder long axis is local X → roll it to vertical.
		local topY = pos.Y - radius * 0.2
		local len = math.max(1, topY - centre.Y)
		beam.Size = Vector3.new(len, width, width)
		beam.CFrame = CFrame.new(centre.X, centre.Y + len * 0.5, centre.Z) * CFrame.Angles(0, 0, math.rad(90))
	end)

	-- Re-stamp the levitate through the hold so a kart that spawns/respawns mid-abduction is caught too.
	task.spawn(function()
		local until_ = os.clock() + CONFIG.EntryTime + CONFIG.HoldSeconds
		while os.clock() < until_ do
			if arrived then
				beamEveryone()
			end
			task.wait(1)
		end
	end)

	-- Hard failsafe so a mishap never leaves the ship stuck in the sky / the flag latched.
	Debris:AddItem(saucer, totalTime + 2)
	Debris:AddItem(beam, totalTime + 2)
	task.delay(totalTime + 2, function()
		if conn.Connected then
			conn:Disconnect()
		end
		active = false
	end)
end

return AdminMothership
