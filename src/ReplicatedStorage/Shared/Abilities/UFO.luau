--!strict
--@title: UFO
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	UFO abduction. Spawns a flying saucer above the activator that flies over to
	the nearest enemy karts, drops a tractor beam on each, and LEVITATES them --
	they lift off the road, lose all traction, and hang helpless for a few seconds
	before dropping back down.

	Layering:
	  CanActivate        -- find up to MaxTargets nearby enemies; refuse (no
	                        cooldown burn) if there are none. Stamps the chosen
	                        UserIds on the activator as a comma-separated list.
	  OnServerActivated  -- read the list back, Effects.levitate each target (the
	                        data lane; the victim's client runs the lift).
	  OnActivated        -- per-client procedural saucer + beams that fly in,
	                        hover over the targets, and beam down while they float.

	VISUALS ARE A MOCKUP: a neon disc + dome + box tractor beams, no authored
	assets yet. Drop a Models/Saucer (etc.) under AbilityAssets/UFO later and swap
	the procedural builder for an Assets.get without touching the gameplay.

	Multi-target lock uses a private attribute (UFOTargetIds) instead of the
	single-slot Targeting lock, since one cast grabs several karts.
]]

local RunService = game:GetService("RunService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Targeting = require(script.Parent.Util:WaitForChild("Targeting"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))

local TARGET_ATTR = "UFOTargetIds"

local CONFIG = {
	Cooldown = 24,

	-- Targeting: nearest enemies in a wide radius (any direction -- the saucer
	-- flies to them), up to MaxTargets at once.
	MinStuds = 0,
	MaxStuds = 90,
	MaxTargets = 3,

	-- Abduction effect.
	Lift = 16, -- studs the kart rises off its take-off height
	LevitateDuration = 3.0, -- seconds held in the beam

	-- Saucer flight + framing.
	SpawnHeight = 42, -- spawns this far above the activator
	HoverAbove = 24, -- hovers this far above the target centroid
	MoveAlpha = 0.12, -- per-frame ease toward the hover point
	SpinRad = math.rad(120), -- saucer rotation (rad/s)
	VisualLinger = 1.0, -- extra seconds the saucer stays after the beam ends

	-- Mockup look.
	HullColor = Color3.fromRGB(150, 152, 170),
	DomeColor = Color3.fromRGB(140, 230, 255),
	BeamColor = Color3.fromRGB(120, 255, 170),
	BeamWidth = 3.5,
	BeamTransparency = 0.5,
	SaucerDiameter = 14,
}

-- ----- target id list (comma-separated UserIds on the activator) -----

local function serializeIds(ids: { number }): string
	local parts = {}
	for _, id in ids do
		table.insert(parts, tostring(id))
	end
	return table.concat(parts, ",")
end

local function readTargetKarts(activator: Model): { Model }
	local raw = activator:GetAttribute(TARGET_ATTR)
	local karts: { Model } = {}
	if typeof(raw) ~= "string" or raw == "" then return karts end
	for _, s in string.split(raw, ",") do
		local id = tonumber(s)
		if id then
			local kart = Karts.findByOwner(id)
			if kart then table.insert(karts, kart) end
		end
	end
	return karts
end

-- ----- procedural mockup builders -----

local function newPart(name: string, size: Vector3, color: Color3, transparency: number): BasePart
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.Color = color
	p.Material = Enum.Material.Neon
	p.Transparency = transparency
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	Traps.tagAsKartProbe(p) -- so kart wall-sweeps don't treat it as a wall
	return p
end

-- Build the saucer as a Model (disc hull + glass dome) so one PivotTo moves it.
local function buildSaucer(): (Model, BasePart)
	local model = Instance.new("Model")
	model.Name = "UFO_Mockup"

	local d = CONFIG.SaucerDiameter
	-- Disc: a flat cylinder (long axis X rotated onto Y, same trick as a ground ring).
	local hull = newPart("Hull", Vector3.new(1.4, d, d), CONFIG.HullColor, 0.1)
	hull.Shape = Enum.PartType.Cylinder
	hull.Parent = model
	model.PrimaryPart = hull

	local dome = newPart("Dome", Vector3.new(d * 0.5, d * 0.5, d * 0.5), CONFIG.DomeColor, 0.35)
	dome.Shape = Enum.PartType.Ball
	dome.Parent = model

	local light = Instance.new("PointLight")
	light.Color = CONFIG.BeamColor
	light.Range = 30
	light.Brightness = 3
	light.Parent = hull

	return model, hull
end

-- Place the saucer at `pos` with `spin` yaw. The hull cylinder lies flat
-- (X->Y rotation); the dome sits on top.
local function poseSaucer(model: Model, pos: Vector3, spin: number)
	local base = CFrame.new(pos) * CFrame.Angles(0, spin, 0)
	model:PivotTo(base * CFrame.Angles(0, 0, math.rad(90)))
	local dome = model:FindFirstChild("Dome") :: BasePart?
	if dome then
		dome.CFrame = base * CFrame.new(0, CONFIG.SaucerDiameter * 0.18, 0)
	end
end

return {
	Id = "UFO",
	Name = "UFO",
	Icon = "🛸",
	Description = "Call down a saucer that beams up nearby enemies — they float helpless with no traction for a few seconds.",
	Cooldown = CONFIG.Cooldown,
	Config = CONFIG,

	-- Gate: need at least one enemy in range. Stamp the chosen UserIds.
	CanActivate = function(ownerId: number): (boolean, string?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return false, "no-kart" end

		local targets = Targeting.findAll(activator, {
			abilityId = "UFO",
			minStuds = CONFIG.MinStuds,
			maxStuds = CONFIG.MaxStuds,
			allyFilter = "enemy",
			requireLineOfSight = false,
			limit = CONFIG.MaxTargets,
		})
		if #targets == 0 then return false, "no-target" end

		local ids: { number } = {}
		for _, t in targets do
			local id = t.kart:GetAttribute("OwnerUserId")
			if typeof(id) == "number" then table.insert(ids, id) end
		end
		if #ids == 0 then return false, "no-target" end

		activator:SetAttribute(TARGET_ATTR, serializeIds(ids))
		return true
	end,

	-- Data lane: levitate every locked target.
	OnServerActivated = function(ownerId: number)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		for _, kart in readTargetKarts(activator) do
			Effects.levitate(kart, CONFIG.Lift, CONFIG.LevitateDuration)
		end
	end,

	-- Per-client visuals: fly the saucer in and beam the targets while they float.
	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local actBody = Karts.getBody(activator)
		if not actBody then return end

		local targetBodies: { BasePart } = {}
		for _, kart in readTargetKarts(activator) do
			local b = Karts.getBody(kart)
			if b then table.insert(targetBodies, b) end
		end
		if #targetBodies == 0 then return end

		local scope = Scope.new()
		local saucer, _hull = buildSaucer()
		saucer.Parent = workspace
		scope:Add(saucer)

		-- A box tractor beam + a flat ground ring per target.
		local beams: { BasePart } = {}
		local rings: { BasePart } = {}
		for i = 1, #targetBodies do
			local beam = newPart("Beam" .. i, Vector3.new(CONFIG.BeamWidth, CONFIG.BeamWidth, 1), CONFIG.BeamColor, CONFIG.BeamTransparency)
			beam.Parent = workspace
			scope:Add(beam)
			beams[i] = beam

			local ring = newPart("Ring" .. i, Vector3.new(0.4, CONFIG.BeamWidth * 2.4, CONFIG.BeamWidth * 2.4), CONFIG.BeamColor, 0.3)
			ring.Shape = Enum.PartType.Cylinder
			ring.Parent = workspace
			scope:Add(ring)
			rings[i] = ring
		end

		-- Spawn high over the activator, then fly to the targets.
		local ufoPos = actBody.Position + Vector3.new(0, CONFIG.SpawnHeight, 0)
		local spin = 0

		Assets.playSound("UFO", "Hum", saucer.PrimaryPart, 0.6)

		scope:Connect(RunService.Heartbeat, function(dt: number)
			if not activator.Parent or not actBody.Parent then
				scope:Clean()
				return
			end

			-- Hover over the centroid of the still-present targets.
			local sum = Vector3.zero
			local live = 0
			for _, b in targetBodies do
				if b.Parent then
					sum += b.Position
					live += 1
				end
			end
			local hover = if live > 0
				then (sum / live) + Vector3.new(0, CONFIG.HoverAbove, 0)
				else ufoPos
			ufoPos = ufoPos:Lerp(hover, CONFIG.MoveAlpha)
			spin += CONFIG.SpinRad * dt
			poseSaucer(saucer, ufoPos, spin)

			-- Point one beam (and ground ring) at each target.
			for i, b in targetBodies do
				local beam, ring = beams[i], rings[i]
				if not (beam and ring) then continue end
				if b.Parent then
					local c = b.Position
					local len = math.max(0.2, (ufoPos - c).Magnitude)
					beam.Size = Vector3.new(CONFIG.BeamWidth, CONFIG.BeamWidth, len)
					beam.CFrame = CFrame.lookAt((ufoPos + c) * 0.5, c)
					beam.Transparency = CONFIG.BeamTransparency
					ring.CFrame = CFrame.new(c) * CFrame.Angles(0, 0, math.rad(90))
					ring.Transparency = 0.3
				else
					beam.Transparency = 1
					ring.Transparency = 1
				end
			end
		end)

		-- Spawn flash over the activator, then fold everything up.
		VFX.burstSphere(ufoPos, CONFIG.BeamColor, 2, 10, 0.5)
		scope:CleanAfter(CONFIG.LevitateDuration + CONFIG.VisualLinger)
	end,
}
