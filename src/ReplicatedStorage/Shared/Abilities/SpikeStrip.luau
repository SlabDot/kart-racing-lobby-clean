--!strict
local Debris = game:GetService("Debris")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local CONFIG = {
	DropBehindStuds = 8,
	LifetimeSeconds = 12, -- max time on the road if nobody ever hits it
	-- Single-use: the strip is spent on the first car that drives over it. A
	-- short beat after the pop so the spark/VFX reads, then it's gone.
	ConsumeFadeSeconds = 0.5,

	-- 14 × 1.5 = ~21 studs wide, spans most of the road. Trigger radius
	-- is per-spike so the effective hitbox is one big rectangle.
	SpikeCount = 14,
	SpikeSpacingStuds = 1.5,
	TriggerRadiusPerSpike = 3,

	-- Authored DefaultSpike model path: scatter a handful of single
	-- spikes across the road instead of the dense procedural strip.
	-- ModelSpacing × count spans ~road width; ScatterDepth jitters them
	-- fore/aft so the field reads as dropped, not ruled.
	SpikeModelCount = 8,
	ModelSpacingStuds = 2.8,
	ScatterDepthStuds = 1.6,
	-- How long each spike's own authored VFX plays after a kart trips it.
	VFXDurationSeconds = 2.5,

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

	-- Fallback tire-pop id when no authored Sounds/TirePop asset exists.
	FallbackPopId = "rbxassetid://138081500",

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

	Assets.playSoundWithFallback("SpikeStrip", "TirePop", body, 0.9, CONFIG.FallbackPopId, 0.4)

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

-- Toggle a spike's authored VFX (emitters / beams / trails / lights under
-- its VFX folder). Spawned spikes start with VFX off; tripping the trap
-- turns them on for VFXDurationSeconds. Runs on the victim's own client,
-- the same as every trap reaction in this architecture.
local function setSpikeVFX(spikeModel: Instance, on: boolean)
	local vfxRoot = spikeModel:FindFirstChild("VFX") or spikeModel
	for _, d in vfxRoot:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Trail") or d:IsA("Light") then
			d.Enabled = on
		end
	end
end

local function playSpikeVFX(spikeModel: Instance, duration: number)
	setSpikeVFX(spikeModel, true)
	task.delay(duration, function()
		if spikeModel.Parent then setSpikeVFX(spikeModel, false) end
	end)
end

return {
	Id = "SpikeStrip",
	Name = "Spike Strip",
	Icon = "🔩",
	Description = "Lay a strip of spikes across the road. Damages and slows opponents.",
	Cooldown = CONFIG.Cooldown,
	Config = CONFIG,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local placeCFrame = Traps.placementBehind(body, CONFIG.DropBehindStuds, 0, kart, "SpikeStrip")
		-- Activator's spike skin (if any) overrides the dropped spike model;
		-- nil falls through to the default model, then the procedural strip.
		local skinId = Karts.getSkin(kart, "SpikeStrip")

		-- We need the per-spike list for the watcher (and per-spike VFX),
		-- so this trap can't use the generic Traps.loadProp. Inline the
		-- asset-or-procedural choice.
		local container: Model
		local spikes: { BasePart } = {}      -- trigger parts, one per spike
		local spikeModels: { Instance } = {} -- authored spike models (for VFX)

		if Assets.has("SpikeStrip", "Models/DefaultSpike", skinId) then
			-- DefaultSpike is a single small spike, so scatter
			-- SpikeModelCount copies across the road behind the kart.
			-- Each carries its own VFX, which we start disabled and fire
			-- on trip.
			container = Instance.new("Model")
			container.Name = "SpikeStrip"
			container.Parent = workspace

			local lookVec = placeCFrame.LookVector
			local rightVec = placeCFrame.RightVector
			local center = placeCFrame.Position
			local half = (CONFIG.SpikeModelCount - 1) / 2
			for i = 1, CONFIG.SpikeModelCount do
				local spike = Assets.get("SpikeStrip", "Models/DefaultSpike", skinId)
				if not spike or not spike:IsA("Model") then continue end
				-- Tolerate an unset PrimaryPart so PivotTo lands the spike
				-- instead of leaving it at the origin.
				spike.PrimaryPart = spike.PrimaryPart or (spike:FindFirstChildWhichIsA("BasePart") :: BasePart?)
				local across = (i - 1 - half) * CONFIG.ModelSpacingStuds
				local depth = (if i % 2 == 0 then 1 else -1) * CONFIG.ScatterDepthStuds
				local pos = center + rightVec * across + lookVec * depth
				spike:PivotTo(CFrame.lookAt(pos, pos + lookVec))
				spike.Parent = container
				setSpikeVFX(spike, false)
				table.insert(spikeModels, spike)
				local trig = spike.PrimaryPart or (spike:FindFirstChildWhichIsA("BasePart") :: BasePart?)
				if trig then table.insert(spikes, trig) end
			end
		else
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
			{ onHit = function(localKart)
				popTires(localKart)
				for _, m in spikeModels do
					playSpikeVFX(m, CONFIG.VFXDurationSeconds)
				end
				-- Spent on first contact: retire the whole strip shortly after
				-- the pop (overrides the lifetime). The watcher already fired
				-- once and won't re-trigger; this just makes it disappear.
				Traps.lifetime(container, CONFIG.ConsumeFadeSeconds)
			end }
		)
	end,
}
