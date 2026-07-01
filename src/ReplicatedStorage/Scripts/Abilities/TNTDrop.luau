--!strict
--@title: Abilities.TNTDrop
-- Stays imperative: timed positional AoE (snapshot blast radius on fuse end) — no primitive expresses it.

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Debris = game:GetService("Debris")
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local ABILITY_ID = "TNTDrop"
local CONFIG = {
	DropBehindStuds = 8,
	DropLiftStuds = 1,
	FuseSeconds = 2.0,
	ExplosionRadiusStuds = 32,
	ExplosionPeakStuds = 34,
	BoomColor = Color3.fromRGB(255, 140, 30),
	BoomCore = Color3.fromRGB(255, 90, 30),
	BlastFlingOutStudsSec = 48,
	BlastFlingUpStudsSec = 58,
	TumbleSpinRate = math.rad(540),
	TumbleSeconds = 1.5,
	FallbackBoomId = "rbxassetid://138081500",
}

local function buildProceduralCrate(placeCFrame: CFrame): (Model, BasePart)
	local container = Instance.new("Model")
	container.Name = "TNTCrate"
	local crate = Instance.new("Part")
	crate.Name = "Body"
	crate.Size = Vector3.new(4, 4, 4)
	crate.Anchored = true
	crate.CanCollide = false
	crate.CanQuery = false
	crate.Material = Enum.Material.WoodPlanks
	crate.Color = Color3.fromRGB(170, 40, 30)
	crate.CFrame = placeCFrame
	crate.Parent = container
	container.PrimaryPart = crate
	for _, axisCF in {
		CFrame.new(0, 0, 2.01),
		CFrame.new(0, 0, -2.01),
		CFrame.new(2.01, 0, 0) * CFrame.Angles(0, math.rad(90), 0),
		CFrame.new(-2.01, 0, 0) * CFrame.Angles(0, math.rad(90), 0),
	} do
		local stripe = Instance.new("Part")
		stripe.Size = Vector3.new(4, 0.6, 0.05)
		stripe.Anchored = true
		stripe.CanCollide = false
		stripe.CanQuery = false
		stripe.Material = Enum.Material.SmoothPlastic
		stripe.Color = Color3.fromRGB(20, 20, 20)
		stripe.CFrame = crate.CFrame * axisCF
		stripe.Parent = container
	end
	local billboard = Instance.new("BillboardGui")
	billboard.Size = UDim2.new(0, 80, 0, 30)
	billboard.StudsOffset = Vector3.new(0, 3, 0)
	billboard.AlwaysOnTop = true
	billboard.Parent = crate
	local label = Instance.new("TextLabel")
	label.Name = "FuseLabel"
	label.Size = UDim2.new(1, 0, 1, 0)
	label.BackgroundColor3 = Color3.fromRGB(120, 30, 25)
	label.BackgroundTransparency = 0.2
	label.TextColor3 = Color3.fromRGB(255, 230, 80)
	label.TextScaled = true
	label.Font = Enum.Font.GothamBlack
	label.Text = "TNT"
	label.Parent = billboard
	return container, crate
end

-- victim-authoritative
local function blastKart(kart: Model, detonationPos: Vector3)
	local body = Karts.getBody(kart)
	if not body then return end
	local away = body.Position - detonationPos
	local flat = Vector3.new(away.X, 0, away.Z)
	if flat.Magnitude < 1e-3 then flat = -body.CFrame.RightVector end
	Effects.fling(kart, flat, CONFIG.BlastFlingOutStudsSec, CONFIG.BlastFlingUpStudsSec)
	Effects.tumble(kart, CONFIG.TumbleSpinRate, CONFIG.TumbleSeconds)
end

local function animateCrate(container: Model, body: BasePart, label: TextLabel?, fuseSeconds: number, allowSwell: boolean)
	task.spawn(function()
		local baseCF = body.CFrame
		local baseSize = body.Size
		local t = 0
		while container.Parent and body.Parent and t < fuseSeconds do
			local dt = task.wait()
			t += dt
			local frac = math.clamp(t / fuseSeconds, 0, 1)
			local wob = math.sin(t * (10 + frac * 35)) * math.rad(3 + frac * 12)
			local hop = math.abs(math.sin(t * (7 + frac * 22))) * frac * 0.7
			container:PivotTo(baseCF * CFrame.new(0, hop, 0) * CFrame.Angles(wob * 0.4, wob, wob * 0.6))
			if allowSwell and frac > 0.75 then
				body.Size = baseSize * (1 + (frac - 0.75) / 0.25 * 0.5)
			end
			if label and label.Parent then
				local remaining = math.max(0, fuseSeconds - t)
				label.Text = tostring(math.ceil(remaining))
				local hot = 1 - (remaining % 1)
				label.TextColor3 = Color3.fromRGB(255, math.floor(230 - hot * 150), math.floor(80 - hot * 60))
			end
		end
	end)
end

local function playDetonationVFX(detonationPos: Vector3, skinId: string?)
	local detonationCF = CFrame.new(detonationPos)
	if not Assets.spawnVFX(ABILITY_ID, "Explosion", MatchScene.localVfxParent(), detonationCF, 1.5, skinId) then
		VFX.burstSphere(detonationPos, CONFIG.BoomColor, 1, CONFIG.ExplosionPeakStuds, 0.4)
		VFX.burstRing(detonationPos, CONFIG.BoomCore, 2, CONFIG.ExplosionPeakStuds * 1.3, 0.55)
		local debrisAtt = Instance.new("Attachment")
		debrisAtt.WorldCFrame = detonationCF
		debrisAtt.Parent = workspace.Terrain
		local pe = Instance.new("ParticleEmitter")
		pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
		pe.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(80, 60, 50)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(40, 30, 25)),
		})
		pe.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.1),
			NumberSequenceKeypoint.new(1, 1),
		})
		pe.Lifetime = NumberRange.new(0.6, 1.2)
		pe.Rate = 0
		pe.Size = NumberSequence.new(0.6, 1.8)
		pe.Speed = NumberRange.new(12, 22)
		pe.SpreadAngle = Vector2.new(180, 180)
		pe.Acceleration = Vector3.new(0, -40, 0)
		pe.Rotation = NumberRange.new(0, 360)
		pe.Parent = debrisAtt
		pe:Emit(40)
		Debris:AddItem(debrisAtt, 2)
	end
	Assets.playSoundWithFallback(ABILITY_ID, "Boom", workspace, 1.0, CONFIG.FallbackBoomId, 1.0, skinId)
end

return Runtime.compile({
	Id = "TNTDrop",
	Name = "TNT Drop",
	Icon = "💣",
	Description = "Drop a wobbling, beeping TNT crate. On 3-2-1 it YEETS anyone nearby sky-high in a dizzy helicopter spin.",
	Cooldown = 6.0,
	Shape = "trap",

	Preview = function(kart, kit, ctx)
		-- ANTICIPATION: drop the crate out the back; kart bobs from losing the load.
		if not kit.dropModel("Models/DefaultTNT", "behind", CONFIG.FuseSeconds) then
			kit.prop({ size = Vector3.new(4, 4, 4), color = Color3.fromRGB(170, 40, 30), material = Enum.Material.WoodPlanks, back = CONFIG.DropBehindStuds, life = CONFIG.FuseSeconds })
		end
		kit.hop(1.2, 0.2)
		local boomAt = kit.anchor("behind").Position

		-- A nervous wobble through the rest of the fuse, after the drop-hop settles
		-- (one motion at a time — starting it now would cancel the hop mid-air).
		task.delay(0.2, function()
			kit.wobble(4, CONFIG.FuseSeconds - 0.2)
		end)

		-- ACTION → REACTION: BOOM behind, the blast rocks the kart forward.
		task.delay(CONFIG.FuseSeconds, function()
			if not kit.vfx("Explosion", "behind") then
				kit.burst(CONFIG.BoomColor, 30, { size = 6, speedMin = 30, speedMax = 70, light = 1, lifeMax = 0.8, at = boomAt })
				kit.ring(CONFIG.BoomCore, 2, CONFIG.ExplosionPeakStuds, 0.5)
				kit.debris(Color3.fromRGB(60, 40, 30), 18)
			end
			kit.sound("Boom", 1.0)
			-- One motion at a time: jolt first, then rock forward once it settles
			-- (firing the lean now would cancel the shake).
			kit.shake(2.6, 0.5)
			task.delay(0.5, function()
				kit.lean(6, 0, 0.12, 0.06)
			end)
		end)
	end,

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local skinId = Karts.getSkin(kart, ABILITY_ID)
		local placeCFrame = Traps.placementBehind(body, CONFIG.DropBehindStuds, -CONFIG.DropLiftStuds, kart, ABILITY_ID)
		local prop = Traps.loadProp(ABILITY_ID, "Models/DefaultTNT", placeCFrame, buildProceduralCrate)

		local lbl = prop.container:FindFirstChild("FuseLabel", true)
		local label: TextLabel? = if lbl and lbl:IsA("TextLabel") then lbl else nil
		animateCrate(prop.container, prop.trigger, label, CONFIG.FuseSeconds, not prop.fromAsset)

		Traps.fuse(prop.container, prop.trigger, CONFIG.FuseSeconds, function(detonationPos)
			playDetonationVFX(detonationPos, skinId)
			Traps.applyLocalAoE(ownerId, detonationPos, CONFIG.ExplosionRadiusStuds, function(victimKart)
				blastKart(victimKart, detonationPos)
			end)
		end)
	end,
})
