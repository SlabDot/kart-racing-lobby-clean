--!strict

local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local Karts = require(script.Parent.Parent.Util:WaitForChild("Karts"))
local VFX = require(script.Parent.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Parent.Util:WaitForChild("Effects"))

local CONFIG = {
	Range = 32,
	OutSpeed = 120,
	UpSpeed = 40,
	SpinRate = math.rad(540),
	SpinSeconds = 1.0,
	GloveColor = Color3.fromRGB(220, 60, 70),
}

local function flatDir(from: Vector3, to: Vector3): Vector3
	local d = Vector3.new(to.X - from.X, 0, to.Z - from.Z)
	return if d.Magnitude > 1e-3 then d.Unit else Vector3.new(0, 0, 1)
end

return {
	Id = "BoxingGlove",
	Name = "Punch It",
	Icon = "🥊",
	Description = "A spring-loaded boxing glove decks the nearest kart and sends them flying.",
	Cooldown = 8.0,
	Shape = "nearest",
	Config = CONFIG,

	CanActivate = function(ownerId: number): (boolean, string?)
		local kart = Karts.findByOwner(ownerId)
		if not kart then return false, "no-kart" end
		local target = Karts.findNearestOpponent(kart, ownerId, CONFIG.Range)
		if not target then return false, "no-target" end
		return true
	end,

	OnServerActivated = function(ownerId: number, ctx: Karts.ForceCtx?)
		local casterPos = Karts.getPos(Karts.findByOwner(ownerId))
		for _, v in Karts.resolveOffensive(ownerId, ctx, "nearest", CONFIG.Range) do
			local dir = if casterPos then flatDir(casterPos, v.pos) else Vector3.new(0, 0, 1)
			Effects.fling(v.kart, dir, CONFIG.OutSpeed, CONFIG.UpSpeed)
			Effects.tumble(v.kart, CONFIG.SpinRate, CONFIG.SpinSeconds)
		end
	end,

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?, ctx: Karts.ForceCtx?)
		local kart = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart then return end
		local cf = Karts.getCFrame(kart)
		if not cf then return end

		-- Kart forward is -RightVector, NOT LookVector.
		local victims = Karts.resolveOffensive(ownerId, ctx, "nearest", CONFIG.Range)
		local aimPos = if victims[1] then victims[1].pos else (cf.Position - cf.RightVector * 12)
		local dir = flatDir(cf.Position, aimPos)
		local startPos = cf.Position + dir * 3 + Vector3.new(0, 1, 0)
		local reach = math.min(CONFIG.Range, (Vector3.new(aimPos.X, startPos.Y, aimPos.Z) - startPos).Magnitude)

		local glove = Instance.new("Part")
		glove.Name = "BoxingGlove"
		glove.Shape = Enum.PartType.Ball
		glove.Size = Vector3.new(3.5, 3.5, 3.5)
		glove.Color = CONFIG.GloveColor
		glove.Material = Enum.Material.SmoothPlastic
		glove.Anchored = true
		glove.CanCollide = false
		glove.CanQuery = false
		glove.CanTouch = false
		glove.CFrame = CFrame.new(startPos)
		glove.Parent = MatchScene.localVfxParent()

		local apex = startPos + dir * reach
		TweenService:Create(glove, TweenInfo.new(0.12, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			CFrame = CFrame.new(apex),
		}):Play()
		task.delay(0.16, function()
			if not glove.Parent then return end
			VFX.burstSphere(glove.Position, CONFIG.GloveColor, 2, 9, 0.35)
			VFX.playSound(glove, "rbxassetid://138186576", 0.6)
			TweenService:Create(glove, TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
				CFrame = CFrame.new(startPos),
				Transparency = 1,
			}):Play()
		end)
		Debris:AddItem(glove, 0.5)
	end,
}
