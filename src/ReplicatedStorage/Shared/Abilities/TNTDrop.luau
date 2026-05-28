--!strict
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))

local CONFIG = {
	DropBehindStuds = 8,
	DropLiftStuds = 1,

	FuseSeconds = 2.0,

	ExplosionRadiusStuds = 18,
	ExplosionPeakStuds = 20,

	BoomColor = Color3.fromRGB(255, 140, 30),
	BoomCore = Color3.fromRGB(255, 90, 30),

	KnockbackHeightStuds = 6,
	KnockbackOutSeconds = 0.15,
	KnockbackBackSeconds = 0.25,

	Cooldown = 6.0,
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

local function knockbackKart(kart: Model)
	local body = Karts.getBody(kart)
	if not body then return end
	local origColor = body.Color
	local origCFrame = body.CFrame
	body.Color = Color3.fromRGB(255, 80, 60)
	local up = TweenService:Create(body, TweenInfo.new(CONFIG.KnockbackOutSeconds, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		CFrame = origCFrame * CFrame.new(0, CONFIG.KnockbackHeightStuds, 0),
	})
	up:Play()
	up.Completed:Connect(function()
		if not body.Parent then return end
		TweenService:Create(body, TweenInfo.new(CONFIG.KnockbackBackSeconds, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			CFrame = origCFrame,
			Color = origColor,
		}):Play()
	end)
end

local function fuseBlinker(container: Model, fuseLabel: TextLabel)
	task.spawn(function()
		local elapsed = 0
		local on = false
		while elapsed < CONFIG.FuseSeconds and container.Parent and fuseLabel.Parent do
			local frac = elapsed / CONFIG.FuseSeconds
			local interval = 0.5 - frac * 0.4
			on = not on
			fuseLabel.BackgroundColor3 = if on
				then Color3.fromRGB(255, 200, 60)
				else Color3.fromRGB(120, 30, 25)
			task.wait(interval)
			elapsed += interval
		end
	end)
end

local function playDetonationVFX(detonationPos: Vector3)
	local detonationCF = CFrame.new(detonationPos)
	if not Assets.spawnVFX("TNTDrop", "Explosion", workspace, detonationCF, 1.5) then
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

	if not Assets.playSound("TNTDrop", "Boom", workspace, 1.0) then
		local s = Instance.new("Sound")
		s.SoundId = "rbxassetid://138081500"
		s.Volume = 1
		s.Parent = workspace.Terrain
		s:Play()
		Debris:AddItem(s, 5)
	end
end

return {
	Id = "TNTDrop",
	Name = "TNT Drop",
	Icon = "💣",
	Description = "Drop an explosive crate behind your kart. Knocks back nearby opponents.",
	Cooldown = CONFIG.Cooldown,
	Config = CONFIG,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		local body = Karts.getBody(kart)
		if not body then return end

		local placeCFrame = Traps.placementBehind(body, CONFIG.DropBehindStuds, -CONFIG.DropLiftStuds, kart, "TNTDrop")
		local prop = Traps.loadProp("TNTDrop", "Models/TNTCrate", placeCFrame, buildProceduralCrate)

		local lbl = prop.container:FindFirstChild("FuseLabel", true)
		if lbl and lbl:IsA("TextLabel") then fuseBlinker(prop.container, lbl) end

		Traps.fuse(prop.container, prop.trigger, CONFIG.FuseSeconds, function(detonationPos)
			playDetonationVFX(detonationPos)
			-- Each client checks their own kart against the blast — no
			-- server-side iteration, so out-of-sync kart positions on
			-- the server don't cause missed/false hits.
			Traps.applyLocalAoE(ownerId, detonationPos, CONFIG.ExplosionRadiusStuds, knockbackKart)
		end)
	end,
}
