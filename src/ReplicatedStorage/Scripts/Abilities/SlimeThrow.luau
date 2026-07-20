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
-- Garage preview beats. WINDUP lets the camera finish pulling back before the throw; SPLAT_DUR is
-- the lens-splat length, kept under the preview's HOLD_FACING (2.4s) so the HUD isn't handed back
-- while slime is still on screen.
local PREVIEW_WINDUP = 0.3
local PREVIEW_SPLAT_DUR = 1.5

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
-- `dur` so vision clears as the slow wears off. `dur` is a parameter (not CONFIG) so the garage
-- preview can run a shorter version than the in-race slow without duplicating the visual.
local function drawSlimeOverlay(dur: number)
	local lp = Players.LocalPlayer
	if not lp then return end
	local pg = lp:FindFirstChildOfClass("PlayerGui")
	if not pg then return end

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

-- Only the racer who actually got hit sees it.
local function drawVictimOverlay(targetUserId: number)
	local lp = Players.LocalPlayer
	if not lp or lp.UserId ~= targetUserId then return end
	drawSlimeOverlay(CONFIG.OverlayDuration)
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
		{ prim = "effect", on = "server", kind = "slow",
			factor = CONFIG.SlimeSlowFactor, duration = CONFIG.OverlayDuration },

		-- onHit slow is victim-side belt-and-braces; the server step above is source of truth.
		-- projVfx "Slime Start" rides the ball (launch burst + trail); hitVfx "Slime Squirt"
		-- is the authored impact splat at the landing point — both from AbilityAssets/SlimeThrow/VFX.
		{ prim = "projectile", on = "client",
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

		-- Throw whoosh from the caster. Positional + unguarded: every client plays its own
		-- local copy at the caster's kart, so all nearby players hear the throw once.
		local casterBody = Karts.getBody(activator)
		if casterBody then
			Assets.playSoundWithFallback("SlimeThrow", "Throw", casterBody, 0.7, CONFIG.ThrowSoundId, 0.7)
		end

		local targetKart: Model? = nil
		if ctx and ctx.forcedVictimId then
			targetKart = Karts.findByOwner(ctx.forcedVictimId)
		else
			local nearest = Karts.findNearestOpponent(activator, ownerId, CONFIG.Range)
			targetKart = if nearest then nearest.kart else nil
		end
		local targetBody = Karts.getBody(targetKart)
		if not targetKart or not targetBody then return end

		attachDrip(targetKart, targetBody, CONFIG.OverlayDuration)
		Assets.playSoundWithFallback("SlimeThrow", "Splat", targetBody, 0.85, CONFIG.SplatSoundId, 0.85)
		local targetUserId = targetKart:GetAttribute("OwnerUserId")
		if typeof(targetUserId) == "number" then
			drawVictimOverlay(targetUserId)
		end
	end,

	-- Mirror the real cast: the authored Slime Start rig at the throw, a gob arcing at the viewer,
	-- then the Slime Squirt impact rig where it lands, with both sounds. The old preview used a bare
	-- neon ball + generic burst/ring (none of the authored VFX, no audio) and finished by tinting the
	-- KART green — which read as the thrower sliming itself rather than its target.
	Preview = function(kart, kit, ctx)
		-- Wait out the camera's pull-back (CAMERA.SlimeThrow) before throwing: PreviewKit clamps a
		-- camera-aimed shot against the lens position AT LAUNCH, so throwing first would size the
		-- arc to the old, closer camera and the gob would land short.
		task.delay(PREVIEW_WINDUP, function()
			kit.sound("Throw", 0.7)
			kit.vfx("Slime Start", "front", 0.7)
			-- dist is deliberately long: the clamp lands it in FRONT of the lens at any camera
			-- distance, so it reads as "thrown at you" instead of sailing past.
			local dest, flight = kit.projectile(SLIME_GREEN, {
				size = Vector3.new(1.8, 1.8, 1.8),
				dist = 38,
				dur = 0.55,
				boom = 0, -- the authored Squirt below IS the impact
			})
			task.delay(flight, function()
				if not kit.vfxAt("Slime Squirt", CFrame.new(dest), 1.4) then
					kit.burst(SLIME_GREEN, 16, { up = 3 })
					kit.ring(SLIME_DARK, 0.5, 7, 0.5)
				end
				kit.sound("Splat", 0.85)
				-- The payoff: the same lens splat a real victim gets. Shorter than the in-race 3s
				-- so it clears before the preview ends and hands the garage HUD back.
				drawSlimeOverlay(PREVIEW_SPLAT_DUR)
			end)
		end)
	end,
})
