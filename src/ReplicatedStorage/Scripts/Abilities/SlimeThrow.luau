--!strict
--@title: Abilities.SlimeThrow

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Players = game:GetService("Players")
local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local HandProp = require(script.Parent.Util:WaitForChild("HandProp"))
local VfxKit = require(script.Parent.Util:WaitForChild("VfxKit"))
local Log = require(script.Parent.Parent:WaitForChild("Log"))
local DriverActionConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("DriverActionConfig"))

local ACTION = "OverhandThrow"
local CONFIG = {
	Range = 80,
	-- How long the driver holds a wound-up gob waiting for someone to come within Range before
	-- giving up. Long enough to cover a corner's worth of closing, short enough that the arm overlay
	-- doesn't look stuck. Cooldown is paid either way, same as a UFO that loiters and finds nobody.
	HoldSeconds = 4,
	-- Slime sits in the driver's hand while the arm overlay winds up, then releases.
	WindupSeconds = 3.0,
	LaunchDelay = 0, -- derived below: the PREVIEW launch beat (see PREVIEW_LAUNCH_DELAY)
	-- The gob LEAVES at throwing pace and winds up from there. A single constant couldn't be both: at
	-- 90 it was slower than everyone it was thrown at and could only land on a kart coming toward
	-- you, and a flat 320 reads as hitscan rather than something a driver lobbed. Terminal speed has
	-- to clear a boosted kart's peak (~276 studs/s) or a fleeing target is never caught.
	ProjectileSpeed = 110, -- launch
	ProjectileAccel = 700,
	-- 380 rather than "just over 276": the gob spends its first third accelerating, so terminal speed
	-- has to beat a fleeing kart by enough to also claw back the ground lost during the wind-up.
	-- Measured from 40 studs behind -- catches a sustained 220 in 0.57s and even a 276 spike in 0.85s.
	ProjectileMaxSpeed = 380,
	MaxFlightSeconds = 0.9, -- also caps how far a shot that hits nothing travels (~289 studs)
	HeldGobStuds = 1.6, -- what sits in the hand: gob diameter, and the size authored art is fitted to
	OverlayDuration = 3,
	-- Slime's weapon is the WINDSCREEN, not the brakes. It used to stamp a 0.55 slow, which
	-- re-multiplies velocity every tick and therefore parked the victim — so the gob that was meant
	-- to blind you stopped you instead, and the splat you couldn't see past was the lesser half of it.
	-- Now it fouls the kart: the wheel goes vague, the nose weaves, and top speed is trimmed a little.
	-- You can still race through it; you just can't see and you can't place the kart precisely.
	SlimeSteerFactor = 0.55, -- steering authority while blinded
	SlimeWanderRad = math.rad(26), -- peak weave
	SlimeSpeedCap = 0.85, -- fraction of the victim's own top speed
	SlimeGreen = Color3.fromRGB(80, 220, 80),
	SlimeDark = Color3.fromRGB(40, 160, 40),
	SlimeImage = "rbxassetid://107725268979851", -- shared: ability icon + the screen splat
	TomatoImage = "rbxassetid://116502359519082", -- Tomato skin's own splat art (matches its garage Icon)
	-- Fallback ids (= the SoundManifest ABILITY.SlimeThrow entries) so the ability is audible
	-- even where AbilityAssets/SlimeThrow/Sounds hasn't been materialized by "Fill Sounds".
	ThrowSoundId = "rbxassetid://121676585859035", -- "Slime Throw"
	SplatSoundId = "rbxassetid://93024904400542", -- "Slime Splat Impact"
}
local SLIME_GREEN = CONFIG.SlimeGreen
local SLIME_DARK = CONFIG.SlimeDark
local SLIME_IMAGE = CONFIG.SlimeImage
local TOKEN_ATTR = "SlimeThrow_Token"

-- Apart from the held model, everything this ability draws is procedural (drip, projectile, lens
-- splat), so a colour skin is a palette rather than a duplicated art pack -- same trade as
-- NitroBoost's FLAME_PALETTE. `Main`/`Dark` are the gob's lit face and its shadow; the pair also
-- doubles as the ramp used to recolour the authored Slime Start / Slime Squirt rigs.
-- `Art = true` means the Image already carries its own colour (a real tomato, not a recolourable
-- blob), so the gobs must NOT be hue-multiplied by the Main/Dark ramp -- that only darkens the art.
local BASE_LOOK = { Main = SLIME_GREEN, Dark = SLIME_DARK, Image = SLIME_IMAGE, Art = false }
local SKIN_LOOK: { [string]: typeof(BASE_LOOK) } = {
	SlimeThrow_Tomato = {
		Main = Color3.fromRGB(226, 46, 38),
		Dark = Color3.fromRGB(122, 14, 18),
		Image = CONFIG.TomatoImage,
		Art = true,
	},
}

local function lookFor(skinId: string?): typeof(BASE_LOOK)
	return (skinId and SKIN_LOOK[skinId]) or BASE_LOOK
end

-- Ramp for recolouring the SHARED rigs, or nil when the skin has none to apply -- either it's the
-- base look, or it ships its own authored pack under Skins/<id>/VFX, which must be left alone.
local function rigTint(skinId: string?): { Color3 }?
	if not (skinId and SKIN_LOOK[skinId]) then return nil end
	if Assets.has("SlimeThrow", "Skins/" .. skinId .. "/VFX") then return nil end
	local look = SKIN_LOOK[skinId]
	return { look.Main, look.Dark }
end
-- The garage preview does NOT hold. WindupSeconds buys a racer time to react to an incoming gob; in
-- the showroom it just parks the driver mid-cock-back for three seconds with nothing happening.
-- Winding up for exactly as long as the raise takes plays the clip through and releases straight
-- into the throw. CONFIG.LaunchDelay is read only by the preview camera (AbilityPreviews), so the
-- pull-back follows this without a second knob; the in-race cast times off launchDelayOn below.
local PREVIEW_LAUNCH_DELAY = DriverActionConfig.holdFrameFor(ACTION) + DriverActionConfig.releaseFor(ACTION)
CONFIG.LaunchDelay = PREVIEW_LAUNCH_DELAY

-- Per-caster launch delay: a kart with no throw clip (Skate, Tank) skips the windup entirely, so the
-- ball leaves on the cast rather than after three seconds of a pose that never plays. Everyone else
-- gets the full WindupSeconds.
local function windupOn(kart: Model?): number
	return DriverActionConfig.windupFor(kart and kart.Name, ACTION, CONFIG.WindupSeconds)
end
local function launchDelayOn(kart: Model?): number
	return windupOn(kart) + DriverActionConfig.releaseFor(ACTION)
end
local PREVIEW_THROW_DUR = 0.55
local PREVIEW_SPLAT_DUR = 1.5

-- What the driver holds through the windup: authored art (the base slime blob, or the skin's own --
-- the Tomato's real tomato), falling back to a procedural gob from the palette.
--
-- Fitted to HeldGobStuds by measured extents rather than a fixed ScaleTo: ScaleTo is absolute against
-- a model's AUTHORED size, and the Tomato art ships at Scale 0.005, so scaling by a constant would
-- inflate it to fill the screen instead of shrinking it.
local function heldSlime(skinId: string?): PVInstance
	local m = Assets.get("SlimeThrow", "Models/Held", skinId)
	if m and m:IsA("Model") then
		pcall(function()
			local ext = m:GetExtentsSize()
			local longest = math.max(ext.X, ext.Y, ext.Z)
			if longest > 0 then
				m:ScaleTo(m:GetScale() * (CONFIG.HeldGobStuds / longest))
			end
		end)
		return m
	end
	if m then
		m:Destroy()
	end
	local ball = Instance.new("Part")
	ball.Name = "HeldSlime"
	ball.Shape = Enum.PartType.Ball
	ball.Size = Vector3.one * CONFIG.HeldGobStuds
	ball.Color = lookFor(skinId).Main
	ball.Material = Enum.Material.Neon
	return ball
end

local function nextToken(model: Model): number
	local cur = model:GetAttribute(TOKEN_ATTR)
	local n = (if typeof(cur) == "number" then cur else 0) + 1
	model:SetAttribute(TOKEN_ATTR, n)
	return n
end

local function tokenStillCurrent(model: Model, token: number): boolean
	return model:GetAttribute(TOKEN_ATTR) == token
end

local function attachDrip(targetKart: Model, body: BasePart, duration: number, look: typeof(BASE_LOOK))
	local myToken = nextToken(targetKart)
	local att = Instance.new("Attachment")
	att.Name = "SlimeDripAtt"
	att.Position = Vector3.new(0, 1.2, 0)
	att.Parent = body

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, look.Main),
		ColorSequenceKeypoint.new(1, look.Dark),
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
local function drawSlimeOverlay(dur: number, look: typeof(BASE_LOOK))
	local lp = Players.LocalPlayer
	if not lp then return end
	local pg = lp:FindFirstChildOfClass("PlayerGui")
	if not pg then return end

	local rng = Random.new()

	local gui = Instance.new("ScreenGui")
	gui.Name = "SlimeThrowOverlay"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	-- DisplayOrder is markVictimOverlay's to set (VfxKit.VICTIM_OVERLAY_ORDER): under the race HUD.
	VfxKit.markVictimOverlay(gui)
	gui.Parent = pg

	-- Green wash across the whole screen, fading as the slow wears off.
	local wash = Instance.new("Frame")
	wash.Size = UDim2.fromScale(1, 1)
	wash.BackgroundColor3 = look.Main
	wash.BackgroundTransparency = 0.5
	wash.BorderSizePixel = 0
	wash.ZIndex = 1
	wash.Parent = gui
	TweenService:Create(wash, TweenInfo.new(dur, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
		BackgroundTransparency = 1,
	}):Play()

	local function slimeGob(size: number, x: number, y: number, zIndex: number): ImageLabel
		local img = Instance.new("ImageLabel")
		img.BackgroundTransparency = 1
		img.ImageTransparency = 0.5
		img.Image = look.Image
		img.ImageColor3 = if look.Art
			then Color3.new(1, 1, 1):Lerp(Color3.new(0.7, 0.7, 0.7), rng:NextNumber(0, 0.4)) -- brightness-only shade; keep the art's own hue
			else look.Main:Lerp(look.Dark, rng:NextNumber(0, 0.65))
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
		Size = UDim2.fromScale(rng:NextNumber(0.65, 0.78), rng:NextNumber(0.65, 0.78)),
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
		local sz = rng:NextNumber(0.15, 0.32)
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

-- Only the racer who actually got hit sees it — and only if it actually LANDED.
--
-- Being the ball's target is not the same as being slimed. A raised Shield refuses the slow outright
-- (Effects gates every hostile stamp on isImmune), so drawing on arrival painted the screen green for
-- a player who had just successfully blocked it — which reads as the bubble not working, and is the
-- one lesson the first race exists to teach. So the wash waits for the server's own Effect_Slip
-- window to open on this kart and gives up if it never does.
local LANDED_GRACE = 0.4 -- how long to wait for the stamp to replicate before calling it a miss
local LANDED_POLL = 0.05

local function drawVictimOverlay(targetUserId: number, look: typeof(BASE_LOOK))
	local lp = Players.LocalPlayer
	if not lp or lp.UserId ~= targetUserId then return end
	task.spawn(function()
		local deadline = os.clock() + LANDED_GRACE
		repeat
			local kart = Karts.findByOwner(lp.UserId)
			-- Slip, not Slow: this ability's server step is `kind = "slip"`. Watching the wrong one meant
			-- this check could never pass and the wash never drew at all.
			local until_ = kart and kart.Parent and kart:GetAttribute("Effect_Slip_Until")
			if typeof(until_) == "number" and until_ > workspace:GetServerTimeNow() then
				Log.print("[SlimeThrow] slip landed on you; drawing the wash")
				drawSlimeOverlay(CONFIG.OverlayDuration, look)
				return
			end
			task.wait(LANDED_POLL)
		until os.clock() >= deadline
		-- Never landed: blocked by a shield, or the throw resolved onto someone else. Either way the
		-- screen stays clean, which is the point.
		Log.print("[SlimeThrow] no slip window opened; wash skipped (blocked or missed)")
	end)
end

return Runtime.compile({
	Id = "SlimeThrow",
	Name = "Slime Throw",
	Icon = "🟢",
	Image = CONFIG.SlimeImage,
	Description = "Splatters slime across the nearest opponent's screen.",
	Cooldown = 17.0,
	Shape = "nearest",
	Range = CONFIG.Range,
	-- NOT requireTarget. With Range 80 in a spread-out race the nearest opponent is usually further
	-- than that, so the cast was simply refused -- which is why this worked in training (dummies parked
	-- next to you) and never in a match. Follows UFO: cast it, hold the gob, and throw at the first
	-- racer who comes into range (steps carry awaitTarget below).
	Config = CONFIG,

	-- A throw has to hold still to read (spinning swings the launch point away mid-flight);
	-- 3/4 angle so it's not flat head-on. Length derived from the beats that actually play.
	PreviewInfo = function()
		return { hold = true, dur = PREVIEW_LAUNCH_DELAY + PREVIEW_THROW_DUR + PREVIEW_SPLAT_DUR, yaw = 25 }
	end,

	-- Resting piece: the driver cocks back with the gob in hand and PARKS there, so selecting the
	-- ability shows what you get without playing the throw. A gob has nowhere to sit on the kart, so
	-- the hand is the mount (same as TNTDrop). The ball is drawn from the skin's palette, so Tomato
	-- rests red and the base rests green with no extra wiring.
	ShowPiece = {
		build = function(kart: Model, kit: any): Instance?
			return HandProp.showpiece(kit, heldSlime(Karts.getSkin(kart, "SlimeThrow")), ACTION, kart)
		end,
	},

	Steps = {
		-- Launch + rough flight so the server foul lands with the splat, not the cast. Scales off the
		-- flight cap, so it tracked the projectile getting ~3.5x faster instead of holding the effect
		-- back half a second after the gob had already landed.
		-- airDodge: the gob is thrown flat, so the projectile below already misses a kart in the air —
		-- without the same gate here the server foul landed anyway and the throw was undodgeable.
		{ prim = "effect", on = "server", kind = "slip", airDodge = true,
			delay = function(ctx) return launchDelayOn(ctx.casterKart) + CONFIG.MaxFlightSeconds * 0.5 end,
			awaitTarget = CONFIG.HoldSeconds,
			steer = CONFIG.SlimeSteerFactor, wander = CONFIG.SlimeWanderRad, cap = CONFIG.SlimeSpeedCap,
			duration = CONFIG.OverlayDuration },

		-- onHit foul is victim-side belt-and-braces; the server step above is source of truth.
		-- projVfx "Slime Start" rides the ball (launch burst + trail); hitVfx "Slime Squirt"
		-- is the authored impact splat at the landing point — both from AbilityAssets/SlimeThrow/VFX.
		{ prim = "projectile", on = "client",
			bots = false, -- the server slip step above already lands on bots
			delay = function(ctx) return launchDelayOn(ctx.casterKart) end,
			awaitTarget = CONFIG.HoldSeconds,
			ball = true, size = Vector3.new(1.8, 1.8, 1.8), color = SLIME_GREEN,
			speed = CONFIG.ProjectileSpeed, accel = CONFIG.ProjectileAccel, maxSpeed = CONFIG.ProjectileMaxSpeed,
			homing = false, hitRadius = 4, blastRadius = 6,
			maxFlightSec = CONFIG.MaxFlightSeconds,
			projVfx = "Slime Start", hitVfx = "Slime Squirt",
			skin = function(skinId: string?)
				return { color = lookFor(skinId).Main, tint = rigTint(skinId) }
			end,
			onHit = { { kind = "slip", steer = CONFIG.SlimeSteerFactor, wander = CONFIG.SlimeWanderRad,
				cap = CONFIG.SlimeSpeedCap, duration = CONFIG.OverlayDuration } },
		},
	},

	-- resolve victim same way the projectile does (forced victim, else nearest) so drip rides the right kart
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?, ctx: any)
		local activator = kartModel or Karts.findByOwner(ownerId)
		if not activator then return end

		local skinId = Karts.getSkin(activator, "SlimeThrow")
		local look = lookFor(skinId)
		HandProp.windup(ownerId, ACTION, heldSlime(skinId), windupOn(activator))

		-- The projectile step launches at the same delay (step.delay resolves the same way).
		task.delay(launchDelayOn(activator), function()
			if not activator.Parent then return end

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
				-- Hold for a target the same way the steps do (their awaitTarget), so the drip, the
				-- splat sound and the victim overlay ride the racer the throw actually went to
				-- instead of giving up on the tick the arm came down.
				local deadline = os.clock() + CONFIG.HoldSeconds
				repeat
					local nearest = Karts.findNearestOpponent(activator, ownerId, CONFIG.Range)
					targetKart = if nearest then nearest.kart else nil
					if targetKart or not activator.Parent then break end
					task.wait(0.1)
				until os.clock() >= deadline
			end
			local targetBody = Karts.getBody(targetKart)
			if not targetKart or not targetBody then return end

			-- Land the drip/splat/overlay when the ball does (capped by the step's maxFlightSec).
			local flight = if casterBody
				then math.min(Runtime.timeToTravel(
					(targetBody.Position - casterBody.Position).Magnitude,
					CONFIG.ProjectileSpeed, CONFIG.ProjectileAccel, CONFIG.ProjectileMaxSpeed),
					CONFIG.MaxFlightSeconds)
				else CONFIG.MaxFlightSeconds * 0.5
			task.delay(flight, function()
				if not (targetKart.Parent and targetBody.Parent) then return end
				-- Same gate as the slip step, so a racer who jumped the throw doesn't wear the splat.
				if Karts.airHeight(targetKart) > Karts.AIR_DODGE_STUDS then return end
				attachDrip(targetKart, targetBody, CONFIG.OverlayDuration, look)
				Assets.playSoundWithFallback("SlimeThrow", "Splat", targetBody, 0.85, CONFIG.SplatSoundId, 0.85)
				local targetUserId = targetKart:GetAttribute("OwnerUserId")
				if typeof(targetUserId) == "number" then
					drawVictimOverlay(targetUserId, look)
				end
			end)
		end)
	end,

	-- Mirror the real cast: the driver cocks back with the gob in hand through the windup, then the
	-- authored Slime Start rig at the throw, a gob arcing at the viewer, then the Slime Squirt
	-- impact rig where it lands, with both sounds. The windup doubles as the camera's pull-back
	-- window (CAMERA.SlimeThrow): PreviewKit clamps a camera-aimed shot against the lens position
	-- AT LAUNCH, so throwing early would size the arc to the old, closer camera and land short.
	Preview = function(kart, kit, ctx)
		local skinId = Karts.getSkin(kart, "SlimeThrow")
		local look, tint = lookFor(skinId), rigTint(skinId)
		kit.driverAction(ACTION, DriverActionConfig.holdFrameFor(ACTION))
		kit.handProp(heldSlime(skinId), PREVIEW_LAUNCH_DELAY)
		kit.after(PREVIEW_LAUNCH_DELAY, function()
			kit.sound("Throw", 0.7)
			kit.vfx("Slime Start", "front", 0.7, nil, nil, tint)
			-- dist is deliberately long: the clamp lands it in FRONT of the lens at any camera
			-- distance, so it reads as "thrown at you" instead of sailing past.
			local dest, flight = kit.projectile(look.Main, {
				size = Vector3.new(1.8, 1.8, 1.8),
				dist = 38,
				dur = PREVIEW_THROW_DUR,
				boom = 0, -- the authored Squirt below IS the impact
			})
			task.delay(flight, function()
				if not kit.vfxAt("Slime Squirt", CFrame.new(dest), 1.4, nil, tint) then
					kit.burst(look.Main, 16, { up = 3 })
					kit.ring(look.Dark, 0.5, 7, 0.5)
				end
				kit.sound("Splat", 0.85)
				-- The payoff: the same lens splat a real victim gets. Shorter than the in-race 3s
				-- so it clears before the preview ends and hands the garage HUD back.
				drawSlimeOverlay(PREVIEW_SPLAT_DUR, look)
			end)
		end)
	end,
})
