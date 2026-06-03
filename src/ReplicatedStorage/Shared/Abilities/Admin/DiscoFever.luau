--!strict
--[[
	DiscoFever ("Dance Party") — drop a disco ball over your head and force every
	kart nearby to boogie: a goofy dizzy wobble + a speed sap so they can't drive
	straight, while the floor strobes in disco colours. Nobody escapes the dance.

	Slow + wobble are deliberately MILD (momentum-preserving, never a freeze —
	game-feel rule); the comedy is the synchronized flailing, not a stun.
]]

local Debris = game:GetService("Debris")

local Karts = require(script.Parent.Parent.Util:WaitForChild("Karts"))
local VFX = require(script.Parent.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Parent.Util:WaitForChild("Effects"))

local CONFIG = {
	Radius = 34,
	Duration = 4,
	SlowFactor = 0.55,
	WobbleRate = math.rad(160),
	BallColors = {
		Color3.fromRGB(255, 70, 160),
		Color3.fromRGB(80, 200, 255),
		Color3.fromRGB(120, 255, 120),
		Color3.fromRGB(255, 220, 70),
	},
}

return {
	Id = "DiscoFever",
	Name = "Dance Party",
	Icon = "🪩",
	Description = "Disco ball drops — every kart nearby is forced to boogie and can't drive straight.",
	Cooldown = 12.0,
	Shape = "aoe",
	Config = CONFIG,

	OnServerActivated = function(ownerId: number, ctx: Karts.ForceCtx?)
		for _, opp in Karts.resolveOffensive(ownerId, ctx, "aoe", CONFIG.Radius) do
			Effects.slow(opp.kart, CONFIG.SlowFactor, CONFIG.Duration)
			Effects.tumble(opp.kart, CONFIG.WobbleRate, CONFIG.Duration)
		end
	end,

	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?, ctx: Karts.ForceCtx?)
		-- The disco ball hovers over the epicentre kart (the forced victim on an
		-- admin cast, else the caster) and follows it.
		local epicentreId = if ctx and ctx.forcedVictimId then ctx.forcedVictimId else ownerId
		local kart = Karts.findByOwner(epicentreId)
		local body = Karts.getBody(kart)
		if not (kart and body) then return end

		-- Disco ball that hovers above the activator and follows the kart.
		local ball = Instance.new("Part")
		ball.Name = "DiscoBall"
		ball.Shape = Enum.PartType.Ball
		ball.Size = Vector3.new(3, 3, 3)
		ball.Material = Enum.Material.Foil
		ball.Color = Color3.fromRGB(200, 200, 210)
		ball.CanCollide = false
		ball.CanQuery = false
		ball.CanTouch = false
		ball.CFrame = body.CFrame * CFrame.new(0, 8, 0)
		-- Same follow pattern GiantMode uses for its welded dust: unanchor first,
		-- weld to the (unanchored, network-owned) body, then parent into the world.
		ball.Anchored = false
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = body
		weld.Part1 = ball
		weld.Parent = ball
		ball.Parent = workspace

		local light = Instance.new("PointLight")
		light.Range = CONFIG.Radius
		light.Brightness = 4
		light.Color = CONFIG.BallColors[1]
		light.Parent = ball

		VFX.burstRing(body.Position, CONFIG.BallColors[1], 1, CONFIG.Radius, 0.5)

		-- Strobe the colours for the duration, then clean up.
		task.spawn(function()
			local i = 0
			while ball.Parent do
				i += 1
				light.Color = CONFIG.BallColors[(i % #CONFIG.BallColors) + 1]
				task.wait(0.18)
			end
		end)
		Debris:AddItem(ball, CONFIG.Duration)
	end,
}
