--!strict
local Debris = game:GetService("Debris")

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scale = require(script.Parent.Util:WaitForChild("Scale"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

local CONFIG = {
	-- Fraction of original size while shrunk. Apply uses the SAME factor for
	-- the integrator hitbox so the visual and the collision box agree.
	ShrinkScale = 0.55,
	-- Must match the hitbox window stamped in Apply (state.hitboxScaleUntil)
	-- so the visual grow-out lands as the integrator restores the hitbox.
	Duration = 12,
	TransitionIn = 0.35,
	TransitionOut = 0.35,

	ShrinkColor = Color3.fromRGB(120, 220, 255),
	GrowColor = Color3.fromRGB(255, 220, 140),
	-- TODO(skins): drop authored bursts under
	-- AbilityAssets/MiniMode/Skins/<skinId>/VFX/{ShrinkBurst,GrowBurst}
	-- and Sounds/{Shrink,Grow}; getSkin already wires the slot below.
}

-- Local aliases keep the (already tuned) call sites terse.
local SHRINK_SCALE = CONFIG.ShrinkScale
local DURATION = CONFIG.Duration
local TRANSITION_IN = CONFIG.TransitionIn
local TRANSITION_OUT = CONFIG.TransitionOut

-- SHARED across all scale abilities (see Scale.luau) so a Mini cast layered on
-- a Giant (or vice-versa) captures the TRUE original, not a mid-transform size,
-- and a newer cast's token cleanly supersedes the other's in-flight restore.
local ORIG_ATTR = Scale.ORIG_ATTR
local TOKEN_ATTR = Scale.TOKEN_ATTR

local SHRINK_COLOR = CONFIG.ShrinkColor
local GROW_COLOR = CONFIG.GrowColor

-- Procedural sparkle attachment so the shrunk kart visibly glitters
-- while small. Returned so we can disable + clean it on restore.
local function makeProceduralSparkle(body: BasePart): Instance
	local att = Instance.new("Attachment")
	att.Name = "MiniMode_Sparkle"
	att.Parent = body

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new(SHRINK_COLOR)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.35, 0.7)
	pe.Rate = 22
	pe.Size = NumberSequence.new(0.35, 0.05)
	pe.Speed = NumberRange.new(0.4, 1.6)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.LightEmission = 0.6
	pe.Parent = att

	local glow = Instance.new("ParticleEmitter")
	glow.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	glow.Color = ColorSequence.new(Color3.fromRGB(200, 240, 255))
	glow.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.6),
		NumberSequenceKeypoint.new(1, 1),
	})
	glow.Lifetime = NumberRange.new(0.5, 0.9)
	glow.Rate = 10
	glow.Size = NumberSequence.new(0.15, 0.6)
	glow.Speed = NumberRange.new(0.1, 0.4)
	glow.SpreadAngle = Vector2.new(60, 60)
	glow.LightEmission = 0.8
	glow.Parent = att

	return att
end

return {
	Id = "MiniMode",
	Name = "Mini Mode",
	Icon = "🤏",
	Description = "Shrinks the kart, rider, and hitbox — harder to hit, easier to slip through gaps.",
	Cooldown = 1.0,
	Apply = function(state: Types.KartState)
		-- Server confirmed: tell the driver's integrator to use a
		-- shrunk hitbox + RestingYOffset for DURATION seconds. The Until
		-- timestamp lets Integrator.step auto-clear without a restore RPC.
		state.hitboxScale = SHRINK_SCALE
		state.hitboxScaleUntil = os.clock() + DURATION
	end,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart or not kart.PrimaryPart then return end

		local body = Karts.getBody(kart)
		local character = Karts.getRiderCharacter(ownerId)
		-- Skin overlay slot: Assets.* fall back to default then procedural.
		local skin = Karts.getSkin(kart, "MiniMode")

		local kartOriginal = Scale.captureOriginal(kart, ORIG_ATTR)
		local charOriginal: number? = nil
		if character and character.PrimaryPart then
			charOriginal = Scale.captureOriginal(character, ORIG_ATTR)
		end

		local kartToken = Scale.nextToken(kart, TOKEN_ATTR)
		local charToken: number? = if character then Scale.nextToken(character, TOKEN_ATTR) else nil

		-- Shrink-in burst: asset first, procedural fallback otherwise.
		if body then
			local pivot = body.CFrame
			if not Assets.spawnVFX("MiniMode", "ShrinkBurst", workspace, pivot, 1.0, skin) then
				VFX.burstRing(body.Position, SHRINK_COLOR, 1, 8, 0.4)
				VFX.burstSphere(body.Position, SHRINK_COLOR, 2, 6, 0.35)
			end
			Assets.playSound("MiniMode", "Shrink", body, 0.7, skin)
		end

		-- Sustained tiny sparkle: asset-authored attachment if available,
		-- else a procedural sparkle rig parented to the body.
		local sparkleHolder: Instance? = nil
		if body then
			local clone = Assets.get("MiniMode", "VFX/Sparkle", skin)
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
				sparkleHolder = clone
			else
				sparkleHolder = makeProceduralSparkle(body)
			end
		end

		-- Animated shrink in parallel for kart + character.
		task.spawn(Scale.tween, kart, kart:GetScale(), kartOriginal * SHRINK_SCALE, TRANSITION_IN)
		if character and character.PrimaryPart and charOriginal then
			task.spawn(Scale.tween, character, character:GetScale(), charOriginal * SHRINK_SCALE, TRANSITION_IN)
		end

		-- Begin un-shrink slightly before the hitbox auto-clears so the
		-- visual finishes at full size right as the integrator resets.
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

			-- Always clean THIS activation's sparkle holder at its window end,
			-- even if a newer scale ability superseded the token (which skips the
			-- tween above). The new ability owns its OWN holder; leaving this one
			-- gated on kartCurrent would leak the rig permanently on a Mini→Giant
			-- (or Giant→Mini) overlap.
			if sparkleHolder and sparkleHolder.Parent then
				-- Stop emitting so spawned particles can finish naturally.
				for _, d in sparkleHolder:GetDescendants() do
					if d:IsA("ParticleEmitter") then d.Enabled = false end
				end
				Debris:AddItem(sparkleHolder, 1)
			end

			-- Grow-out burst lands at the end of the restore tween.
			task.delay(TRANSITION_OUT, function()
				local now = Karts.getBody(kart)
				if not now then return end
				if not Assets.spawnVFX("MiniMode", "GrowBurst", workspace, now.CFrame, 1.0, skin) then
					VFX.burstRing(now.Position, GROW_COLOR, 1, 10, 0.45)
					VFX.burstSphere(now.Position, GROW_COLOR, 3, 8, 0.4)
				end
				Assets.playSound("MiniMode", "Grow", now, 0.7, skin)
			end)
		end)
	end,
}
