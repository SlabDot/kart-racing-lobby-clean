--!strict
local Debris = game:GetService("Debris")

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

local BOOST_MAGNITUDE = 30
local BOOST_DURATION = 1.5
local FLAME_COLOR = Color3.fromRGB(255, 140, 30)
local FLAME_CORE = Color3.fromRGB(255, 220, 80)

local TOKEN_ATTR = "NitroBoost_Token"

local function nextToken(inst: Instance): number
	local cur = inst:GetAttribute(TOKEN_ATTR)
	local n = (if typeof(cur) == "number" then cur else 0) + 1
	inst:SetAttribute(TOKEN_ATTR, n)
	return n
end

local function tokenStillCurrent(inst: Instance, token: number): boolean
	return inst:GetAttribute(TOKEN_ATTR) == token
end

local function buildProceduralTrail(body: BasePart, isSelf: boolean): Instance
	local att = Instance.new("Attachment")
	att.Name = "NitroBoostTrail"
	-- Why: anchor flames at the rear of the body, slightly below center.
	att.Position = Vector3.new(0, -0.4, 2.0)
	att.Parent = body

	local flame = Instance.new("ParticleEmitter")
	flame.Texture = "rbxasset://textures/particles/fire_main.dds"
	flame.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, FLAME_CORE),
		ColorSequenceKeypoint.new(0.5, FLAME_COLOR),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(120, 30, 0)),
	})
	flame.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.1),
		NumberSequenceKeypoint.new(1, 1),
	})
	flame.Lifetime = NumberRange.new(0.35, 0.6)
	flame.Rate = if isSelf then 160 else 110
	flame.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1.6),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	flame.Speed = NumberRange.new(8, 14)
	flame.SpreadAngle = Vector2.new(12, 12)
	flame.LightEmission = 0.8
	flame.LightInfluence = 0
	flame.Acceleration = Vector3.new(0, 6, 0)
	flame.Parent = att

	local sparks = Instance.new("ParticleEmitter")
	sparks.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	sparks.Color = ColorSequence.new(FLAME_CORE)
	sparks.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	sparks.Lifetime = NumberRange.new(0.3, 0.7)
	sparks.Rate = if isSelf then 60 else 30
	sparks.Size = NumberSequence.new(0.35, 0.05)
	sparks.Speed = NumberRange.new(4, 10)
	sparks.SpreadAngle = Vector2.new(25, 25)
	sparks.LightEmission = 1
	sparks.Parent = att

	return att
end

return {
	Id = "NitroBoost",
	Name = "Nitro Boost",
	Icon = "🚀",
	Description = "Instant acceleration + top speed for a few seconds.",
	Cooldown = 5.0,
	Apply = function(state: Types.KartState)
		-- Reuse the existing panel-boost channel; max-rule so it
		-- stacks fairly with road boost panels.
		if BOOST_MAGNITUDE > state.boostMagnitude then state.boostMagnitude = BOOST_MAGNITUDE end
		if BOOST_DURATION > state.boostTimer then state.boostTimer = BOOST_DURATION end
	end,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart then return end
		local body = Karts.getBody(kart)
		if not body then return end

		local isSelf = Karts.isLocalActivator(ownerId)
		-- Skin overlay: Spawn stamps `Skin_NitroBoost` on the kart Model
		-- from the player's profile. Each Assets call below tries the
		-- skin's overlay slot first, then falls back to the default,
		-- then to procedural — so a skin only has to author the slots
		-- it cares about.
		local skin = Karts.getSkin(kart, "NitroBoost")

		-- Ignition burst: brief but punchy so the activator sees the moment.
		if not Assets.spawnVFX("NitroBoost", "Burst", workspace, body.CFrame, 1.0, skin) then
			VFX.burstSphere(body.Position, FLAME_COLOR, 2, 12, 0.45)
			VFX.burstRing(body.Position, FLAME_CORE, 1, 10, 0.5)
		end
		Assets.playSound("NitroBoost", "Ignite", body, if isSelf then 0.9 else 0.6, skin)

		local token = nextToken(kart)

		-- Sustained flame trail: asset clone if authored, else procedural emitters.
		local trailHolder: Instance? = nil
		local clone = Assets.get("NitroBoost", "VFX/FlameTrail", skin)
		if clone then
			if clone:IsA("Attachment") then
				clone.Parent = body
			elseif clone:IsA("BasePart") then
				clone.Anchored = false
				clone.CanCollide = false
				clone.CanQuery = false
				clone.CanTouch = false
				clone.Massless = true
				clone.CFrame = body.CFrame
				local weld = Instance.new("WeldConstraint")
				weld.Part0 = body
				weld.Part1 = clone
				weld.Parent = clone
				clone.Parent = workspace
			else
				clone.Parent = body
			end
			trailHolder = clone
		else
			trailHolder = buildProceduralTrail(body, isSelf)
		end

		task.delay(BOOST_DURATION, function()
			if trailHolder and trailHolder.Parent then
				-- Stop emission first so existing flame particles burn out
				-- naturally instead of cutting mid-air.
				for _, d in trailHolder:GetDescendants() do
					if d:IsA("ParticleEmitter") then d.Enabled = false end
				end
				if trailHolder:IsA("ParticleEmitter") then trailHolder.Enabled = false end
				Debris:AddItem(trailHolder, 1)
			end
			if kart.Parent and tokenStillCurrent(kart, token) then
				if body.Parent then
					Assets.playSound("NitroBoost", "Fizzle", body, 0.4, skin)
				end
			end
		end)
	end,
}
