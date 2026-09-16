--!strict

local Debris = game:GetService("Debris")

local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local Karts = require(script.Parent.Parent.Util:WaitForChild("Karts"))
local VFX = require(script.Parent.Parent.Util:WaitForChild("VFX"))
local Scope = require(script.Parent.Parent.Util:WaitForChild("Scope"))
local Traps = require(script.Parent.Parent.Util:WaitForChild("Traps"))
local Effects = require(script.Parent.Parent.Util:WaitForChild("Effects"))

local CONFIG = {
	BehindStuds = 4,
	TriggerRadius = 9,
	CloudLifetime = 8,
	SlowFactor = 0.55,
	SlowSeconds = 1.6,
	WobbleRate = math.rad(150), -- gentle wobble, not a full spin
	WobbleSeconds = 1.1,
	Gas = Color3.fromRGB(130, 210, 70),
}

local function buildCloud(pos: Vector3): (Model, BasePart)
	local m = Instance.new("Model")
	m.Name = "FartCloud"

	local anchor = Instance.new("Part")
	anchor.Name = "Anchor"
	anchor.Size = Vector3.new(1, 1, 1)
	anchor.Transparency = 1
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.CFrame = CFrame.new(pos)
	anchor.Parent = m

	local att = Instance.new("Attachment")
	att.Parent = anchor

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
	pe.Color = ColorSequence.new(CONFIG.Gas, Color3.fromRGB(170, 230, 110))
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.35),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(1.2, 2.4)
	pe.Rate = 30
	pe.Size = NumberSequence.new(7, 13)
	pe.Speed = NumberRange.new(1, 3)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.Acceleration = Vector3.new(0, 2, 0)
	pe.Parent = att

	m.PrimaryPart = anchor
	return m, anchor
end

return {
	Id = "FartCloud",
	Name = "Crop Duster",
	Icon = "💨",
	Description = "Let one rip. The stink cloud behind you makes drivers gag.",
	Cooldown = 7.0,
	Shape = "trap", -- force-cast drops the cloud behind the chosen victim (owner = victim)
	Config = CONFIG,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local cf = Traps.placementBehind(body, CONFIG.BehindStuds, 0, kart, "FartCloud")
		local container, anchor = buildCloud(cf.Position)
		container.Parent = MatchScene.propsFolderForOwner(ownerId)

		VFX.burstSphere(cf.Position, CONFIG.Gas, 2, CONFIG.TriggerRadius * 1.6, 0.6)

		local scope = Scope.new()
		Traps.bindLifecycle(scope, container)
		Traps.watchPoint(scope, ownerId, container, function()
			return anchor.Position
		end, CONFIG.TriggerRadius, {
			-- NOT destroyOnHit: cloud lingers so several karts can each gag.
			onHit = function(victim: Model, _hitPos: Vector3)
				Effects.slow(victim, CONFIG.SlowFactor, CONFIG.SlowSeconds)
				Effects.tumble(victim, CONFIG.WobbleRate, CONFIG.WobbleSeconds)
				VFX.kartFlash(victim, CONFIG.Gas, 1.0)
				local vbody = Karts.getBody(victim)
				if vbody then
					local att = Instance.new("Attachment")
					att.Parent = vbody
					local puff = Instance.new("ParticleEmitter")
					puff.Texture = "rbxasset://textures/particles/smoke_main.dds"
					puff.Color = ColorSequence.new(CONFIG.Gas)
					puff.Lifetime = NumberRange.new(0.4, 0.9)
					puff.Rate = 0
					puff.Size = NumberSequence.new(1.5, 4)
					puff.Speed = NumberRange.new(2, 5)
					puff.SpreadAngle = Vector2.new(120, 120)
					puff.Parent = att
					puff:Emit(16)
					Debris:AddItem(att, 1.2)
				end
			end,
		})
		Traps.lifetime(container, CONFIG.CloudLifetime)
	end,
	-- Bots only: a human is caught by their own client's watchPoint above.
	OnServerActivated = function(ownerId: number)
		local kart = Karts.findByOwner(ownerId)
		local at = Traps.poseBehind(kart, CONFIG.BehindStuds, 0, "FartCloud")
		if not (kart and at) then return end
		Traps.watchBots(ownerId, Karts.layer(kart), CONFIG.CloudLifetime, {
			test = Traps.pointTest(at.Position, CONFIG.TriggerRadius),
			onHit = function(victim: Model)
				Effects.slow(victim, CONFIG.SlowFactor, CONFIG.SlowSeconds)
				Effects.tumble(victim, CONFIG.WobbleRate, CONFIG.WobbleSeconds)
			end,
		})
	end,
}
