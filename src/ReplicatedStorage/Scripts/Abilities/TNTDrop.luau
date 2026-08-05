--!strict
--@title: Abilities.TNTDrop
-- Stays imperative: timed positional AoE (snapshot blast radius on fuse end) — no primitive expresses it.

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local HandProp = require(script.Parent.Util:WaitForChild("HandProp"))
local DriverActionConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("DriverActionConfig"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local ActionFeed = require(script.Parent.Parent:WaitForChild("ActionFeed"))

local ABILITY_ID = "TNTDrop"
local ACTION = "OverhandThrow"
local CONFIG = {
	DropBehindStuds = 8,
	DropLiftStuds = 1,
	-- Crate sits in the driver's hand while the arm overlay winds up, then lobs behind.
	HoldSeconds = 3.0,
	LaunchDelay = 0, -- derived below: the PREVIEW launch beat (see PREVIEW_LAUNCH_DELAY)
	TossSeconds = 0.35,
	TossArcStuds = 4,
	FuseSeconds = 2.0,
	HeldMaxStuds = 1.2, -- longest edge of the bomb in the driver's hand, whatever size the skin's art is
	ExplosionRadiusStuds = 32,
	ExplosionPeakStuds = 34,
	BoomColor = Color3.fromRGB(255, 140, 30),
	BoomCore = Color3.fromRGB(255, 90, 30),
	BlastFlingOutStudsSec = 48,
	BlastFlingUpStudsSec = 58,
	TumbleSpinRate = math.rad(540),
	TumbleSeconds = 1.5,
	FallbackBoomId = "rbxassetid://138081500",
}
-- The garage preview does NOT hold. HoldSeconds buys a racer time to see the bomb coming; in the
-- showroom it just parks the driver mid-raise for three seconds with nothing happening. Winding up
-- for exactly as long as the raise takes plays the clip through and releases straight into the
-- throw. CONFIG.LaunchDelay is read only by the preview camera (AbilityPreviews), so the
-- choreography follows this without a second knob; the in-race cast times off launchDelayOn below.
local PREVIEW_LAUNCH_DELAY = DriverActionConfig.holdFrameFor(ACTION) + DriverActionConfig.releaseFor(ACTION)
CONFIG.LaunchDelay = PREVIEW_LAUNCH_DELAY

-- Per-caster hold: a kart with no throw clip (Skate, Tank) has no arm swing for the hold to cover,
-- so it drops on the cast instead of sitting on a pose that never plays. Everyone else is unchanged.
local function holdOn(kart: Model?): number
	return DriverActionConfig.windupFor(kart and kart.Name, ACTION, CONFIG.HoldSeconds)
end
local function launchDelayOn(kart: Model?): number
	return holdOn(kart) + DriverActionConfig.releaseFor(ACTION)
end

local function buildProceduralCrate(placeCFrame: CFrame): (Model, BasePart)
	local container = Instance.new("Model")
	container.Name = "TNTCrate"
	local crate = Instance.new("Part")
	crate.Name = "Body"
	crate.Size = Vector3.new(4, 4, 4)
	crate.Anchored = true
	crate.CanCollide = false
	crate.CanQuery = false
	crate.Material = Enum.Material.WoodPlanks
	crate.Color = Color3.fromRGB(170, 40, 30)
	crate.CFrame = placeCFrame
	crate.Parent = container
	container.PrimaryPart = crate
	for _, axisCF in {
		CFrame.new(0, 0, 2.01),
		CFrame.new(0, 0, -2.01),
		CFrame.new(2.01, 0, 0) * CFrame.Angles(0, math.rad(90), 0),
		CFrame.new(-2.01, 0, 0) * CFrame.Angles(0, math.rad(90), 0),
	} do
		local stripe = Instance.new("Part")
		stripe.Size = Vector3.new(4, 0.6, 0.05)
		stripe.Anchored = true
		stripe.CanCollide = false
		stripe.CanQuery = false
		stripe.Material = Enum.Material.SmoothPlastic
		stripe.Color = Color3.fromRGB(20, 20, 20)
		stripe.CFrame = crate.CFrame * axisCF
		stripe.Parent = container
	end
	local billboard = Instance.new("BillboardGui")
	billboard.Size = UDim2.new(0, 80, 0, 30)
	billboard.StudsOffset = Vector3.new(0, 3, 0)
	billboard.AlwaysOnTop = true
	billboard.Parent = crate
	local label = Instance.new("TextLabel")
	label.Name = "FuseLabel"
	label.Size = UDim2.new(1, 0, 1, 0)
	label.BackgroundColor3 = Color3.fromRGB(120, 30, 25)
	label.BackgroundTransparency = 0.2
	label.TextColor3 = Color3.fromRGB(255, 230, 80)
	label.TextScaled = true
	label.Font = Enum.Font.GothamBlack
	label.Text = "TNT"
	label.Parent = billboard
	return container, crate
end

-- The REAL crate model (scaled to hand size) so the held prop matches what gets thrown; bare
-- cube only where the asset is missing. Fuse label/audio stripped — it's not armed yet.
local function heldCrate(skinId: string?): PVInstance
	local m = Assets.get(ABILITY_ID, "Models/DefaultTNT", skinId)
	if m and m:IsA("Model") then
		-- Fit the LONGEST edge to HeldMaxStuds instead of applying a fixed scale. ScaleTo is absolute
		-- against the model's AUTHORED size, so `ScaleTo(0.4)` on art that was already resized down in
		-- Studio (Time Bomb ships at Scale 0.065) is a 6x ENLARGEMENT, not a shrink — it filled the
		-- screen in the driver's hand while the thrown copy, which is never scaled, looked right.
		pcall(function()
			local ext = m:GetExtentsSize()
			local longest = math.max(ext.X, ext.Y, ext.Z)
			if longest > 0 then
				m:ScaleTo(m:GetScale() * (CONFIG.HeldMaxStuds / longest))
			end
		end)
		for _, d in m:GetDescendants() do
			if d:IsA("BillboardGui") or d:IsA("Sound") then
				d:Destroy()
			end
		end
		-- A skin's own screen (the Time Bomb's clock panel) survives the strip and reads as the armed
		-- time in the driver's hand, so it must not sit on whatever the art was authored with.
		local lbl = m:FindFirstChild("FuseLabel", true)
		if lbl and lbl:IsA("TextLabel") then
			lbl.Text = string.format("%.1f", CONFIG.FuseSeconds)
		end
		return m
	end
	if m then m:Destroy() end
	local crate = Instance.new("Part")
	crate.Name = "HeldTNT"
	crate.Size = Vector3.new(1.6, 1.6, 1.6)
	crate.Material = Enum.Material.WoodPlanks
	crate.Color = Color3.fromRGB(170, 40, 30)
	return crate
end

-- Parabolic hop from the thrower's hand to the drop point; the fuse wobble starts on landing.
local function tossArc(container: Model, fromCF: CFrame, toCF: CFrame, seconds: number, onLand: () -> ())
	container:PivotTo(fromCF)
	task.spawn(function()
		local t = 0
		while container.Parent and t < seconds do
			t += task.wait()
			local a = math.clamp(t / seconds, 0, 1)
			container:PivotTo(fromCF:Lerp(toCF, a) + Vector3.new(0, math.sin(a * math.pi) * CONFIG.TossArcStuds, 0))
		end
		if container.Parent then
			container:PivotTo(toCF)
			onLand()
		end
	end)
end

-- victim-authoritative
local function blastKart(kart: Model, detonationPos: Vector3)
	local body = Karts.getBody(kart)
	if not body then return end
	local away = (Karts.getPos(kart) or body.Position) - detonationPos
	local flat = Vector3.new(away.X, 0, away.Z)
	if flat.Magnitude < 1e-3 then flat = -(Karts.getCFrame(kart) or body.CFrame).RightVector end
	Effects.fling(kart, flat, CONFIG.BlastFlingOutStudsSec, CONFIG.BlastFlingUpStudsSec)
	Effects.tumble(kart, CONFIG.TumbleSpinRate, CONFIG.TumbleSeconds)
end

-- Fuse jitter: wobble + hop that speed up as the fuse runs down. Shared by the live crate and the
-- garage preview so the two can't drift apart.
local function crateWobbleCF(t: number, fuseSeconds: number): CFrame
	local frac = math.clamp(t / fuseSeconds, 0, 1)
	local wob = math.sin(t * (10 + frac * 35)) * math.rad(3 + frac * 12)
	local hop = math.abs(math.sin(t * (7 + frac * 22))) * frac * 0.7
	return CFrame.new(0, hop, 0) * CFrame.Angles(wob * 0.4, wob, wob * 0.6)
end

local FUSE_HOT = Color3.fromRGB(255, 40, 30) -- what the readout flashes toward on each tick

-- Countdown readout driver, or nil if this crate has none. Both the procedural crate's billboard and
-- the Time Bomb skin's clock panel name their label "FuseLabel", so either lands here. Returns a
-- per-frame fn so the live fuse and the garage preview animate identically off their own clocks.
--
-- Rests on the label's AUTHORED colour and the screen's authored Brightness rather than fixed values:
-- a skin's panel keeps its own palette and just runs hotter as the fuse burns down.
local function fuseReadout(container: Instance, fuseSeconds: number): ((remaining: number) -> ())?
	local found = container:FindFirstChild("FuseLabel", true)
	if not (found and found:IsA("TextLabel")) then
		return nil
	end
	local label = found :: TextLabel
	local baseColor = label.TextColor3
	local screen = label:FindFirstAncestorOfClass("SurfaceGui")
	local baseBrightness = if screen then screen.Brightness else 1
	return function(remaining: number)
		if not label.Parent then
			return
		end
		local tick = 1 - (remaining % 1) -- ramps 0 -> 1 across each second, 1 AT the tick
		local spent = 1 - math.clamp(remaining / fuseSeconds, 0, 1)
		label.Text = if remaining < 1 then string.format("%.1f", remaining) else tostring(math.ceil(remaining))
		label.TextColor3 = baseColor:Lerp(FUSE_HOT, tick)
		-- Visible, not TextTransparency: the panel's outline is a UIStroke, which keeps drawing over
		-- transparent text and would blink a black silhouette instead of going dark.
		label.Visible = tick <= 1 - (0.07 + spent * 0.08)
		if screen then
			screen.Brightness = baseBrightness * (1 + tick ^ 3 * (0.5 + spent * 2))
		end
	end
end

local function animateCrate(container: Model, body: BasePart, fuseSeconds: number, allowSwell: boolean)
	local tick = fuseReadout(container, fuseSeconds)
	task.spawn(function()
		local baseCF = body.CFrame
		local baseSize = body.Size
		local t = 0
		while container.Parent and body.Parent and t < fuseSeconds do
			local dt = task.wait()
			t += dt
			container:PivotTo(baseCF * crateWobbleCF(t, fuseSeconds))
			local frac = math.clamp(t / fuseSeconds, 0, 1)
			if allowSwell and frac > 0.75 then
				body.Size = baseSize * (1 + (frac - 0.75) / 0.25 * 0.5)
			end
			if tick then
				tick(math.max(0, fuseSeconds - t))
			end
		end
	end)
end

local function playDetonationVFX(detonationPos: Vector3, skinId: string?)
	local detonationCF = CFrame.new(detonationPos)
	-- Positional anchor in the viewer's match scene: hosts the boom sound (2D if parented to a folder)
	-- and the fallback smoke Attachment (can't emit off a folder), and keeps both off the workspace root.
	local anchor = Instance.new("Part")
	anchor.Transparency = 1
	anchor.Size = Vector3.one
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.CFrame = detonationCF
	anchor.Parent = MatchScene.localVfxParent()
	Debris:AddItem(anchor, 3)

	-- Explosion is an Attachment (burst emitters) — burstVFX hosts it on a temp part + fires every
	-- EmitCount. spawnVFX would parent the Attachment straight to a folder, where it can't emit.
	if not Assets.burstVFX(ABILITY_ID, "Explosion", detonationCF, skinId) then
		VFX.burstSphere(detonationPos, CONFIG.BoomColor, 1, CONFIG.ExplosionPeakStuds, 0.4)
		VFX.burstRing(detonationPos, CONFIG.BoomCore, 2, CONFIG.ExplosionPeakStuds * 1.3, 0.55)
		local debrisAtt = Instance.new("Attachment")
		debrisAtt.Parent = anchor
		local pe = Instance.new("ParticleEmitter")
		pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
		pe.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(80, 60, 50)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(40, 30, 25)),
		})
		pe.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.1),
			NumberSequenceKeypoint.new(1, 1),
		})
		pe.Lifetime = NumberRange.new(0.6, 1.2)
		pe.Rate = 0
		pe.Size = NumberSequence.new(0.6, 1.8)
		pe.Speed = NumberRange.new(12, 22)
		pe.SpreadAngle = Vector2.new(180, 180)
		pe.Acceleration = Vector3.new(0, -40, 0)
		pe.Rotation = NumberRange.new(0, 360)
		pe.Parent = debrisAtt
		pe:Emit(40)
		Debris:AddItem(debrisAtt, 2)
	end
	Assets.playSoundWithFallback(ABILITY_ID, "Boom", anchor, 1.0, CONFIG.FallbackBoomId, 1.0, skinId)
end

return Runtime.compile({
	Id = "TNTDrop",
	Name = "TNT Drop",
	Icon = "💣",
	Image = "rbxassetid://74128411656261",
	Description = "Drops a TNT crate. On 3-2-1 it YEETs anyone near it sky-high.",
	Cooldown = 6.0,
	Shape = "trap",

	Config = CONFIG,

	-- Held still through windup + toss + fuse + boom; slight angle so the throw reads.
	PreviewInfo = function()
		return { hold = true, dur = PREVIEW_LAUNCH_DELAY + CONFIG.TossSeconds + CONFIG.FuseSeconds + 0.75, yaw = 25 }
	end,

	-- Resting piece: the driver raises the bomb and PARKS there, so selecting the ability shows what
	-- you get without playing the whole throw. Every other ability wears its gear (balloons, magnet,
	-- gunner) — a bomb has nowhere to sit on the kart, so the hand is the mount.
	--
	-- driverActionHold parks the overlay in its hold window instead of releasing it, which is the same
	-- "arm up" segment the real cast loops through during the windup. The prop takes no duration: the
	-- piece's lifetime belongs to AbilityPreviews.clearShowpiece, and the watcher below stops the clip
	-- when that destroys it.
	ShowPiece = {
		build = function(kart: Model, kit: any): Instance?
			return HandProp.showpiece(kit, heldCrate(Karts.getSkin(kart, ABILITY_ID)), ACTION, kart)
		end,
	},

	Preview = function(kart, kit, ctx)
		-- Mirror the real cast: crate in hand through the windup, lobbed out toward the camera
		-- (tossArc), fuse wobble (crateWobbleCF), then BOOM with the camera jolt (CAMERA.TNTDrop).
		-- The HELD prop is the only asset here the kit can't resolve for us (kit.dropModel/vfxAt/sound
		-- read the kart's Skin_ attribute themselves), so it takes the skin explicitly -- without it
		-- previewing a skin showed its art everywhere EXCEPT the bomb in the driver's hand.
		local skinId = Karts.getSkin(kart, ABILITY_ID)
		kit.driverAction(ACTION, DriverActionConfig.holdFrameFor(ACTION))
		kit.handProp(heldCrate(skinId), PREVIEW_LAUNCH_DELAY)

		kit.after(PREVIEW_LAUNCH_DELAY, function()
			local life = CONFIG.TossSeconds + CONFIG.FuseSeconds + 0.2
			local bomb = kit.dropModel("Models/DefaultTNT", "kartfront", life, 10)
			if bomb then
				-- Throw FROM the hand that held the mini crate (right on the garage rig); dropModel
				-- parks it at the landing spot, so tossArc's immediate re-pivot avoids a one-frame flash.
				-- Spun 180: dropModel aims a model's LookVector at the camera, but the Time Bomb's clock
				-- reads off its BACK, so without this the fuse close-up films the bomb's backside.
				-- Preview only — the in-race drop keeps the back mount's authored facing.
				local land = bomb:GetPivot() * CFrame.Angles(0, math.pi, 0)
				local rig = kit.driver()
				local grip = if rig then HandProp.gripCFrame(rig, HandProp.handFor(kart)) else nil
				local start = if grip
					then CFrame.new(grip.Position) * land.Rotation
					else kart:GetPivot() * CFrame.new(0, 2.5, 0)
				tossArc(bomb, start, land, CONFIG.TossSeconds, function()
					local tick = fuseReadout(bomb, CONFIG.FuseSeconds)
					local t0 = os.clock()
					local conn: RBXScriptConnection
					conn = RunService.RenderStepped:Connect(function()
						local f = os.clock() - t0
						if not bomb.Parent or f >= CONFIG.FuseSeconds then
							conn:Disconnect()
							return
						end
						bomb:PivotTo(land * crateWobbleCF(f, CONFIG.FuseSeconds))
						if tick then
							tick(CONFIG.FuseSeconds - f)
						end
					end)
				end)
			end

			kit.after(CONFIG.TossSeconds + CONFIG.FuseSeconds, function()
				local at = if bomb and bomb.Parent then bomb:GetPivot() else kart:GetPivot()
				if not kit.vfxAt("Explosion", at) then
					kit.burst(CONFIG.BoomColor, 30, { at = at.Position, size = 3, speedMin = 18, speedMax = 30 })
				end
				kit.sound("Boom", 1.0)
			end)
		end)
	end,

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local skinId = Karts.getSkin(kart, ABILITY_ID)
		HandProp.windup(ownerId, ACTION, heldCrate(skinId), holdOn(kart))

		task.delay(launchDelayOn(kart), function()
			if not kart.Parent then return end
			local liveBody = Karts.getBody(kart)
			if not liveBody then return end

			-- Placement computed at release, not cast, so the crate lands behind where the kart IS.
			local placeCFrame = Traps.placementBehind(liveBody, CONFIG.DropBehindStuds, -CONFIG.DropLiftStuds, kart, ABILITY_ID)
			local prop = Traps.loadProp(ABILITY_ID, "Models/DefaultTNT", placeCFrame, buildProceduralCrate, skinId)

			-- Thrown FROM the hand that held it, or the arc starts on the wrong side of the driver.
			local rider = Karts.getRiderCharacter(ownerId)
			local grip = if rider then HandProp.gripCFrame(rider, HandProp.handFor(kart)) else nil
			local fromCF = if grip
				then CFrame.new(grip.Position) * placeCFrame.Rotation
				else liveBody.CFrame * CFrame.new(0, 2, 0)
			tossArc(prop.container, fromCF, placeCFrame, CONFIG.TossSeconds, function()
				animateCrate(prop.container, prop.trigger, CONFIG.FuseSeconds, not prop.fromAsset)
			end)

			Traps.fuse(prop.container, prop.trigger, CONFIG.TossSeconds + CONFIG.FuseSeconds, function(detonationPos)
				playDetonationVFX(detonationPos, skinId)
				Traps.applyLocalAoE(ownerId, detonationPos, CONFIG.ExplosionRadiusStuds, function(victimKart)
					blastKart(victimKart, detonationPos)
					ActionFeed.report(ownerId, victimKart:GetAttribute("OwnerUserId"), ABILITY_ID)
				end)
			end)
		end)
	end,
})
