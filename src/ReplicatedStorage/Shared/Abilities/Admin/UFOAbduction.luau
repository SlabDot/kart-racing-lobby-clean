--!strict
--[[
	UFOAbduction ("Abduction") — a little green tractor beam locks onto the
	nearest kart and yanks it WAY up into the sky, where it spins helplessly
	before plummeting back down. Beam me up.

	* OnServerActivated: nearest opponent → Effects.fling straight up (huge up,
	  tiny out) + a tumble so they twirl in the beam.
	* OnActivated: a hovering saucer + a translucent green beam from it down to
	  the victim, on every client.
]]

local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local Karts = require(script.Parent.Parent.Util:WaitForChild("Karts"))
local VFX = require(script.Parent.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Parent.Util:WaitForChild("Effects"))

local CONFIG = {
	Range = 36,
	UpSpeed = 140, -- straight to orbit
	OutSpeed = 6, -- barely any sideways — the gag is the vertical yank
	SpinRate = math.rad(480),
	SpinSeconds = 1.6,
	BeamColor = Color3.fromRGB(120, 255, 150),
	SaucerColor = Color3.fromRGB(190, 200, 210),
	SaucerHeight = 40,
}

local function flatDir(from: Vector3, to: Vector3): Vector3
	local d = Vector3.new(to.X - from.X, 0, to.Z - from.Z)
	return if d.Magnitude > 1e-3 then d.Unit else Vector3.new(0, 0, 1)
end

local function drawAbduction(groundPos: Vector3)
	-- Saucer hovering above the victim.
	local saucer = Instance.new("Part")
		saucer.Name = "Saucer"
		saucer.Shape = Enum.PartType.Cylinder
		saucer.Size = Vector3.new(1.5, 12, 12)
		saucer.Material = Enum.Material.Metal
		saucer.Color = CONFIG.SaucerColor
		saucer.Anchored = true
		saucer.CanCollide = false
		saucer.CanQuery = false
		saucer.CanTouch = false
		-- Cylinder long axis is local X; rotate so the disc lies flat.
		saucer.CFrame = CFrame.new(groundPos + Vector3.new(0, CONFIG.SaucerHeight, 0)) * CFrame.Angles(0, 0, math.rad(90))
		saucer.Parent = workspace

		-- Green tractor beam from the saucer down to the victim.
		local beam = Instance.new("Part")
		beam.Name = "Beam"
		beam.Shape = Enum.PartType.Cylinder
		beam.Size = Vector3.new(CONFIG.SaucerHeight, 7, 7)
		beam.Material = Enum.Material.Neon
		beam.Color = CONFIG.BeamColor
		beam.Transparency = 0.55
		beam.Anchored = true
		beam.CanCollide = false
		beam.CanQuery = false
		beam.CanTouch = false
		beam.CFrame = CFrame.new(groundPos + Vector3.new(0, CONFIG.SaucerHeight / 2, 0)) * CFrame.Angles(0, 0, math.rad(90))
		beam.Parent = workspace

		VFX.burstRing(groundPos, CONFIG.BeamColor, 1, 8, 0.4)

		TweenService:Create(beam, TweenInfo.new(0.7, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Transparency = 1,
			Size = Vector3.new(CONFIG.SaucerHeight, 1, 1),
		}):Play()
		TweenService:Create(saucer, TweenInfo.new(0.8, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Transparency = 1,
		}):Play()
		Debris:AddItem(beam, 0.8)
		Debris:AddItem(saucer, 0.9)
end

return {
	Id = "UFOAbduction",
	Name = "Abduction",
	Icon = "🛸",
	Description = "A tractor beam yanks the nearest kart straight up into the sky. Beam me up!",
	Cooldown = 9.0,
	Shape = "nearest",
	Config = CONFIG,

	CanActivate = function(ownerId: number): (boolean, string?)
		local kart = Karts.findByOwner(ownerId)
		if not kart then return false, "no-kart" end
		if not Karts.findNearestOpponent(kart, ownerId, CONFIG.Range) then return false, "no-target" end
		return true
	end,

	OnServerActivated = function(ownerId: number, ctx: Karts.ForceCtx?)
		local body = Karts.getBody(Karts.findByOwner(ownerId)) -- caster body, for beam direction
		for _, v in Karts.resolveOffensive(ownerId, ctx, "nearest", CONFIG.Range) do
			local dir = if body then flatDir(body.Position, v.body.Position) else Vector3.new(0, 0, 1)
			Effects.fling(v.kart, dir, CONFIG.OutSpeed, CONFIG.UpSpeed)
			Effects.tumble(v.kart, CONFIG.SpinRate, CONFIG.SpinSeconds)
		end
	end,

	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?, ctx: Karts.ForceCtx?)
		for _, v in Karts.resolveOffensive(ownerId, ctx, "nearest", CONFIG.Range) do
			drawAbduction(v.body.Position)
		end
	end,
}
