--!strict
--@title: Abilities.Shockwave

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))

local CONFIG = {
	Radius = 22,
	KnockbackStudsSec = 80,
	RingColor = Color3.fromRGB(180, 80, 255),
	CoreColor = Color3.fromRGB(230, 160, 255),
	CrackColor = Color3.fromRGB(90, 30, 130),
	DebrisCount = 14,
	FallbackBoomId = "rbxassetid://138186576",
}

local RING_COLOR = CONFIG.RingColor
local CORE_COLOR = CONFIG.CoreColor
local CRACK_COLOR = CONFIG.CrackColor

local function spawnDebris(origin: Vector3, count: number)
	for i = 1, count do
		local angle = (i / count) * math.pi * 2 + math.random() * 0.4
		local dir = Vector3.new(math.cos(angle), 0, math.sin(angle))
		local p = Instance.new("Part")
		p.Size = Vector3.new(0.6, 0.6, 0.6)
		p.Material = Enum.Material.Neon
		p.Color = if math.random() < 0.5 then RING_COLOR else CORE_COLOR
		p.Anchored = true
		p.CanCollide = false
		p.CanQuery = false
		p.CanTouch = false
		p.CFrame = CFrame.new(origin + Vector3.new(0, 1, 0))
		p.Parent = MatchScene.localVfxParent()
		local outDist = 8 + math.random() * 14
		local up = 4 + math.random() * 6
		local target = origin + dir * outDist + Vector3.new(0, up, 0)
		TweenService:Create(p, TweenInfo.new(0.55, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			CFrame = CFrame.new(target) * CFrame.Angles(math.random() * 6, math.random() * 6, math.random() * 6),
			Size = Vector3.new(0.05, 0.05, 0.05),
			Transparency = 1,
		}):Play()
		Debris:AddItem(p, 0.7)
	end
end

local function groundCrack(origin: Vector3, toRadius: number)
	local p = Instance.new("Part")
	p.Shape = Enum.PartType.Cylinder
	p.Material = Enum.Material.Slate
	p.Color = CRACK_COLOR
	p.Transparency = 0.2
	p.CFrame = CFrame.new(origin - Vector3.new(0, 2.5, 0)) * CFrame.Angles(0, 0, math.rad(90))
	p.Size = Vector3.new(0.2, 2, 2)
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Parent = MatchScene.localVfxParent()
	TweenService:Create(p, TweenInfo.new(0.55, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), {
		Size = Vector3.new(0.2, toRadius * 2, toRadius * 2),
		Transparency = 1,
	}):Play()
	Debris:AddItem(p, 0.7)
end

return Runtime.compile({
	Id = "Shockwave",
	Disabled = true, -- parked: not in active roster
	Name = "Shockwave",
	Icon = "🟣",
	Image = "rbxassetid://105331607437876",
	Description = "Burst of purple energy that flings nearby karts off-course.",
	Cooldown = 9.0,

	-- not requireTarget: self-cast in empty space still plays the boom
	Shape = "aoe",
	Range = CONFIG.Radius,

	Steps = {
		{ prim = "effect", on = "server", kind = "knockback", speed = CONFIG.KnockbackStudsSec, dirFrom = "caster" },
	},

	-- GOTCHA: do NOT VFX.knockbackTween here; it fights the victim integrator (visual no-op)
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local origin = Karts.getPos(kart) or body.Position
		local skinId = Karts.getSkin(kart, "Shockwave")

		Assets.spawnVFX("Shockwave", "Burst", MatchScene.localVfxParent(), CFrame.new(origin), 0.8, skinId)

		VFX.burstRing(origin, RING_COLOR, 0.5, CONFIG.Radius, 0.5)
		groundCrack(origin, CONFIG.Radius)

		local core = VFX.burstSphere(origin, CORE_COLOR, 1.5, CONFIG.Radius, 0.45)
		core.Transparency = 0.35
		VFX.burstSphere(origin, RING_COLOR, 0.8, 8, 0.2)

		spawnDebris(origin, CONFIG.DebrisCount)

		Assets.playSoundWithFallback("Shockwave", "Boom", body, 1.0, CONFIG.FallbackBoomId, 1.0, skinId)
	end,

	Preview = function(kart, kit, ctx)
		kit.sound("Boom")
		if not kit.vfx("Burst", "ground") then
			kit.ring(RING_COLOR, 0.5, CONFIG.Radius, 0.5)
			kit.sphere(CORE_COLOR, 1.5, CONFIG.Radius, 0.45)
			kit.sphere(RING_COLOR, 0.8, 8, 0.2)
			kit.debris(RING_COLOR, CONFIG.DebrisCount)
		end
	end,
})
