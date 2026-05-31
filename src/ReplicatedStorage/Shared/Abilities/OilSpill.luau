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
	-- Placement
	DropBehindStuds = 8,
	DropBelowStuds = 1,

	-- Lifetime + trigger
	LifetimeSeconds = 8,
	TriggerRadius = 11,
	-- "Lose traction" = a brief momentum-preserving slow rather than a hard
	-- stop, so a kart that hits the oil skids and bleeds speed but keeps
	-- gliding (matches the feel; see ability bug pattern 4).
	SlipDurationSeconds = 1.5,
	SlipFactor = 0.45,

	-- Puddle visual (procedural fallback)
	PuddleDiameterStuds = 22,
	SheenDiameterStuds = 15,
	OilColor = Color3.fromRGB(20, 25, 30),
	SheenColor = Color3.fromRGB(80, 60, 110),

	-- Cooldown shown in init
	Cooldown = 7.0,
}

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

local function slipKart(kart: Model)
	local body = Karts.getBody(kart)
	if not body then return end

	-- Gameplay via the Effects channel. The trap watcher runs on the
	-- VICTIM's own client (Traps.watchPoint only checks the local kart),
	-- so stamping Effect_Slow_* here lands on the kart whose integrator
	-- reads it next tick — the slow actually sticks. The old code tweened
	-- body.CFrame directly, which the integrator PivotTos over every tick
	-- (it never moved the kart), and stamped a dead `OilStunUntil`
	-- attribute that nothing consumed.
	Effects.slow(kart, CONFIG.SlipFactor, CONFIG.SlipDurationSeconds)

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

	if not Assets.playSound("OilSpill", "Slip", body, 0.8) then
		VFX.playSound(body, "rbxassetid://9114471324", 0.6)
	end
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
		local kart = kartModel or Karts.findByOwner(ownerId)
		local body = Karts.getBody(kart)
		if not body then return end

		local placeCFrame = Traps.placementBehind(body, CONFIG.DropBehindStuds, CONFIG.DropBelowStuds, kart, "OilSpill")
		local prop = Traps.loadProp("OilSpill", "Models/Puddle", placeCFrame, buildProceduralPuddle)

		Traps.lifetime(prop.container, CONFIG.LifetimeSeconds)

		if not prop.fromAsset then animateSheen(prop.container) end

		local scope = Scope.new()
		Traps.bindLifecycle(scope, prop.container)

		Traps.watchPoint(scope, ownerId, prop.container,
			function() return prop.trigger.Position end,
			CONFIG.TriggerRadius,
			{ onHit = function(localKart) slipKart(localKart) end }
		)
	end,
}
