--!strict

local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local Karts = require(script.Parent.Parent.Util:WaitForChild("Karts"))
local VFX = require(script.Parent.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Parent.Util:WaitForChild("Effects"))

local CONFIG = {
	Range = 30,
	StunSeconds = 1.4,
	SlowFactor = 0.35,
	SlowSeconds = 1.8,
	DropHeight = 42,
	AnvilColor = Color3.fromRGB(40, 42, 50),
	DustColor = Color3.fromRGB(200, 195, 185),
}

local function dropAnvilAt(landing: Vector3)
	local anvil = Instance.new("Part")
	anvil.Name = "Anvil"
	anvil.Size = Vector3.new(4, 3.5, 5)
	anvil.Material = Enum.Material.Metal
	anvil.Color = CONFIG.AnvilColor
	anvil.Anchored = true
	anvil.CanCollide = false
	anvil.CanQuery = false
	anvil.CanTouch = false
	anvil.CFrame = CFrame.new(landing + Vector3.new(0, CONFIG.DropHeight, 0))
	anvil.Parent = MatchScene.localVfxParent()

	TweenService:Create(anvil, TweenInfo.new(0.28, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
		CFrame = CFrame.new(landing),
	}):Play()
	task.delay(0.28, function()
		if not anvil.Parent then return end
		VFX.burstRing(landing, CONFIG.DustColor, 1, 10, 0.45)
		VFX.burstSphere(landing, CONFIG.AnvilColor, 2, 6, 0.3)
		VFX.playSound(anvil, "rbxassetid://138186576", 0.9)
		TweenService:Create(anvil, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Transparency = 1,
		}):Play()
		Debris:AddItem(anvil, 0.6)
	end)
	Debris:AddItem(anvil, 1.2)
end

return {
	Id = "AnvilDrop",
	Name = "Anvil Drop",
	Icon = "🔨",
	Description = "An ACME anvil falls out of the sky and flattens the nearest kart.",
	Cooldown = 8.0,
	Shape = "nearest",
	Config = CONFIG,

	CanActivate = function(ownerId: number): (boolean, string?)
		local kart = Karts.findByOwner(ownerId)
		if not kart then return false, "no-kart" end
		if not Karts.findNearestOpponent(kart, ownerId, CONFIG.Range) then return false, "no-target" end
		return true
	end,

	OnServerActivated = function(ownerId: number, ctx: Karts.ForceCtx?)
		for _, v in Karts.resolveOffensive(ownerId, ctx, "nearest", CONFIG.Range) do
			Effects.stun(v.kart, CONFIG.StunSeconds)
			Effects.slow(v.kart, CONFIG.SlowFactor, CONFIG.SlowSeconds)
		end
	end,

	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?, ctx: Karts.ForceCtx?)
		for _, v in Karts.resolveOffensive(ownerId, ctx, "nearest", CONFIG.Range) do
			dropAnvilAt(v.body.Position + Vector3.new(0, 1.5, 0))
		end
	end,
}
