--!strict
--@title: Abilities.SlimeThrow

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Players = game:GetService("Players")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local DriverActionRegistry = require(script.Parent.Parent:WaitForChild("DriverActionRegistry"))

local CONFIG = {
	Range = 80,
	OverlayDuration = 3,
	SlimeSlowFactor = 0.55,
	-- The throw arm anim is a ~3s clip; the hand reaches the release point ~2.83s in. Fire the
	-- ball / whoosh / launch burst at WindupTime so the slime leaves the hand on cue, and land
	-- the hit (slow + splat + screen) ImpactDelay later as the ball arrives.
	WindupTime = 2.83,
	ImpactDelay = 0.35,
	ThrowHand = "RightHand", -- R15 hand the slime is held in during the wind-up
	HeldBallOffset = Vector3.new(0, -0.4, 0), -- ball position relative to the hand (palm-ish)
	SlimeGreen = Color3.fromRGB(80, 220, 80),
	SlimeDark = Color3.fromRGB(40, 160, 40),
	SlimeImage = "rbxassetid://107725268979851", -- shared: ability icon + the screen splat
	-- Fallback ids (= the SoundManifest ABILITY.SlimeThrow entries) so the ability is audible
	-- even where AbilityAssets/SlimeThrow/Sounds hasn't been materialized by "Fill Sounds".
	ThrowSoundId = "rbxassetid://121676585859035", -- "Slime Throw"
	SplatSoundId = "rbxassetid://93024904400542", -- "Slime Splat Impact"
}
local SLIME_GREEN = CONFIG.SlimeGreen
local SLIME_DARK = CONFIG.SlimeDark
local SLIME_IMAGE = CONFIG.SlimeImage
local TOKEN_ATTR = "SlimeThrow_Token"

local function nextToken(model: Model): number
	local cur = model:GetAttribute(TOKEN_ATTR)
	local n = (if typeof(cur) == "number" then cur else 0) + 1
	model:SetAttribute(TOKEN_ATTR, n)
	return n
end

local function tokenStillCurrent(model: Model, token: number): boolean
	return model:GetAttribute(TOKEN_ATTR) == token
end

local function attachDrip(targetKart: Model, body: BasePart, duration: number)
	local myToken = nextToken(targetKart)
	local att = Instance.new("Attachment")
	att.Name = "SlimeDripAtt"
	att.Position = Vector3.new(0, 1.2, 0)
	att.Parent = body

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, SLIME_GREEN),
		ColorSequenceKeypoint.new(1, SLIME_DARK),
	})
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.1),
		NumberSequenceKeypoint.new(0.8, 0.3),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.9, 1.4)
	pe.Rate = 30
	pe.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.6),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	pe.Speed = NumberRange.new(0, 1)
	pe.SpreadAngle = Vector2.new(20, 20)
	pe.LightEmission = 0.5
	pe.Acceleration = Vector3.new(0, -6, 0)
	pe.Parent = att

	task.delay(duration, function()
		if not tokenStillCurrent(targetKart, myToken) then return end
		pe.Enabled = false
		Debris:AddItem(att, 1.5)
	end)
end

-- Victim POV: the slime splats onto the "lens" (big impact blob pops in), a green wash
-- covers the screen, and gobs of slime ooze down and off the bottom — all fading out over
-- the slow duration so vision clears as the slow wears off. Local victim only.
-- The slime ball held in the thrower's hand during the wind-up. Welded to the caster's
-- R15 hand so it rides the arm animation, then destroyed at release when the projectile
-- launches. Built on every client (all players see the caster hold it); nil if the caster
-- has no character/hand. Returns the ball so the caller can destroy it on release.
local function spawnHeldBall(ownerId: number): BasePart?
	local player = Players:GetPlayerByUserId(ownerId)
	local char = player and player.Character
	local hand = char and char:FindFirstChild(CONFIG.ThrowHand)
	if not (char and hand and hand:IsA("BasePart")) then return nil end

	local ball = Instance.new("Part")
	ball.Name = "SlimeHeldBall"
	ball.Shape = Enum.PartType.Ball
	ball.Size = Vector3.new(1.5, 1.5, 1.5)
	ball.Color = SLIME_GREEN
	ball.Material = Enum.Material.Neon
	ball.CanCollide = false
	ball.CanQuery = false
	ball.CanTouch = false
	ball.Massless = true
	ball.CFrame = hand.CFrame * CFrame.new(CONFIG.HeldBallOffset)
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = hand
	weld.Part1 = ball
	weld.Parent = ball
	ball.Parent = char
	Debris:AddItem(ball, CONFIG.WindupTime + 1) -- safety net if the release cleanup is missed
	return ball
end

local function drawVictimOverlay(targetUserId: number)
	local lp = Players.LocalPlayer
	if not lp or lp.UserId ~= targetUserId then return end
	local pg = lp:FindFirstChildOfClass("PlayerGui")
	if not pg then return end

	local dur = CONFIG.OverlayDuration
	local rng = Random.new()

	local gui = Instance.new("ScreenGui")
	gui.Name = "SlimeThrowOverlay"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 50
	gui.Parent = pg

	-- Green wash across the whole screen, fading as the slow wears off.
	local wash = Instance.new("Frame")
	wash.Size = UDim2.fromScale(1, 1)
	wash.BackgroundColor3 = SLIME_GREEN
	wash.BackgroundTransparency = 0.22
	wash.BorderSizePixel = 0
	wash.ZIndex = 1
	wash.Parent = gui
	TweenService:Create(wash, TweenInfo.new(dur, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
		BackgroundTransparency = 1,
	}):Play()

	local function slimeGob(size: number, x: number, y: number, zIndex: number): ImageLabel
		local img = Instance.new("ImageLabel")
		img.BackgroundTransparency = 1
		img.Image = SLIME_IMAGE
		img.ImageColor3 = SLIME_GREEN:Lerp(SLIME_DARK, rng:NextNumber(0, 0.65))
		img.ScaleType = Enum.ScaleType.Stretch -- vertical stretch reads as a drip
		img.AnchorPoint = Vector2.new(0.5, 0.5)
		img.Size = UDim2.fromScale(size, size)
		img.Position = UDim2.fromScale(x, y)
		img.Rotation = rng:NextInteger(-25, 25)
		img.ZIndex = zIndex
		img.Parent = gui
		return img
	end

	-- Impact splat: pops onto the lens, then oozes down the screen and fades.
	local splat = slimeGob(0, 0.5, 0.44, 3)
	TweenService:Create(splat, TweenInfo.new(0.16, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Size = UDim2.fromScale(rng:NextNumber(0.85, 1.0), rng:NextNumber(0.85, 1.0)),
	}):Play()
	task.delay(0.16, function()
		if not splat.Parent then return end
		TweenService:Create(splat, TweenInfo.new(dur - 0.16, Enum.EasingStyle.Sine, Enum.EasingDirection.In), {
			Position = UDim2.fromScale(0.5, 1.25),
			ImageTransparency = 1,
		}):Play()
	end)

	-- Gobs that slide down the screen (staggered, elongating into drips) and fade off-bottom.
	for _ = 1, 6 do
		local sz = rng:NextNumber(0.2, 0.42)
		local x = rng:NextNumber(0.08, 0.92)
		local gob = slimeGob(sz, x, rng:NextNumber(-0.1, 0.3), 2)
		local fall = rng:NextNumber(dur * 0.6, dur)
		task.delay(rng:NextNumber(0, 0.35), function()
			if not gob.Parent then return end
			TweenService:Create(gob, TweenInfo.new(fall, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
				Position = UDim2.fromScale(x + rng:NextNumber(-0.05, 0.05), 1.2),
				Size = UDim2.fromScale(sz * 0.7, sz * 1.5),
				ImageTransparency = 1,
			}):Play()
		end)
	end

	Debris:AddItem(gui, dur + 0.4)
end

return Runtime.compile({
	Id = "SlimeThrow",
	Name = "Slime Throw",
	Icon = "🟢",
	Image = CONFIG.SlimeImage,
	Description = "Launches sticky slime onto the nearest opponent's screen, obscuring their vision.",
	Cooldown = 12.0,
	Shape = "nearest",
	Range = CONFIG.Range,
	requireTarget = true,

	Steps = {
		-- Slow lands as the ball arrives (after the wind-up + a beat of flight), not on cast.
		{ prim = "effect", on = "server", kind = "slow", delay = CONFIG.WindupTime + CONFIG.ImpactDelay,
			factor = CONFIG.SlimeSlowFactor, duration = CONFIG.OverlayDuration },

		-- Ball leaves the hand at the release point (WindupTime). onHit slow is victim-side
		-- belt-and-braces; the server step above is source of truth. projVfx "Slime Start" rides
		-- the ball (launch burst + trail); hitVfx "Slime Squirt" is the impact splat at landing.
		{ prim = "projectile", on = "client", delay = CONFIG.WindupTime,
			ball = true, size = Vector3.new(1.8, 1.8, 1.8), color = SLIME_GREEN,
			speed = 90, homing = false, hitRadius = 4, blastRadius = 6, maxFlightSec = 1.0,
			projVfx = "Slime Start", hitVfx = "Slime Squirt",
			onHit = { { kind = "slow", factor = CONFIG.SlimeSlowFactor, duration = CONFIG.OverlayDuration } },
		},
	},

	-- resolve victim same way the projectile does (forced victim, else nearest) so drip rides the right kart
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?, ctx: any)
		-- Caster-only (OnActivated multicasts to every client): play the arm-throw overlay on
		-- our own driver. It rides over the steering pose and replicates to peers via the
		-- network-owned character. Per-kart grip-style clip picked in DriverActionConfig.
		local lp = Players.LocalPlayer
		if lp and ownerId == lp.UserId then
			DriverActionRegistry.play("SlimeThrow")
		end

		local activator = kartModel or Karts.findByOwner(ownerId)
		if not activator then return end

		-- Slime held in the hand through the wind-up, then released (destroyed) when the ball
		-- actually launches at WindupTime.
		local heldBall = spawnHeldBall(ownerId)
		task.delay(CONFIG.WindupTime, function()
			if heldBall then heldBall:Destroy() end
		end)

		-- Throw whoosh from the caster at the release point (positional + unguarded: every
		-- client plays its own local copy, so all nearby players hear the throw once).
		local casterBody = Karts.getBody(activator)
		task.delay(CONFIG.WindupTime, function()
			if casterBody and casterBody.Parent then
				Assets.playSoundWithFallback("SlimeThrow", "Throw", casterBody, 0.7, CONFIG.ThrowSoundId, 0.7)
			end
		end)

		local targetKart: Model? = nil
		if ctx and ctx.forcedVictimId then
			targetKart = Karts.findByOwner(ctx.forcedVictimId)
		else
			local nearest = Karts.findNearestOpponent(activator, ownerId, CONFIG.Range)
			targetKart = if nearest then nearest.kart else nil
		end
		local targetBody = Karts.getBody(targetKart)
		if not targetKart or not targetBody then return end
		local tKart: Model, tBody: BasePart = targetKart, targetBody

		-- Victim feedback lands with the ball (wind-up + flight): drip on the kart, splat SFX,
		-- and the green screen splat.
		task.delay(CONFIG.WindupTime + CONFIG.ImpactDelay, function()
			if not (tKart.Parent and tBody.Parent) then return end
			attachDrip(tKart, tBody, CONFIG.OverlayDuration)
			Assets.playSoundWithFallback("SlimeThrow", "Splat", tBody, 0.85, CONFIG.SplatSoundId, 0.85)
			local targetUserId = tKart:GetAttribute("OwnerUserId")
			if typeof(targetUserId) == "number" then
				drawVictimOverlay(targetUserId)
			end
		end)
	end,

	Preview = function(kart, kit, ctx)
		kit.projectile(SLIME_GREEN, { size = Vector3.new(1.8, 1.8, 1.8), boom = 6, dist = 38, dur = 0.55 })
		task.delay(0.55, function()
			kit.tint(SLIME_GREEN, Enum.Material.SmoothPlastic, 2.5)
			kit.flash(SLIME_GREEN, 0.5)
			kit.burst(SLIME_GREEN, 16, { up = 3 })
			kit.ring(SLIME_DARK, 0.5, 7, 0.5)
		end)
	end,
})
