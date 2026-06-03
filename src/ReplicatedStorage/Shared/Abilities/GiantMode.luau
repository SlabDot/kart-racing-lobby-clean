--!strict
--@title: Abilities.GiantMode
--[[
	Become a GIANT for a few seconds: the kart + rider + hitbox scale up, you get
	a bit faster, and you bulldoze — any kart you run into gets shoved away.

	Architecture (mirrors MiniMode, inverted):
	  * Apply (driver) stamps state.hitboxScale > 1 + hitboxScaleUntil so the
	    integrator uses a bigger collision box that auto-clears.
	  * OnServerActivated stamps a sustained Effects.boost (server-authoritative,
	    replicated) for the "a bit faster" part.
	  * OnActivated (every client) animates the visual scale-up of the kart and
	    rider, and — on every NON-giant client — runs a push watcher that shoves
	    the LOCAL kart away whenever the giant overlaps it (victim-authoritative,
	    same model as traps: each victim moves their own kart so it replicates).
]]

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
	-- Size multiplier while giant. Apply feeds the SAME factor to the integrator
	-- hitbox so the visual and collision box agree.
	GiantScale = 1.8,
	-- Must match the hitbox window stamped in Apply (state.hitboxScaleUntil).
	-- Short on purpose: a brief power moment, not a long state.
	Duration = 6,
	TransitionIn = 0.3,
	TransitionOut = 0.35,

	-- "A bit faster": sustained top-speed bonus (studs/sec added) for the window.
	BoostMagnitude = 14,

	-- Bulldoze: while giant, any kart you run into is FLUNG away — a hard launch,
	-- not a gentle shove (still a fling, not knockback, since GroundedStep wipes
	-- airHorizontalVel — the strong up-speed sends the victim airborne so the big
	-- outward speed actually carries them flying). Reach scales with the giant's
	-- size so the bigger body has the bigger hit range.
	PushRadiusStuds = 13, -- base reach; multiplied by GiantScale at runtime
	PushOutStudsSec = 115, -- outward launch (well above kart top speed)
	PushUpStudsSec = 46, -- strong hop so the victim really flies, not just slides
	PushIntervalSec = 0.6, -- one big hit per contact, not a rapid stutter

	GiantColor = Color3.fromRGB(255, 170, 60),
}

-- SHARED across all scale abilities (see Scale.luau): a Giant cast layered on a
-- Mini (or vice-versa) reads the TRUE original instead of a mid-transform size,
-- and the shared token lets a newer cast supersede the other's restore.
local ORIG_ATTR = Scale.ORIG_ATTR
local TOKEN_ATTR = Scale.TOKEN_ATTR

local GIANT_SCALE = CONFIG.GiantScale
local DURATION = CONFIG.Duration
local TRANSITION_IN = CONFIG.TransitionIn
local TRANSITION_OUT = CONFIG.TransitionOut

-- Sustained stomp dust while giant (procedural fallback). Returned so we can
-- disable + clean it on restore.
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

-- Push watcher: runs on a NON-giant client. While the giant's body overlaps the
-- local kart, shove the local kart outward (throttled). Self-cleans after the
-- giant window. Each victim moves only their own kart, so it replicates cleanly.
local function startPushWatcher(giantOwnerId: number)
	local lp = Players.LocalPlayer
	if not lp or lp.UserId == giantOwnerId then return end -- the giant doesn't shove itself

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
		-- Reach grows with the giant's size: a bigger body lands its fling sooner.
		if flat.Magnitude <= CONFIG.PushRadiusStuds * GIANT_SCALE then
			nextPush = t + CONFIG.PushIntervalSec
			local dir = if flat.Magnitude > 1e-3 then flat else Vector3.new(1, 0, 0)
			Effects.fling(myKart :: Model, dir, CONFIG.PushOutStudsSec, CONFIG.PushUpStudsSec)
		end
	end)
	scope:CleanAfter(DURATION + 0.5)
end

return {
	Id = "GiantMode",
	Name = "Giant Mode",
	Icon = "🦣",
	Description = "Grow into a giant — bigger, a bit faster, and you bulldoze any kart you run into.",
	Cooldown = 16.0,
	Config = CONFIG,
	Apply = function(state: Types.KartState)
		-- Driver: grow the integrator hitbox for the window (auto-clears via the
		-- Until timestamp, no restore RPC).
		state.hitboxScale = GIANT_SCALE
		state.hitboxScaleUntil = os.clock() + DURATION
		-- Plow through: while giant, ignore ALL kart-vs-kart contact (no bounce,
		-- separation, or stun) so a collision never stops the giant — same
		-- battering-ram path NitroBoost's Drift+Nitro uses. As a bonus this
		-- broadcasts `Ramming` (OwnKartView derives it from ramUntil), so any kart
		-- the giant actually hits is knocked away + briefly stunned on its own
		-- client — a true on-collision fling on top of the proximity bulldoze.
		state.ramUntil = os.clock() + DURATION
		-- Pull the chase camera up + back for the window so the bigger kart fits
		-- the frame (KartCamera reads this deadline). Auto-clears with the window.
		state.cameraGiantUntil = os.clock() + DURATION
	end,
	-- Authoritative speed bonus, stamped server-side so it replicates and the
	-- integrator applies it. Separate from the visual scale below.
	OnServerActivated = function(ownerId: number)
		local kart = Karts.findByOwner(ownerId)
		if not kart then return end
		Effects.boost(kart, CONFIG.BoostMagnitude, DURATION)
	end,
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

		-- Grow-in burst + sound.
		if body then
			if not Assets.spawnVFX("GiantMode", "GrowBurst", workspace, body.CFrame, 1.0, skin) then
				VFX.burstRing(body.Position, CONFIG.GiantColor, 1, 14, 0.45)
				VFX.burstSphere(body.Position, CONFIG.GiantColor, 3, 10, 0.4)
			end
			Assets.playSound("GiantMode", "Grow", body, 0.8, skin)
		end

		-- Sustained stomp dust: asset attachment if available, else procedural.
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

		-- Animated grow for kart + character.
		task.spawn(Scale.tween, kart, kart:GetScale(), kartOriginal * GIANT_SCALE, TRANSITION_IN)
		if character and character.PrimaryPart and charOriginal then
			task.spawn(Scale.tween, character, character:GetScale(), charOriginal * GIANT_SCALE, TRANSITION_IN)
		end

		-- Bulldoze: every non-giant client shoves its own kart when overlapped.
		startPushWatcher(ownerId)

		-- Shrink back slightly before the hitbox auto-clears so the visual lands
		-- at normal size right as the integrator resets.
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

			-- Always clean THIS activation's dust holder at its window end, even if
			-- a newer scale ability superseded the shared token (which skips the
			-- tween). Gating on kartCurrent would leak the rig on a Giant→Mini overlap.
			if dustHolder and dustHolder.Parent then
				for _, d in dustHolder:GetDescendants() do
					if d:IsA("ParticleEmitter") then d.Enabled = false end
				end
				Debris:AddItem(dustHolder, 1)
			end

			-- Shrink-out burst at the end of the restore tween.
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
}
