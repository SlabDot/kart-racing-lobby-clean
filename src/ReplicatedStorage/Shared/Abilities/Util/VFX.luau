--!strict
--@title: Abilities.Util.VFX
--[[
	One-shot visual / audio primitives shared across abilities.

	  burstSphere     — expanding neon sphere; explosions, impact flashes.
	  burstRing       — flat horizontal disc that expands outward; shockwaves.
	  kartFlash       — briefly tint every BasePart in a model toward `color`.
	  playSound       — one-shot sound parented to `parent`, auto-cleaned.
	  knockbackTween  — visual knockback kick on a kart Body (CFrame nudge
	                    out + up, then back). Doesn't fight the integrator
	                    on the activator's own kart — call only on
	                    non-activator karts or accept the brief override.

	All of these auto-clean via Debris. No instance leaks.
]]

local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local VFX = {}

function VFX.burstSphere(pos: Vector3, color: Color3, fromSize: number, toSize: number, duration: number): BasePart
	local part = Instance.new("Part")
	part.Shape = Enum.PartType.Ball
	part.Size = Vector3.new(fromSize, fromSize, fromSize)
	part.Material = Enum.Material.Neon
	part.Color = color
	part.CFrame = CFrame.new(pos)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Parent = workspace
	TweenService:Create(part, TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(toSize, toSize, toSize),
		Transparency = 1,
	}):Play()
	Debris:AddItem(part, duration + 0.1)
	return part
end

-- Flat horizontal ring centered at `pos`. fromRadius/toRadius are
-- horizontal radii; height stays at 0.3 studs.
function VFX.burstRing(pos: Vector3, color: Color3, fromRadius: number, toRadius: number, duration: number): BasePart
	local part = Instance.new("Part")
	part.Shape = Enum.PartType.Cylinder
	part.Material = Enum.Material.Neon
	part.Color = color
	-- Roblox cylinder long axis is local X. Rotate so the long axis
	-- aligns with world Y (the cylinder lies flat).
	part.CFrame = CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90))
	part.Size = Vector3.new(0.3, fromRadius * 2, fromRadius * 2)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Parent = workspace
	TweenService:Create(part, TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(0.3, toRadius * 2, toRadius * 2),
		Transparency = 1,
	}):Play()
	Debris:AddItem(part, duration + 0.1)
	return part
end

function VFX.kartFlash(model: Model, color: Color3, duration: number)
	local originals: { [BasePart]: Color3 } = {}
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			originals[d] = d.Color
			d.Color = color
		end
	end
	task.delay(duration, function()
		for p, orig in originals do
			if p.Parent then p.Color = orig end
		end
	end)
end

function VFX.playSound(parent: Instance, soundId: string, volume: number)
	local s = Instance.new("Sound")
	s.SoundId = soundId
	s.Volume = volume
	s.Parent = parent
	s:Play()
	Debris:AddItem(s, 5)
end

-- Visual knockback kick: temporarily anchors the body, tweens it `out`
-- studs in `direction` plus `up` studs upward over `outDuration`, then
-- returns to origin over `returnDuration`, restoring the original
-- Anchored flag. Use on non-activator karts (calling on the local kart
-- fights the integrator).
function VFX.knockbackTween(body: BasePart, direction: Vector3, out: number, up: number, outDuration: number, returnDuration: number)
	local origCF = body.CFrame
	local origAnchored = body.Anchored
	body.Anchored = true
	local apex = origCF + direction.Unit * out + Vector3.new(0, up, 0)
	local outT = TweenInfo.new(outDuration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	local backT = TweenInfo.new(returnDuration, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
	local tweenOut = TweenService:Create(body, outT, { CFrame = apex })
	tweenOut:Play()
	task.delay(outDuration, function()
		if not body.Parent then return end
		local tweenBack = TweenService:Create(body, backT, { CFrame = origCF })
		tweenBack:Play()
		task.delay(returnDuration, function()
			if body.Parent then body.Anchored = origAnchored end
		end)
	end)
end

return VFX
