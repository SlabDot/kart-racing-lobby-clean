--!strict
-- Slow + wobble are deliberately MILD (never a freeze — game-feel rule).

local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")

local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local ABILITY_ID = "DiscoFever"

local CONFIG = {
	Radius = 34,
	Duration = 4,
	SlowFactor = 0.55,
	WobbleRate = math.rad(160),
	BallHeight = 15,
	BallScale = 0.5,
	VfxScale = 0.5,
	SpinRate = math.rad(140),
}

local BALL_PATH = "Models/Sphere"
local NOTES_PATH = "VFX/ToPlayers"

local function scaleParticleSizes(root: Instance, factor: number)
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			local pts = {}
			for _, k in d.Size.Keypoints do
				table.insert(pts, NumberSequenceKeypoint.new(k.Time, k.Value * factor, k.Envelope * factor))
			end
			d.Size = NumberSequence.new(pts)
		end
	end
end

local function dropBallAbove(body: BasePart, skinId: string?)
	local sphere = Assets.get(ABILITY_ID, BALL_PATH, skinId)
	if not (sphere and sphere:IsA("BasePart")) then return end
	sphere.Size *= CONFIG.BallScale
	scaleParticleSizes(sphere, CONFIG.VfxScale)
	sphere.CanCollide = false
	sphere.CanQuery = false
	sphere.CanTouch = false
	sphere.Massless = true
	sphere.Anchored = true
	sphere.Parent = MatchScene.localVfxParent()

	-- Anchored + posed each frame (not welded) so the ball can spin in place while following the kart.
	task.spawn(function()
		local spin = 0
		while sphere.Parent and body.Parent do
			local dt = RunService.Heartbeat:Wait()
			spin += CONFIG.SpinRate * dt
			sphere.CFrame = body.CFrame * CFrame.new(0, CONFIG.BallHeight, 0) * CFrame.Angles(0, spin, 0)
		end
	end)
	Debris:AddItem(sphere, CONFIG.Duration)
end

local function danceOn(victimBody: BasePart, skinId: string?)
	local notes = Assets.get(ABILITY_ID, NOTES_PATH, skinId)
	if not (notes and notes:IsA("Attachment")) then return end
	notes.CFrame = CFrame.new(0, 2.5, 0)
	notes.Parent = victimBody
	Debris:AddItem(notes, CONFIG.Duration)
end

return {
	Id = "DiscoFever",
	Name = "Dance Party",
	Icon = "🪩",
	Image = "rbxassetid://106664590386660",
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
		local epicentreId = if ctx and ctx.forcedVictimId then ctx.forcedVictimId else ownerId
		local kart = Karts.findByOwner(epicentreId)
		local body = Karts.getBody(kart)
		if not (kart and body) then return end
		local skinId = Karts.getSkin(kart, ABILITY_ID)

		dropBallAbove(body, skinId)

		for _, opp in Karts.resolveOffensive(ownerId, ctx, "aoe", CONFIG.Radius) do
			if opp.body then
				danceOn(opp.body, skinId)
			end
		end
	end,
}
