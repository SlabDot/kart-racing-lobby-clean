--!strict
--@title: Abilities.GiantMode

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scale = require(script.Parent.Util:WaitForChild("Scale"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))

local CONFIG = {
	GiantScale = 1.8,
	Duration = 6,
	TransitionIn = 0.3,
	TransitionOut = 0.35,
	BoostMagnitude = 14,
	PushRadiusStuds = 13,
	PushOutStudsSec = 115,
	PushUpStudsSec = 46,
	PushIntervalSec = 0.6,
	GiantColor = Color3.fromRGB(255, 170, 60),
}

local ORIG_ATTR = Scale.ORIG_ATTR
local TOKEN_ATTR = Scale.TOKEN_ATTR

local GIANT_SCALE = CONFIG.GiantScale
local DURATION = CONFIG.Duration
local TRANSITION_IN = CONFIG.TransitionIn
local TRANSITION_OUT = CONFIG.TransitionOut

local function makeProceduralDust(body: BasePart): Instance
	local att = Instance.new("Attachment")
	att.Name = "GiantMode_Dust"
	att.Position = Vector3.new(0, -1.5, 0)
	att.Parent = body

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
	pe.Color = ColorSequence.new(Color3.fromRGB(180, 150, 110))
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.4),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.4, 0.8)
	pe.Rate = 14
	pe.Size = NumberSequence.new(1.2, 3)
	pe.Speed = NumberRange.new(1, 3)
	pe.SpreadAngle = Vector2.new(40, 40)
	pe.Acceleration = Vector3.new(0, 4, 0)
	pe.Parent = att

	return att
end

-- Bulldoze push watcher: runs on every NON-giant client and flings its own local kart
-- when the giant overlaps it (victim-authoritative; can't be a Runtime primitive).
local function startPushWatcher(giantOwnerId: number)
	local lp = Players.LocalPlayer
	if not lp or lp.UserId == giantOwnerId then return end

	local scope = Scope.new()
	local t = 0
	local nextPush = 0
	scope:Connect(RunService.Heartbeat, function(dt: number)
		t += dt
		if t < nextPush then return end
		local giant = Karts.findByOwner(giantOwnerId)
		local giantBody = Karts.getBody(giant)
		local myKart = Karts.findByOwner(lp.UserId)
		local myBody = Karts.getBody(myKart)
		if not (giantBody and myKart and myBody) then return end

		local away = myBody.Position - giantBody.Position
		local flat = Vector3.new(away.X, 0, away.Z)
		if flat.Magnitude <= CONFIG.PushRadiusStuds * GIANT_SCALE then
			nextPush = t + CONFIG.PushIntervalSec
			local dir = if flat.Magnitude > 1e-3 then flat else Vector3.new(1, 0, 0)
			Effects.fling(myKart :: Model, dir, CONFIG.PushOutStudsSec, CONFIG.PushUpStudsSec)
		end
	end)
	scope:CleanAfter(DURATION + 0.5)
end

return Runtime.compile({
	Id = "GiantMode",
	Name = "Giant Mode",
	Icon = "🦣",
	Description = "Grow into a giant — bigger, a bit faster, and you bulldoze any kart you run into.",
	Cooldown = 16.0,
	Shape = "self",

	Steps = {
		{
			prim = "apply",
			on = "driver",
			fn = function(state: Types.KartState)
				state.hitboxScale = GIANT_SCALE
				state.hitboxScaleUntil = os.clock() + DURATION
				-- ramUntil is consumed cross-client, so it uses the SHARED server clock
				-- (GetServerTimeNow), unlike the local-only os.clock timers around it.
				state.ramUntil = workspace:GetServerTimeNow() + DURATION
				state.cameraGiantUntil = os.clock() + DURATION
			end,
		},
		{ prim = "effect", on = "server", kind = "boost", magnitude = CONFIG.BoostMagnitude, duration = DURATION },
	},

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart or not kart.PrimaryPart then return end

		local body = Karts.getBody(kart)
		local character = Karts.getRiderCharacter(ownerId)
		local skin = Karts.getSkin(kart, "GiantMode")

		local kartOriginal = Scale.captureOriginal(kart, ORIG_ATTR)
		local charOriginal: number? = nil
		if character and character.PrimaryPart then
			charOriginal = Scale.captureOriginal(character, ORIG_ATTR)
		end

		local kartToken = Scale.nextToken(kart, TOKEN_ATTR)
		local charToken: number? = if character then Scale.nextToken(character, TOKEN_ATTR) else nil

		if body then
			if not Assets.spawnVFX("GiantMode", "GrowBurst", workspace, body.CFrame, 1.0, skin) then
				VFX.burstRing(body.Position, CONFIG.GiantColor, 1, 14, 0.45)
				VFX.burstSphere(body.Position, CONFIG.GiantColor, 3, 10, 0.4)
			end
			Assets.playSound("GiantMode", "Grow", body, 0.8, skin)
		end

		local dustHolder: Instance? = nil
		if body then
			local clone = Assets.get("GiantMode", "VFX/Dust", skin)
			if clone then
				if clone:IsA("Attachment") then
					clone.Parent = body
				elseif clone:IsA("BasePart") then
					clone.Anchored = false
					clone.CanCollide = false
					clone.CanQuery = false
					clone.CanTouch = false
					clone.CFrame = body.CFrame
					local weld = Instance.new("WeldConstraint")
					weld.Part0 = body
					weld.Part1 = clone
					weld.Parent = clone
					clone.Parent = workspace
				else
					clone.Parent = body
				end
				dustHolder = clone
			else
				dustHolder = makeProceduralDust(body)
			end
		end

		task.spawn(Scale.tween, kart, kart:GetScale(), kartOriginal * GIANT_SCALE, TRANSITION_IN)
		if character and character.PrimaryPart and charOriginal then
			task.spawn(Scale.tween, character, character:GetScale(), charOriginal * GIANT_SCALE, TRANSITION_IN)
		end

		startPushWatcher(ownerId)

		task.delay(DURATION - TRANSITION_OUT, function()
			local kartCurrent = kart.Parent and Scale.tokenStillCurrent(kart, TOKEN_ATTR, kartToken)
			if kartCurrent then
				task.spawn(Scale.tween, kart, kart:GetScale(), kartOriginal, TRANSITION_OUT)
			end
			local nowChar = Karts.getRiderCharacter(ownerId)
			if nowChar == character
				and character
				and character.Parent
				and character.PrimaryPart
				and charOriginal
				and charToken
				and Scale.tokenStillCurrent(character, TOKEN_ATTR, charToken)
			then
				task.spawn(Scale.tween, character, character:GetScale(), charOriginal, TRANSITION_OUT)
			end

			if dustHolder and dustHolder.Parent then
				for _, d in dustHolder:GetDescendants() do
					if d:IsA("ParticleEmitter") then d.Enabled = false end
				end
				Debris:AddItem(dustHolder, 1)
			end

			task.delay(TRANSITION_OUT, function()
				local now = Karts.getBody(kart)
				if not now then return end
				if not Assets.spawnVFX("GiantMode", "ShrinkBurst", workspace, now.CFrame, 1.0, skin) then
					VFX.burstRing(now.Position, CONFIG.GiantColor, 1, 10, 0.4)
				end
				Assets.playSound("GiantMode", "Shrink", now, 0.6, skin)
			end)
		end)
	end,
})
