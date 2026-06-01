--!strict
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local CONFIG = {
	-- The kart LEAKS oil behind it as it drives: one spill dropped every
	-- LeakIntervalSeconds for LeakDurationSeconds, trailing along the driving
	-- line. Each spill then sits on the road for SpillLifetimeSeconds — a
	-- long-lived hazard others have to route around.
	LeakDurationSeconds = 3,
	LeakIntervalSeconds = 1.5, -- ~0.67 spills/sec; lower = leak faster
	LeakBehindStuds = 4, -- drop this far behind the kart's center
	SpillLifetimeSeconds = 150, -- ~2.5 min on the track
	TriggerRadiusPerSpill = 4,
	-- Render the slip hitboxes (blue discs) for tuning. Off in play.
	DebugZone = false,

	-- "Lose traction": cut the brakes so the kart can't grip and slides/coasts
	-- (the slippery feel) + a light top-speed nick. Momentum-preserving, so
	-- it's a loss of control, never a freeze (game-feel rule).
	SlideSeconds = 1.6, -- brakes-cut window: how long they can't grip
	SlipFactor = 0.8, -- top-speed cap while slipping (1 = no slow)
	SlipDurationSeconds = 1.2,
	-- The cartoon donut is an ESCALATION, not every hit: only once a kart has
	-- slid through SpinAfterHits spills from this trail does it spin out.
	SpinAfterHits = 3,
	SpinRate = math.rad(420), -- ~1.17 rev/sec donut
	SpinSeconds = 0.7,

	-- Puddle visual (procedural fallback)
	PuddleDiameterStuds = 22,
	SheenDiameterStuds = 15,
	OilColor = Color3.fromRGB(20, 25, 30),
	SheenColor = Color3.fromRGB(80, 60, 110),

	-- Cooldown shown in init
	Cooldown = 7.0,
}

-- Drop `pos` straight down onto the first non-kart surface so the oil sits
-- ON the road instead of floating at the kart's hip height. Excludes karts
-- and `ignore` (the spill container being built) so the ray doesn't catch a
-- sibling spill. Returns the ground hit, or nil if nothing's under the drop
-- point (kart was airborne over a gap).
local function snapToGround(pos: Vector3, maxDrop: number, ignore: Instance?): Vector3?
	local kartsFolder = workspace:FindFirstChild("Karts")
	local rcp = RaycastParams.new()
	rcp.FilterType = Enum.RaycastFilterType.Exclude
	rcp.IgnoreWater = true
	local filter: { Instance } = {}
	if kartsFolder then table.insert(filter, kartsFolder) end
	if ignore then table.insert(filter, ignore) end
	rcp.FilterDescendantsInstances = filter
	local origin = pos + Vector3.new(0, 3, 0)
	local result = workspace:Raycast(origin, Vector3.new(0, -(maxDrop + 3), 0), rcp)
	return if result then result.Position else nil
end

local function buildProceduralPuddle(placeCFrame: CFrame): (Model, BasePart)
	local container = Instance.new("Model")
	container.Name = "OilSpill"

	local puddle = Instance.new("Part")
	puddle.Name = "Puddle"
	puddle.Shape = Enum.PartType.Cylinder
	-- Cylinder long axis is X; rotate so the disc lies flat.
	puddle.Size = Vector3.new(0.2, CONFIG.PuddleDiameterStuds, CONFIG.PuddleDiameterStuds)
	puddle.Anchored = true
	puddle.CanCollide = false
	puddle.CanQuery = true
	puddle.Material = Enum.Material.Slate
	puddle.Color = CONFIG.OilColor
	puddle.Reflectance = 0.35
	puddle.Transparency = 0.15
	puddle.CFrame = placeCFrame * CFrame.Angles(0, 0, math.rad(90))
	puddle.Parent = container

	local sheen = Instance.new("Part")
	sheen.Name = "Sheen"
	sheen.Shape = Enum.PartType.Cylinder
	sheen.Size = Vector3.new(0.22, CONFIG.SheenDiameterStuds, CONFIG.SheenDiameterStuds)
	sheen.Anchored = true
	sheen.CanCollide = false
	sheen.CanQuery = false
	sheen.Material = Enum.Material.Neon
	sheen.Color = CONFIG.SheenColor
	sheen.Transparency = 0.75
	sheen.CFrame = puddle.CFrame
	sheen.Parent = container

	container.PrimaryPart = puddle
	return container, puddle
end

local function slipKart(kart: Model, hitCount: number)
	local body = Karts.getBody(kart)
	if not body then return end

	-- Gameplay via the Effects channel. The watcher runs on the VICTIM's own
	-- client (Traps.watchPoint only checks the local kart), so these stamps
	-- land on the kart whose integrator reads them next tick.
	-- Base slip on every spill: brakesCut so they can't grip and slide on, plus
	-- a light top-speed nick. Momentum-preserving — the kart keeps gliding.
	Effects.brakesCut(kart, CONFIG.SlideSeconds)
	Effects.slow(kart, CONFIG.SlipFactor, CONFIG.SlipDurationSeconds)
	-- Escalation only: once they've slid through several spills of this trail
	-- it tips into a full cartoon donut.
	if hitCount >= CONFIG.SpinAfterHits then
		Effects.tumble(kart, CONFIG.SpinRate, CONFIG.SpinSeconds)
	end

	local skidAtt = Instance.new("Attachment")
	skidAtt.Parent = body
	local skid = Instance.new("ParticleEmitter")
	skid.Texture = "rbxasset://textures/particles/smoke_main.dds"
	skid.Color = ColorSequence.new(CONFIG.OilColor, CONFIG.SheenColor)
	skid.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	skid.Lifetime = NumberRange.new(0.4, 0.8)
	skid.Rate = 0
	skid.Size = NumberSequence.new(0.6, 2.2)
	skid.Speed = NumberRange.new(1, 4)
	skid.SpreadAngle = Vector2.new(40, 40)
	skid.Acceleration = Vector3.new(0, -4, 0)
	skid.Rotation = NumberRange.new(0, 360)
	skid.Parent = skidAtt
	skid:Emit(24)
	Debris:AddItem(skidAtt, 1.5)

	Assets.playSoundWithFallback("OilSpill", "Slip", body, 0.8, "rbxassetid://9114471324", 0.6)
end

-- The slip hitbox. The authored DefaultOilSpill part carries its own visual
-- + VFX, so the script never knows exactly where its "wet" area reads — this
-- part marks the actual trigger radius. Invisible in play; flip CONFIG.DebugZone
-- on to render it blue + semi-transparent for eyeballing the hit area.
local function buildTriggerZone(placeCFrame: CFrame, radius: number): BasePart
	local zone = Instance.new("Part")
	zone.Name = "TriggerZone"
	zone.Shape = Enum.PartType.Cylinder
	-- Cylinder long axis is X; rotate flat like the procedural puddle.
	zone.Size = Vector3.new(0.4, radius * 2, radius * 2)
	zone.Anchored = true
	zone.CanCollide = false
	zone.CanQuery = false
	zone.CanTouch = false
	if CONFIG.DebugZone then
		zone.Material = Enum.Material.ForceField
		zone.Color = Color3.fromRGB(40, 120, 255)
		zone.Transparency = 0.6
	else
		zone.Transparency = 1
	end
	zone.CFrame = placeCFrame * CFrame.Angles(0, 0, math.rad(90))
	return zone
end

local function animateSheen(propRoot: Model)
	local sheen = propRoot:FindFirstChild("Sheen")
	if not sheen or not sheen:IsA("BasePart") then return end
	task.spawn(function()
		while sheen.Parent do
			local up = TweenService:Create(sheen, TweenInfo.new(0.5, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Transparency = 0.55 })
			up:Play(); up.Completed:Wait()
			if not sheen.Parent then return end
			local down = TweenService:Create(sheen, TweenInfo.new(0.5, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Transparency = 0.85 })
			down:Play(); down.Completed:Wait()
		end
	end)
end

return {
	Id = "OilSpill",
	Name = "Oil Spill",
	Icon = "🛢️",
	Description = "Spill slippery oil. Cars driving through lose traction.",
	Cooldown = CONFIG.Cooldown,
	Config = CONFIG,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		-- All leaked spills + their hitboxes live under one container so they
		-- share a single lifetime/cleanup. DefaultOilSpill is a single PART
		-- with its own VFX parented inside (we place it directly and spawn
		-- nothing on top); the procedural puddle is built per-spill when the
		-- asset is missing.
		local fromAsset = Assets.has("OilSpill", "Models/DefaultOilSpill")
		local container = Instance.new("Model")
		container.Name = "OilSpill"
		container.Parent = workspace

		local scope = Scope.new()
		Traps.bindLifecycle(scope, container)

		-- Per-victim hit tally (this client's own kart; the activator's client
		-- has no victim so it counts nothing). Drives the spin escalation.
		local hitCount = 0
		local function onSpillHit(localKart: Model)
			hitCount += 1
			slipKart(localKart, hitCount)
		end

		-- Drop one spill behind the kart at its CURRENT pose, snapped to the
		-- road, with its own slip hitbox + watcher. Each spill is its OWN sub-
		-- model under the shared container so it can be consumed (destroyed)
		-- on a slip independently of the rest of the trail.
		local function dropSpill()
			local placeCFrame = Traps.placementBehind(body, CONFIG.LeakBehindStuds, 0, kart, "OilSpill")
			local lookVec = placeCFrame.LookVector
			local pos = placeCFrame.Position

			-- The VISUAL sits on the road; snap straight down (up to 12 studs).
			local ground = snapToGround(pos, 12, container)
			local oilPos = if ground then ground + Vector3.new(0, 0.05, 0) else pos
			local oilCF = CFrame.lookAt(oilPos, oilPos + lookVec)

			local spill = Instance.new("Model")
			spill.Name = "Spill"
			spill.Parent = container

			if fromAsset then
				local part = Assets.get("OilSpill", "Models/DefaultOilSpill")
				if part and part:IsA("BasePart") then
					part.CFrame = oilCF
					part.Anchored = true
					Traps.scrubCollidable(part) -- karts drive THROUGH the oil
					part.Parent = spill
				end
			else
				local puddle = buildProceduralPuddle(oilCF)
				Traps.scrubCollidable(puddle)
				puddle.Parent = spill
				animateSheen(puddle)
			end

			-- Hitbox kept at the kart's drop height (not the ground) so the
			-- watcher's 3D distance check reads as horizontal coverage against
			-- the driving kart's body, which also sits at hip height.
			local zone = buildTriggerZone(CFrame.lookAt(pos, pos + lookVec), CONFIG.TriggerRadiusPerSpill)
			zone.Parent = spill

			-- Single-use per spill: when the local victim slips on THIS puddle it
			-- disappears (destroyOnHit removes the spill sub-model). The rest of
			-- the trail stays until hit or until the container's lifetime ends.
			Traps.watchPoint(scope, ownerId, spill,
				function() return zone.Position end,
				CONFIG.TriggerRadiusPerSpill,
				{ onHit = function(localKart) onSpillHit(localKart) end, destroyOnHit = true }
			)
		end

		-- Leak loop: one spill per LeakIntervalSeconds for LeakDurationSeconds,
		-- trailing oil along the driving line. Runs on every client; the
		-- watchers only ever slip the LOCAL victim. Stops if the kart vanishes
		-- (respawn) or the container is cleaned.
		task.spawn(function()
			local elapsed = 0
			while container.Parent and body.Parent and elapsed <= CONFIG.LeakDurationSeconds do
				dropSpill()
				task.wait(CONFIG.LeakIntervalSeconds)
				elapsed += CONFIG.LeakIntervalSeconds
			end
		end)

		-- Whole trail lingers ~2.5 min: last spill drops at LeakDuration and
		-- should still live SpillLifetimeSeconds after that.
		Traps.lifetime(container, CONFIG.LeakDurationSeconds + CONFIG.SpillLifetimeSeconds)
	end,
}
