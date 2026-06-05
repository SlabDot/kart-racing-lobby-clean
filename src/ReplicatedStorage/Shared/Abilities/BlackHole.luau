--!strict
--@title: Abilities.BlackHole
--[[
	Suction + fling stay in OnServerActivated, not effect steps: the pull targets an
	OFFSET throat (12 behind + 2 up), not the caster body, and Phase 2 flings ONLY the
	survivors still within LaunchRadius at the deadline — a deferred, position-gated pass
	with no step equivalent. The disc rig spins around that fixed throat (targets no one),
	so it stays a hand-written closure too.
]]

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local ABILITY_ID = "BlackHole"
local CONFIG = {
	SuctionDuration = 4.0,
	CollapseDuration = 0.5,
	CollapseFadeTime = 0.3,
	LaunchRadius = 34,
	LaunchOutSpeed = 65,
	LaunchUpSpeed = 58,
	HoleBehindStuds = 12,
	HoleLiftStuds = 2,
	CoreColor = Color3.fromRGB(40, 20, 80),
	DiscColor = Color3.fromRGB(170, 70, 230),
	FallbackHumId = "rbxassetid://9046447293",
	FallbackHumVolume = 0.6,
}
local CORE_COLOR = CONFIG.CoreColor
local DISC_COLOR = CONFIG.DiscColor

-- Shared throat placement: offset behind + above the kart body.
local function holePosition(body: BasePart): Vector3
	return body.Position - body.CFrame.LookVector * CONFIG.HoleBehindStuds + Vector3.new(0, CONFIG.HoleLiftStuds, 0)
end

local function buildProceduralVortex(scope: any, holePos: Vector3, fadeParts: { BasePart }): BasePart
	local holder = Instance.new("Part")
	holder.Name = "BlackHoleVortexHolder"
	holder.Size = Vector3.new(0.1, 0.1, 0.1)
	holder.Transparency = 1
	holder.Anchored = true
	holder.CanCollide = false
	holder.CanQuery = false
	holder.CanTouch = false
	holder.Massless = true
	holder.CFrame = CFrame.new(holePos)
	holder.Parent = workspace
	scope:Add(holder)

	local discs: { { part: BasePart, rate: number } } = {}
	local sizes = { 6, 11, 16 }
	local transparencies = { 0.1, 0.4, 0.7 }
	local rates = { 8, -5, 12 }
	for i = 1, 3 do
		local d = Instance.new("Part")
		d.Shape = Enum.PartType.Cylinder
		d.Material = Enum.Material.Neon
		d.Color = if i == 1 then CORE_COLOR else DISC_COLOR
		d.Transparency = transparencies[i]
		d.Size = Vector3.new(0.6, sizes[i] * 2, sizes[i] * 2)
		d.Anchored = true
		d.CanCollide = false
		d.CanQuery = false
		d.CanTouch = false
		d.Massless = true
		d.CFrame = CFrame.new(holePos) * CFrame.Angles(0, 0, math.rad(90))
		d.Parent = workspace
		scope:Add(d)
		table.insert(discs, { part = d, rate = rates[i] })
		table.insert(fadeParts, d)
	end

	local att = Instance.new("Attachment")
	att.Parent = holder
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new(DISC_COLOR)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1.4),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	pe.Lifetime = NumberRange.new(0.6, 1.0)
	pe.Rate = 80
	pe.Speed = NumberRange.new(0, 0)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.LightEmission = 0.6
	pe.Drag = 5
	pe.EmissionDirection = Enum.NormalId.Top
	pe.Parent = att

	local spin = 0
	scope:Connect(RunService.Heartbeat, function(dt: number)
		if not holder.Parent then return end
		spin += dt
		for _, layer in discs do
			if layer.part.Parent then
				layer.part.CFrame = CFrame.new(holePos)
					* CFrame.Angles(0, spin * layer.rate, 0)
					* CFrame.Angles(0, 0, math.rad(90))
			end
		end
	end)
	return holder
end

return Runtime.compile({
	Id = "BlackHole",
	Name = "Black Hole",
	Icon = "🕳️",
	Description = "Drops a singularity behind you that sucks in racers, then flings them.",
	Cooldown = 18.0,
	Shape = "self",

	Steps = {
		{ prim = "vfx", on = "client", kind = "ring", at = "caster", color = DISC_COLOR, from = 1, to = 16, time = 0.5 },
	},

	-- Offset throat + Phase-1 suction + deferred Phase-2 radius-gated fling.
	OnServerActivated = function(ownerId: number)
		local activator = Karts.findByOwner(ownerId)
		local body = Karts.getBody(activator)
		if not body then return end
		local holePos = holePosition(body)

		for _, opp in Karts.opponents(ownerId) do
			Effects.singularity(opp.kart, holePos, CONFIG.SuctionDuration)
		end

		task.delay(CONFIG.SuctionDuration, function()
			for _, opp in Karts.opponents(ownerId) do
				if not opp.body.Parent then continue end
				Effects.clear(opp.kart, "Vortex")
				local away = opp.body.Position - holePos
				local flat = Vector3.new(away.X, 0, away.Z)
				if flat.Magnitude > CONFIG.LaunchRadius then continue end
				local dir = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(1, 0, 0)
				Effects.fling(opp.kart, dir, CONFIG.LaunchOutSpeed, CONFIG.LaunchUpSpeed)
			end
		end)
	end,

	-- Disc rig + spin + hum + collapse implode.
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local activator = kartModel or Karts.findByOwner(ownerId)
		local body = Karts.getBody(activator)
		if not body then return end

		local skinId = Karts.getSkin(activator, ABILITY_ID)
		local scope = Scope.new()
		local fadeParts: { BasePart } = {}
		local holePos = holePosition(body)

		local assetVortex = Assets.get(ABILITY_ID, "Models/Vortex", skinId)
		local vortexAnchor: BasePart? = nil
		if assetVortex then
			if assetVortex:IsA("Model") then
				if assetVortex.PrimaryPart then assetVortex:PivotTo(CFrame.new(holePos)) end
				assetVortex.Parent = workspace
				scope:Add(assetVortex)
			elseif assetVortex:IsA("BasePart") then
				assetVortex.Anchored = true
				assetVortex.CanCollide = false
				assetVortex.CanQuery = false
				assetVortex.CanTouch = false
				assetVortex.CFrame = CFrame.new(holePos)
				assetVortex.Parent = workspace
				scope:Add(assetVortex)
				vortexAnchor = assetVortex
				table.insert(fadeParts, assetVortex)
			else
				assetVortex.Parent = workspace
				scope:Add(assetVortex)
			end
		else
			vortexAnchor = buildProceduralVortex(scope, holePos, fadeParts)
		end

		local humAnchor = vortexAnchor or (function()
			local a = Instance.new("Part")
			a.Size = Vector3.new(0.1, 0.1, 0.1)
			a.Transparency = 1
			a.Anchored = true
			a.CanCollide = false
			a.CanQuery = false
			a.CanTouch = false
			a.CFrame = CFrame.new(holePos)
			a.Parent = workspace
			scope:Add(a)
			return a
		end)()
		if not Assets.playSound(ABILITY_ID, "Hum", humAnchor, 0.8, skinId) then
			local hum = Instance.new("Sound")
			hum.SoundId = CONFIG.FallbackHumId
			hum.Volume = CONFIG.FallbackHumVolume
			hum.Looped = true
			hum.RollOffMaxDistance = 80
			hum.Parent = humAnchor
			hum:Play()
			scope:Add(hum)
		end

		task.delay(CONFIG.SuctionDuration, function()
			local implodeTween = TweenInfo.new(CONFIG.CollapseFadeTime, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
			for _, part in fadeParts do
				if part.Parent then
					TweenService:Create(part, implodeTween, {
						Size = Vector3.new(0.1, 0.1, 0.1),
						Transparency = 1,
					}):Play()
				end
			end
			scope:CleanAfter(CONFIG.CollapseDuration)
		end)
	end,
})
