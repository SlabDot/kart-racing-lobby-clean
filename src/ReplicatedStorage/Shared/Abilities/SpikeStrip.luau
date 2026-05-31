--!strict
local Debris = game:GetService("Debris")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local CONFIG = {
	DropBehindStuds = 8,
	LifetimeSeconds = 12,

	-- 14 × 1.5 = ~21 studs wide, spans most of the road. Trigger radius
	-- is per-spike so the effective hitbox is one big rectangle.
	SpikeCount = 14,
	SpikeSpacingStuds = 1.5,
	TriggerRadiusPerSpike = 3,

	-- Reaction tuning
	FlashDurationSeconds = 0.1,
	-- Popped tires = lost traction. Routed through the Slow effect (a
	-- multiplicative cap on forward velocity) instead of a CFrame tween
	-- so it actually bites the victim's authoritative kart. Momentum-
	-- preserving: the kart keeps rolling, just capped to SlowFactor of
	-- top speed for SlowDurationSeconds — the "limping on shredded tires"
	-- feel the description promises ("damages and slows").
	SlowFactor = 0.45,
	SlowDurationSeconds = 2.5,

	Cooldown = 7.0,
}

local function buildProceduralStrip(placeCFrame: CFrame): (Model, BasePart, { BasePart })
	local container = Instance.new("Model")
	container.Name = "SpikeStrip"

	local lookVec = placeCFrame.LookVector
	local rightVec = placeCFrame.RightVector
	local centerPos = placeCFrame.Position

	local base = Instance.new("Part")
	base.Name = "Base"
	base.Size = Vector3.new(CONFIG.SpikeCount * CONFIG.SpikeSpacingStuds + 0.6, 0.3, 1.4)
	base.Anchored = true
	base.CanCollide = false
	base.CanQuery = false
	base.Material = Enum.Material.DiamondPlate
	base.Color = Color3.fromRGB(60, 60, 70)
	base.CFrame = CFrame.lookAt(centerPos, centerPos + lookVec) * CFrame.Angles(0, math.rad(90), 0)
	base.Parent = container
	container.PrimaryPart = base

	local spikes: { BasePart } = {}
	local halfRange = (CONFIG.SpikeCount - 1) / 2
	for i = 1, CONFIG.SpikeCount do
		local offset = (i - 1 - halfRange) * CONFIG.SpikeSpacingStuds
		local pos = centerPos + rightVec * offset + Vector3.new(0, 0.4, 0)
		local spike = Instance.new("WedgePart")
		spike.Name = "Spike" .. i
		spike.Size = Vector3.new(0.4, 1.2, 0.8)
		spike.Anchored = true
		spike.CanCollide = false
		spike.CanQuery = false
		spike.Material = Enum.Material.Metal
		spike.Color = Color3.fromRGB(180, 180, 195)
		spike.Reflectance = 0.45
		spike.CFrame = CFrame.lookAt(pos, pos + lookVec)
		spike.Parent = container
		table.insert(spikes, spike)
	end
	return container, base, spikes
end

local function popTires(kart: Model)
	local body = Karts.getBody(kart)
	if not body then return end
	local origColor = body.Color

	body.Color = Color3.fromRGB(255, 50, 50)
	task.delay(CONFIG.FlashDurationSeconds, function()
		if body.Parent then body.Color = origColor end
	end)

	local att = Instance.new("Attachment")
	att.Parent = body
	local sparks = Instance.new("ParticleEmitter")
	sparks.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	sparks.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 230, 150)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 120, 30)),
	})
	sparks.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 1),
	})
	sparks.Lifetime = NumberRange.new(0.3, 0.6)
	sparks.Rate = 0
	sparks.Size = NumberSequence.new(0.4, 0.05)
	sparks.Speed = NumberRange.new(8, 16)
	sparks.SpreadAngle = Vector2.new(180, 180)
	sparks.LightEmission = 0.9
	sparks.Acceleration = Vector3.new(0, -30, 0)
	sparks.Parent = att
	sparks:Emit(40)
	Debris:AddItem(att, 1.2)

	if not Assets.playSound("SpikeStrip", "TirePop", body, 0.9) then
		VFX.playSound(body, "rbxassetid://138081500", 0.4)
	end

	-- The actual gameplay. popTires runs on the VICTIM's own client
	-- (Traps.watchAnyPart only ever tests the local player's kart and
	-- skips the activator), so stamping the Slow effect here lands on the
	-- kart whose integrator is running locally — it takes effect on the
	-- next tick. The old code tweened body.CFrame for a little jolt, which
	-- the integrator (it PivotTos every kart from authoritative state each
	-- tick) immediately overwrote: a visual no-op that never slowed anyone,
	-- so the "slows opponents" promise was dead. Slow caps forward velocity
	-- while preserving momentum, matching the shredded-tire feel.
	Effects.slow(kart, CONFIG.SlowFactor, CONFIG.SlowDurationSeconds)
end

return {
	Id = "SpikeStrip",
	Name = "Spike Strip",
	Icon = "🔩",
	Description = "Lay a strip of spikes across the road. Damages and slows opponents.",
	Cooldown = CONFIG.Cooldown,
	Config = CONFIG,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		local body = Karts.getBody(kart)
		if not body then return end

		local placeCFrame = Traps.placementBehind(body, CONFIG.DropBehindStuds, 0, kart, "SpikeStrip")

		-- We need the per-spike list for the watcher, so this trap can't
		-- use the generic Traps.loadProp (which only returns one trigger
		-- part). Inline the asset-or-procedural choice.
		local container: Model
		local spikes: { BasePart } = {}
		local clone = Assets.get("SpikeStrip", "Models/Strip")
		if clone and clone:IsA("Model") then
			if clone.PrimaryPart then clone:PivotTo(placeCFrame) end
			clone.Parent = workspace
			container = clone
			for _, d in clone:GetDescendants() do
				if d:IsA("BasePart") then table.insert(spikes, d) end
			end
		else
			if clone then clone:Destroy() end
			local built, _base, builtSpikes = buildProceduralStrip(placeCFrame)
			built.Parent = workspace
			container = built
			spikes = builtSpikes
		end
		Traps.scrubCollidable(container)

		if #spikes == 0 then return end

		Traps.lifetime(container, CONFIG.LifetimeSeconds)

		local scope = Scope.new()
		Traps.bindLifecycle(scope, container)

		Traps.watchAnyPart(scope, ownerId, container, spikes,
			CONFIG.TriggerRadiusPerSpike,
			{ onHit = function(localKart) popTires(localKart) end }
		)
	end,
}
