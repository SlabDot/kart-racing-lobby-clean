--!strict

local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local Karts = require(script.Parent.Parent.Util:WaitForChild("Karts"))
local VFX = require(script.Parent.Parent.Util:WaitForChild("VFX"))
local Scope = require(script.Parent.Parent.Util:WaitForChild("Scope"))
local Traps = require(script.Parent.Parent.Util:WaitForChild("Traps"))
local Effects = require(script.Parent.Parent.Util:WaitForChild("Effects"))

local CONFIG = {
	BehindStuds = 5,
	TriggerRadius = 5,
	Lifetime = 60,
	SpinRate = math.rad(900),
	SpinSeconds = 0.9,
	SlowFactor = 0.5,
	SlowSeconds = 1.0,
	BrakesSeconds = 1.2,
	Peel = Color3.fromRGB(245, 220, 60),
}

local function buildBanana(cf: CFrame): (Model, BasePart)
	local m = Instance.new("Model")
	m.Name = "Banana"
	local peel = Instance.new("Part")
	peel.Name = "Peel"
	peel.Shape = Enum.PartType.Ball
	peel.Size = Vector3.new(3.2, 1.4, 1.6)
	peel.Color = CONFIG.Peel
	peel.Material = Enum.Material.SmoothPlastic
	peel.Anchored = true
	peel.CanCollide = false
	peel.CanQuery = false
	peel.CanTouch = false
	peel.CFrame = cf * CFrame.Angles(0, 0, math.rad(18))
	peel.Parent = m
	m.PrimaryPart = peel
	return m, peel
end

return {
	Id = "BananaPeel",
	Name = "Banana Peel",
	Icon = "🍌",
	Description = "Drop a banana peel. The first kart to hit it spins out.",
	Cooldown = 5.0,
	Shape = "trap",
	Config = CONFIG,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local cf = Traps.placementBehind(body, CONFIG.BehindStuds, 1.5, kart, "BananaPeel")
		local container, peel = buildBanana(cf)
		container.Parent = MatchScene.propsFolderForOwner(ownerId)
		Traps.scrubCollidable(container)

		local scope = Scope.new()
		Traps.bindLifecycle(scope, container)
		Traps.watchPoint(scope, ownerId, container, function()
			return peel.Position
		end, CONFIG.TriggerRadius, {
			destroyOnHit = true,
			onHit = function(victim: Model, hitPos: Vector3)
				Effects.tumble(victim, CONFIG.SpinRate, CONFIG.SpinSeconds)
				Effects.brakesCut(victim, CONFIG.BrakesSeconds)
				Effects.slow(victim, CONFIG.SlowFactor, CONFIG.SlowSeconds)
				VFX.burstRing(hitPos, CONFIG.Peel, 1, 7, 0.4)
				local vbody = Karts.getBody(victim)
				if vbody then VFX.playSound(vbody, "rbxassetid://9114471324", 0.7) end
			end,
		})
		Traps.lifetime(container, CONFIG.Lifetime)
	end,
	-- Bots only: a human is caught by their own client's watchPoint above.
	OnServerActivated = function(ownerId: number)
		local kart = Karts.findByOwner(ownerId)
		local at = Traps.poseBehind(kart, CONFIG.BehindStuds, 1.5, "BananaPeel")
		if not (kart and at) then return end
		Traps.watchBots(ownerId, Karts.layer(kart), CONFIG.Lifetime, {
			destroyOnHit = true,
			test = Traps.pointTest(at.Position, CONFIG.TriggerRadius),
			onHit = function(victim: Model)
				Effects.tumble(victim, CONFIG.SpinRate, CONFIG.SpinSeconds)
				Effects.brakesCut(victim, CONFIG.BrakesSeconds)
				Effects.slow(victim, CONFIG.SlowFactor, CONFIG.SlowSeconds)
			end,
		})
	end,
}
