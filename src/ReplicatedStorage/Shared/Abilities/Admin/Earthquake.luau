--!strict
--[[
	Earthquake ("Ground Pound") — slam the ground and POP every nearby kart
	straight up into the air like popcorn. Where Shockwave shoves outward, this
	launches UP, so the whole pack goes airborne and rains back down. Chaos.

	Authoritative launch server-side (Effects.fling, up-heavy); each client draws
	the crack rings + flying rubble so the boom reads for everyone.
]]

local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local Karts = require(script.Parent.Parent.Util:WaitForChild("Karts"))
local VFX = require(script.Parent.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Parent.Util:WaitForChild("Effects"))

-- Chunks of rubble that leap up + outward from the slam point and tumble back
-- down, fading as they go. Pure cosmetic juice so the pound has weight.
local function spewRubble(origin: Vector3, color: Color3, count: number)
	for i = 1, count do
		local angle = (i / count) * math.pi * 2 + math.random() * 0.6
		local dir = Vector3.new(math.cos(angle), 0, math.sin(angle))
		local rock = Instance.new("Part")
		rock.Size = Vector3.new(1, 1, 1) * (0.8 + math.random() * 1.2)
		rock.Material = Enum.Material.Slate
		rock.Color = color
		rock.Anchored = true
		rock.CanCollide = false
		rock.CanQuery = false
		rock.CanTouch = false
		rock.CFrame = CFrame.new(origin + Vector3.new(0, 1, 0))
		rock.Parent = workspace
		local target = origin + dir * (10 + math.random() * 16) + Vector3.new(0, 6 + math.random() * 8, 0)
		TweenService:Create(rock, TweenInfo.new(0.6, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			CFrame = CFrame.new(target) * CFrame.Angles(math.random() * 6, math.random() * 6, math.random() * 6),
			Size = Vector3.new(0.1, 0.1, 0.1),
			Transparency = 1,
		}):Play()
		Debris:AddItem(rock, 0.75)
	end
end

local CONFIG = {
	Radius = 26,
	UpSpeed = 95, -- big vertical pop
	OutSpeed = 22, -- only a light outward scatter; the gag is the HEIGHT
	SpinRate = math.rad(300),
	SpinSeconds = 1.2,
	RingColor = Color3.fromRGB(180, 130, 70),
	CrackColor = Color3.fromRGB(90, 60, 35),
}

return {
	Id = "Earthquake",
	Name = "Ground Pound",
	Icon = "🌋",
	Description = "Slam the ground — every kart nearby gets launched straight up into the air.",
	Cooldown = 10.0,
	Shape = "aoe",
	Config = CONFIG,

	OnServerActivated = function(ownerId: number, ctx: Karts.ForceCtx?)
		local origin = Karts.resolveOrigin(ownerId, ctx)
		if not origin then return end
		for _, opp in Karts.resolveOffensive(ownerId, ctx, "aoe", CONFIG.Radius) do
			local flat = Vector3.new(opp.body.Position.X - origin.X, 0, opp.body.Position.Z - origin.Z)
			local dir = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(1, 0, 0)
			Effects.fling(opp.kart, dir, CONFIG.OutSpeed, CONFIG.UpSpeed)
			Effects.tumble(opp.kart, CONFIG.SpinRate, CONFIG.SpinSeconds)
		end
	end,

	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?, ctx: Karts.ForceCtx?)
		local origin = Karts.resolveOrigin(ownerId, ctx)
		if not origin then return end

		-- Stacked expanding rings = a thumping ground crack.
		VFX.burstRing(origin, CONFIG.CrackColor, 1, CONFIG.Radius, 0.5)
		task.delay(0.06, function()
			VFX.burstRing(origin, CONFIG.RingColor, 1, CONFIG.Radius * 0.8, 0.45)
		end)
		VFX.burstSphere(origin, CONFIG.RingColor, 3, 10, 0.4)
		spewRubble(origin, CONFIG.CrackColor, 16)
		local epicentreId = if ctx and ctx.forcedVictimId then ctx.forcedVictimId else ownerId
		local sbody = Karts.getBody(Karts.findByOwner(epicentreId))
		if sbody then VFX.playSound(sbody, "rbxassetid://138186576", 1.0) end
	end,
}
