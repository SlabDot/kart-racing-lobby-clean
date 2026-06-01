--!strict
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local CONFIG = {
	Radius = 22,
	-- Knockback shove in studs/sec, fed to Effects.knockback (one-shot impulse
	-- on the victim's own integrator). Replaces the old PUSH_OUT/PUSH_UP studs
	-- which only described the cosmetic CFrame nudge and never moved the kart.
	KnockbackStudsSec = 80,
	-- Procedural-fallback palette. Authored VFX/Burst overrides the look
	-- entirely; these only colour the always-on procedural ring/crack/debris.
	RingColor = Color3.fromRGB(180, 80, 255),
	CoreColor = Color3.fromRGB(230, 160, 255),
	CrackColor = Color3.fromRGB(90, 30, 130),
	DebrisCount = 14,
	-- Fallback boom id when no authored Sounds/Boom asset exists.
	FallbackBoomId = "rbxassetid://138186576",
	-- TODO(skins): per-skin knockback magnitude / radius knobs could be read
	-- off the kart's Skin_Shockwave attribute here for cosmetic-tier variants.
}

local RING_COLOR = CONFIG.RingColor
local CORE_COLOR = CONFIG.CoreColor
local CRACK_COLOR = CONFIG.CrackColor

-- Procedural debris specks: small neon shards flying out + up from the
-- origin, fading as they ride a quick tween. Anchored so they don't
-- fight any active integrator.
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
		p.Parent = workspace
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

-- Ground crack ring: a darker cylinder etched into the floor that
-- expands fast and fades — reads as a fracturing shockwave underfoot.
local function groundCrack(origin: Vector3, toRadius: number)
	local p = Instance.new("Part")
	p.Shape = Enum.PartType.Cylinder
	p.Material = Enum.Material.Slate
	p.Color = CRACK_COLOR
	p.Transparency = 0.2
	-- Long axis on X; rotate so it lies flat. Sit just above ground
	-- height of the kart body so it's visible from above.
	p.CFrame = CFrame.new(origin - Vector3.new(0, 2.5, 0)) * CFrame.Angles(0, 0, math.rad(90))
	p.Size = Vector3.new(0.2, 2, 2)
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Parent = workspace
	TweenService:Create(p, TweenInfo.new(0.55, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), {
		Size = Vector3.new(0.2, toRadius * 2, toRadius * 2),
		Transparency = 1,
	}):Play()
	Debris:AddItem(p, 0.7)
end

return {
	Id = "Shockwave",
	Name = "Shockwave",
	Icon = "🟣",
	Description = "Burst of purple energy that flings nearby karts off-course.",
	Cooldown = 8.0,
	Config = CONFIG,

	-- Authoritative gameplay. The knockback used to live in OnActivated as a
	-- client-side VFX.knockbackTween on opp.body -- but that anchors + CFrame-
	-- tweens the body, which the victim's integrator PivotTos over every tick
	-- from authoritative state, so it never actually shoved anyone (a visual
	-- no-op on the victim's own machine). Stamp the impulse through the Effects
	-- channel instead so each victim's own integrator applies it. Runs once on
	-- the server; the attribute write replicates so every client's sim agrees.
	OnServerActivated = function(ownerId: number)
		local activator = Karts.findByOwner(ownerId)
		local body = Karts.getBody(activator)
		if not body then return end

		local origin = body.Position
		for _, opp in Karts.opponentsInRadius(origin, ownerId, CONFIG.Radius) do
			local flat = opp.body.Position - origin
			flat = Vector3.new(flat.X, 0, flat.Z)
			-- Degenerate (kart sitting exactly on the origin): pick an
			-- arbitrary horizontal so it still gets shoved somewhere.
			local dir = if flat.Magnitude > 0.001 then flat.Unit else Vector3.new(1, 0, 0)
			Effects.knockback(opp.kart, dir, CONFIG.KnockbackStudsSec)
		end
	end,

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local origin = body.Position
		-- Skin overlay: a cosmetic skin can override the burst/boom slots
		-- without touching gameplay (procedural fallback stays in place).
		local skinId = Karts.getSkin(kart, "Shockwave")

		-- Asset-authored burst first, layered procedural juice second.
		-- We always draw the procedural ring/crack so the visual reads
		-- even with the asset present; only the central explosive ball
		-- is gated behind the asset miss.
		Assets.spawnVFX("Shockwave", "Burst", workspace, CFrame.new(origin), 0.8, skinId)

		-- Outer flat ring + ground crack stack: ring on top, crack
		-- underneath. Both expand to full radius in ~0.55s.
		VFX.burstRing(origin, RING_COLOR, 0.5, CONFIG.Radius, 0.5)
		groundCrack(origin, CONFIG.Radius)

		-- Bigger explosive core: brighter, slightly bigger than the
		-- legacy sphere, with a quick inner flash for punch.
		local core = VFX.burstSphere(origin, CORE_COLOR, 1.5, CONFIG.Radius, 0.45)
		core.Transparency = 0.35
		VFX.burstSphere(origin, RING_COLOR, 0.8, 8, 0.2)

		-- Debris specks fly out alongside the ring.
		spawnDebris(origin, CONFIG.DebrisCount)

		-- Deep boom: asset Sound if authored, else a punchy default
		-- explosion id so even without uploaded audio there's a thump.
		Assets.playSoundWithFallback("Shockwave", "Boom", body, 1.0, CONFIG.FallbackBoomId, 1.0, skinId)

		-- NOTE: the actual knockback is applied server-side via the Effects
		-- channel (OnServerActivated above), so each victim's own integrator
		-- shoves them and the motion replicates everywhere. We deliberately do
		-- NOT VFX.knockbackTween here: anchoring + CFrame-tweening the victim
		-- body fights its integrator (which re-PivotTos from authoritative
		-- state each tick), so it was a visual no-op on the victim's machine.
	end,
}
