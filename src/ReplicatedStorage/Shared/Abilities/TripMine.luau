--!strict
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local CONFIG = {
	DropBehindStuds = 8,
	DropBelowStuds = 1,

	MineLifetimeSeconds = 20,
	ArmDelaySeconds = 0.5,

	-- Wire runs perpendicular to travel (across the road). Each side is
	-- raycast against world geometry so the wire shrinks to fit the
	-- road width — posts never clip into walls. WireLengthStuds is the
	-- MAX (half-length per side); narrow roads cap it shorter.
	WireLengthStuds = 30,
	-- Pull the post back from the wall by this much so the post part
	-- itself doesn't intersect the wall mesh.
	WallMarginStuds = 1.0,
	TriggerRadiusStuds = 3.5,

	-- Explosion + reaction
	ExplosionPeakStuds = 14,
	LaserColor = Color3.fromRGB(255, 30, 30),

	-- Detonation throws the victim up + outward (an explosion launch, same
	-- shape BlackHole's collapse / a ramp jump use) and briefly suppresses
	-- control so they lose their line — but it's a short window, not a long
	-- hard freeze, so the racer keeps their momentum feel.
	FlingOutStudsSec = 55,
	FlingUpStudsSec = 60,
	StunSeconds = 0.6,

	-- Pre-arm pulse runs faster as a "warming up" tell; armed pulse
	-- slows into a steady menacing throb.
	PrearmPulseSeconds = 0.25,
	ArmedPulseSeconds = 0.7,

	Cooldown = 6.0,
}

-- Cast `dir` from `origin` up to `maxDist` studs, excluding karts.
-- Returns the distance to the first non-kart blocking part (capped at
-- maxDist). Used to clamp wire endpoints and drop distance against
-- walls. Origin is lifted slightly so the ray doesn't catch the road
-- surface on banked turns / slight elevation differences.
local function distanceToWall(origin: Vector3, dir: Vector3, maxDist: number): number
	local kartsFolder = workspace:FindFirstChild("Karts")
	local rcp = RaycastParams.new()
	rcp.FilterType = Enum.RaycastFilterType.Exclude
	rcp.IgnoreWater = true
	rcp.FilterDescendantsInstances = if kartsFolder then { kartsFolder } else {}
	local lifted = origin + Vector3.new(0, 1, 0)
	local result = workspace:Raycast(lifted, dir.Unit * maxDist, rcp)
	return if result then result.Distance else maxDist
end

-- Drop `pos` straight down until it hits non-kart geometry, return the
-- ground hit position (or nil if nothing under the kart for `maxDrop`
-- studs). Kart bodies are anchored at hip-height above the road; the
-- mine should sit FLAT on the road, not float at hip-height.
local function snapToGround(pos: Vector3, maxDrop: number): Vector3?
	local kartsFolder = workspace:FindFirstChild("Karts")
	local rcp = RaycastParams.new()
	rcp.FilterType = Enum.RaycastFilterType.Exclude
	rcp.IgnoreWater = true
	rcp.FilterDescendantsInstances = if kartsFolder then { kartsFolder } else {}
	-- Start a few studs above pos so a kart standing right at the drop
	-- point doesn't make the ray miss the road immediately below.
	local origin = pos + Vector3.new(0, 3, 0)
	local result = workspace:Raycast(origin, Vector3.new(0, -(maxDrop + 3), 0), rcp)
	return if result then result.Position else nil
end

-- Detonation reaction on the local victim's kart. `blastPos` is where the
-- mine went off (the closest point on the wire the kart tripped).
--
-- Gameplay is applied through the Effects channel, NOT a client TweenService
-- on body.CFrame: the victim's integrator PivotTos the kart from its
-- authoritative state every tick, so a CFrame tween here would be instantly
-- overwritten — a visual no-op that never actually launches or stuns the
-- victim. The trip-watcher already runs on the victim's OWN client (Traps
-- architecture), so these stamps land on the kart whose integrator reads
-- them. We fling them up + outward (the blast throws them off their line)
-- and briefly stun control so the spin-out reads as a real loss of control.
local function spinOutKart(kart: Model, blastPos: Vector3)
	local body = Karts.getBody(kart)
	if not body then return end

	-- Cosmetic-only scorch flash; the integrator owns position, so this is
	-- the one safe thing to tween directly on the body.
	local origColor = body.Color
	body.Color = Color3.fromRGB(255, 100, 60)
	task.delay(0.35, function()
		if body.Parent then
			TweenService:Create(body, TweenInfo.new(0.15), { Color = origColor }):Play()
		end
	end)

	-- Outward = horizontal direction from the blast toward the kart, so the
	-- explosion shoves them away from the wire. Fall back to the kart's
	-- forward if it's sitting dead-centre on the blast.
	local away = body.Position - blastPos
	local flatAway = Vector3.new(away.X, 0, away.Z)
	local outDir = if flatAway.Magnitude > 0.5 then flatAway.Unit else -body.CFrame.RightVector
	Effects.fling(kart, outDir, CONFIG.FlingOutStudsSec, CONFIG.FlingUpStudsSec)
	Effects.stun(kart, CONFIG.StunSeconds)
end

local function buildProceduralMine(placeCFrame: CFrame, endA: Vector3, endB: Vector3): (Model, BasePart, BasePart, Beam)
	local container = Instance.new("Model")
	container.Name = "TripMine"
	local centerPos = placeCFrame.Position

	local mine = Instance.new("Part")
	mine.Name = "Disc"
	mine.Shape = Enum.PartType.Cylinder
	mine.Size = Vector3.new(0.4, 3, 3)
	mine.CFrame = CFrame.new(centerPos) * CFrame.Angles(0, 0, math.rad(90))
	mine.Anchored = true
	mine.CanCollide = false
	mine.CanQuery = false
	mine.Material = Enum.Material.Metal
	mine.Color = Color3.fromRGB(40, 40, 45)
	mine.Reflectance = 0.2
	mine.Parent = container
	container.PrimaryPart = mine

	local led = Instance.new("Part")
	led.Name = "LED"
	led.Shape = Enum.PartType.Ball
	led.Size = Vector3.new(0.5, 0.5, 0.5)
	led.Anchored = true
	led.CanCollide = false
	led.CanQuery = false
	led.Material = Enum.Material.Neon
	led.Color = CONFIG.LaserColor
	led.CFrame = CFrame.new(centerPos + Vector3.new(0, 0.4, 0))
	led.Parent = container

	local function makePost(pos: Vector3, name: string): BasePart
		local p = Instance.new("Part")
		p.Name = name
		p.Shape = Enum.PartType.Cylinder
		p.Size = Vector3.new(1.2, 0.5, 0.5)
		p.CFrame = CFrame.new(pos)
		p.Anchored = true
		p.CanCollide = false
		p.CanQuery = false
		p.Material = Enum.Material.Metal
		p.Color = Color3.fromRGB(40, 40, 45)
		p.Parent = container
		return p
	end
	local postA = makePost(endA, "PostA")
	local _postB = makePost(endB, "PostB")

	local fromAtt = Instance.new("Attachment")
	fromAtt.Name = "BeamFrom"
	fromAtt.Parent = postA
	local toAtt = Instance.new("Attachment")
	toAtt.Name = "BeamTo"
	toAtt.Parent = _postB

	local beam = Instance.new("Beam")
	beam.Attachment0 = fromAtt
	beam.Attachment1 = toAtt
	beam.Width0 = 0.18
	beam.Width1 = 0.18
	beam.LightEmission = 1
	beam.LightInfluence = 0
	beam.FaceCamera = true
	beam.Color = ColorSequence.new(CONFIG.LaserColor)
	beam.Transparency = NumberSequence.new(0.15)
	beam.Parent = postA

	return container, mine, led, beam
end

local function pulseLoop(armed: () -> boolean, alive: () -> boolean, led: BasePart?, beam: Beam?)
	task.spawn(function()
		while alive() do
			local interval = if armed() then CONFIG.ArmedPulseSeconds else CONFIG.PrearmPulseSeconds
			if led and led.Parent then
				led.Transparency = if led.Transparency > 0.5 then 0 else 0.7
			end
			if beam and beam.Parent then
				local tw = TweenService:Create(beam, TweenInfo.new(interval * 0.5, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), {
					Transparency = NumberSequence.new(if armed() then 0.2 else 0.5),
					Width0 = if armed() then 0.22 else 0.12,
					Width1 = if armed() then 0.22 else 0.12,
				})
				tw:Play()
			end
			task.wait(interval)
		end
	end)
end

return {
	Id = "TripMine",
	Name = "Trip Mine",
	Icon = "⚠️",
	Description = "Drop a proximity mine. Explodes when an opponent drives over it.",
	Cooldown = CONFIG.Cooldown,
	Config = CONFIG,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		-- Skin overlay (if the owner equipped a TripMine cosmetic): every
		-- Assets.* lookup below prefers Skins/<skinId>/... then the default.
		local skinId = Karts.getSkin(kart, "TripMine")

		-- Clamp the drop-behind distance against a wall behind the kart
		-- so the mine doesn't end up half-buried in geometry when the
		-- player drops it while hugging a back wall. The kart's visual
		-- front is -X (forward), so "behind" is +X = body.RightVector.
		local kartBackDir = body.CFrame.RightVector
		local maxBehind = CONFIG.DropBehindStuds
		local wallBehind = distanceToWall(body.Position, kartBackDir, maxBehind + 2)
		local clampedBehind = math.max(2, math.min(maxBehind, wallBehind - CONFIG.WallMarginStuds))

		local placeCFrame = Traps.placementBehind(body, clampedBehind, CONFIG.DropBelowStuds, kart, "TripMine")
		-- Snap to the actual ground so the mine doesn't float at hip
		-- height. Drop up to 12 studs (covers stairs / bridges); if the
		-- ray finds nothing under the drop point (kart was airborne over
		-- a gap), leave the placement at the kart's height.
		local groundHit = snapToGround(placeCFrame.Position, 12)
		if groundHit then
			-- Lift the disc by half its thickness (0.2) so it sits ON the
			-- ground, not inside it.
			placeCFrame = CFrame.new(groundHit + Vector3.new(0, 0.2, 0))
				* (placeCFrame - placeCFrame.Position)
		end
		local wireDir = placeCFrame.RightVector

		-- The asset path is special-cased because we need the wire
		-- endpoints for the segment trigger. If the artist's Model
		-- includes a Beam with two Attachments, we use those endpoints;
		-- otherwise we synthesize a wire from the center along
		-- placeCFrame's RightVector.
		local container: Model
		local trigger: BasePart
		local led: BasePart? = nil
		local beam: Beam? = nil
		local wireA: Vector3
		local wireB: Vector3

		-- Pre-compute wire endpoints clipped to walls on each side. Used
		-- by both the procedural build and the asset fallback path.
		local centerPos = placeCFrame.Position
		local halfMax = CONFIG.WireLengthStuds / 2
		local distLeft = distanceToWall(centerPos, -wireDir, halfMax)
		local distRight = distanceToWall(centerPos, wireDir, halfMax)
		local leftReach = math.max(2, distLeft - CONFIG.WallMarginStuds)
		local rightReach = math.max(2, distRight - CONFIG.WallMarginStuds)
		local clippedWireA = centerPos - wireDir * leftReach + Vector3.new(0, 0.3, 0)
		local clippedWireB = centerPos + wireDir * rightReach + Vector3.new(0, 0.3, 0)

		local clone = Assets.get("TripMine", "Models/Mine", skinId)
		if clone and clone:IsA("Model") then
			if clone.PrimaryPart then clone:PivotTo(placeCFrame) end
			clone.Parent = workspace
			container = clone
			trigger = (clone.PrimaryPart or clone:FindFirstChildWhichIsA("BasePart")) :: BasePart
			local foundLed = clone:FindFirstChild("LED", true)
			if foundLed and foundLed:IsA("BasePart") then led = foundLed end
			local foundBeam = clone:FindFirstChildWhichIsA("Beam", true)
			if foundBeam and foundBeam:IsA("Beam") then beam = foundBeam end
			-- Asset path: keep the artist's authored beam if it exists
			-- (they tuned it for the map's average road width). If the
			-- asset omits the beam, synthesize one clipped to walls.
			if beam and beam.Attachment0 and beam.Attachment1 then
				wireA = beam.Attachment0.WorldPosition
				wireB = beam.Attachment1.WorldPosition
			else
				wireA = clippedWireA
				wireB = clippedWireB
			end
		else
			if clone then clone:Destroy() end
			local built, disc, ledPart, beamInst = buildProceduralMine(placeCFrame, clippedWireA, clippedWireB)
			built.Parent = workspace
			container = built
			trigger = disc
			led = ledPart
			beam = beamInst
			wireA = clippedWireA
			wireB = clippedWireB
		end
		Traps.scrubCollidable(container)

		local scope = Scope.new()
		Traps.bindLifecycle(scope, container)
		scope:CleanAfter(CONFIG.MineLifetimeSeconds)

		local armed = false
		task.delay(CONFIG.ArmDelaySeconds, function() armed = true end)

		local pulseAlive = true
		scope:Add(function() pulseAlive = false end)
		pulseLoop(function() return armed end, function() return pulseAlive end, led, beam)

		Traps.watchSegment(scope, ownerId, container,
			function() return wireA end,
			function() return wireB end,
			CONFIG.TriggerRadiusStuds,
			{
				destroyOnHit = true,
				onHit = function(localKart, hitPos)
					if not armed then return end
					local detonationCF = CFrame.new(hitPos)
					if not Assets.spawnVFX("TripMine", "Explosion", workspace, detonationCF, 1.0, skinId) then
						local boom = VFX.burstSphere(hitPos, Color3.fromRGB(255, 200, 60), 1, CONFIG.ExplosionPeakStuds, 0.25)
						boom.Color = Color3.fromRGB(255, 80, 30)
						VFX.burstRing(hitPos, CONFIG.LaserColor, 1, CONFIG.ExplosionPeakStuds * 0.9, 0.4)

						local att = Instance.new("Attachment")
						att.WorldCFrame = detonationCF
						att.Parent = workspace.Terrain
						local pe = Instance.new("ParticleEmitter")
						pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
						pe.Color = ColorSequence.new(Color3.fromRGB(255, 230, 120), Color3.fromRGB(255, 60, 30))
						pe.Transparency = NumberSequence.new({
							NumberSequenceKeypoint.new(0, 0),
							NumberSequenceKeypoint.new(1, 1),
						})
						pe.Lifetime = NumberRange.new(0.3, 0.6)
						pe.Rate = 0
						pe.Size = NumberSequence.new(0.5, 0.05)
						pe.Speed = NumberRange.new(10, 22)
						pe.SpreadAngle = Vector2.new(180, 180)
						pe.LightEmission = 1
						pe.Acceleration = Vector3.new(0, -25, 0)
						pe.Parent = att
						pe:Emit(28)
						Debris:AddItem(att, 1.5)
					end

					Assets.playSoundWithFallback("TripMine", "Alarm", workspace, 0.9, "rbxassetid://138081500", 1, skinId)

					spinOutKart(localKart, hitPos)
				end,
			}
		)
	end,
}
