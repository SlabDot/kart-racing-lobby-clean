--!strict
--@title: Abilities.TNTDrop
-- Stays imperative: a flown projectile that detonates on contact — no primitive expresses it.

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
	LaunchAheadStuds = 5,
	LaunchUpStuds = 3,
	-- Thrown flat out over the road at well above racing pace (the thrower's own speed is added on
	-- top), so the crate outruns the pack and lands ahead of whoever is in front rather than under
	-- the caster. Gravity is the ability's real range knob: these values arc it ~100 studs out.
	ThrowSpeedStudsSec = 150,
	ThrowUpStudsSec = 32,
	GravityStudsSec2 = 110,
	MaxFlightSeconds = 2.5,
	KartHitStuds = 6,
	SpinRateRadSec = math.rad(720),
	LaunchDelay = 0, -- derived below: the PREVIEW launch beat (see PREVIEW_LAUNCH_DELAY)
	TossSeconds = 0.35,
	TossArcStuds = 4,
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
-- The in-race throw has NO windup: the crate leaves on the swing itself (HandProp.windup with a zero
-- hold returns the clip's release lag as the launch beat). The garage preview still winds up for as
-- long as the raise takes, so the showroom plays the whole arm clip instead of snapping. Read only by
-- the preview camera (AbilityPreviews) — the cast times off HandProp's return.
local PREVIEW_LAUNCH_DELAY = DriverActionConfig.holdFrameFor(ACTION) + DriverActionConfig.releaseFor(ACTION)
CONFIG.LaunchDelay = PREVIEW_LAUNCH_DELAY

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
-- cube only where the asset is missing. Billboards/audio stripped — it's not armed yet.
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

-- Parabolic hop from the thrower's hand to a fixed landing spot. Garage preview only: the live throw
-- is a real ballistic flight with no known landing point (flyUntilImpact).
local function tossArc(container: Model, fromCF: CFrame, toCF: CFrame, seconds: number)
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

-- Kart forward is body-local -X (-RightVector); LookVector is its SIDE. Flattened, so a throw off a
-- ramp still goes down the road instead of into the sky or the tarmac.
local function forwardOf(cf: CFrame): Vector3
	local fwd = cf:VectorToWorldSpace(Vector3.new(-1, 0, 0))
	local flat = Vector3.new(fwd.X, 0, fwd.Z)
	return if flat.Magnitude > 1e-3 then flat.Unit else fwd
end

-- Ballistic flight, stepped per frame and detonated on the first contact: world geometry by raycast,
-- racers by proximity. The whole match scene is excluded from the raycast so the crate flies through
-- the caster's own kart and every VFX carrier — karts are hit through Karts.opponents instead, which
-- already drops the caster, their allies and anyone shielded.
--
-- Runs on every client off the same launch pose, so the arc is the same everywhere; the damage it
-- deals is still resolved per-victim (Traps.applyLocalAoE).
local function flyUntilImpact(
	ownerId: number,
	container: Model,
	startPos: Vector3,
	baseRot: CFrame,
	velocity: Vector3,
	onImpact: (pos: Vector3) -> ()
)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.IgnoreWater = true
	local sceneRoot = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	params.FilterDescendantsInstances = if sceneRoot then { sceneRoot } else {}

	local spinAxis = velocity.Unit:Cross(Vector3.yAxis)
	if spinAxis.Magnitude < 1e-3 then spinAxis = Vector3.xAxis end
	spinAxis = spinAxis.Unit

	task.spawn(function()
		local pos, vel, t = startPos, velocity, 0
		while container.Parent and t < CONFIG.MaxFlightSeconds do
			local dt = RunService.Heartbeat:Wait()
			t += dt
			vel -= Vector3.new(0, CONFIG.GravityStudsSec2 * dt, 0)
			local step = vel * dt
			local hit = workspace:Raycast(pos, step, params)
			local impact = if hit then hit.Position else nil
			pos += step
			if not impact then
				for _, opp in Karts.opponents(ownerId) do
					if (opp.pos - pos).Magnitude <= CONFIG.KartHitStuds then
						impact = pos
						break
					end
				end
			end
			container:PivotTo(CFrame.fromAxisAngle(spinAxis, t * CONFIG.SpinRateRadSec) * baseRot + (impact or pos))
			if impact then
				onImpact(impact)
				return
			end
		end
		if container.Parent then
			onImpact(pos)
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
	Description = "Throws a bomb at the racers ahead, exploding on impact and sending them flying.",
	Cooldown = 15.0,
	Shape = "trap",

	Config = CONFIG,

	-- Held still through windup + toss + boom; slight angle so the throw reads.
	PreviewInfo = function()
		return { hold = true, dur = PREVIEW_LAUNCH_DELAY + CONFIG.TossSeconds + 0.75, yaw = 25 }
	end,

	-- Resting piece: the driver raises the bomb and PARKS there, so selecting the ability shows what
	-- you get without playing the whole throw. Every other ability wears its gear (balloons, magnet,
	-- gunner) — a bomb has nowhere to sit on the kart, so the hand is the mount.
	--
	-- driverActionHold parks the overlay in its hold window instead of releasing it. The prop takes no duration: the
	-- piece's lifetime belongs to AbilityPreviews.clearShowpiece, and the watcher below stops the clip
	-- when that destroys it.
	ShowPiece = {
		build = function(kart: Model, kit: any): Instance?
			return HandProp.showpiece(kit, heldCrate(Karts.getSkin(kart, ABILITY_ID)), ACTION, kart)
		end,
	},

	Preview = function(kart, kit, ctx)
		-- Mirror the real cast: crate in hand through the windup, thrown out past the kart's nose
		-- (tossArc), then BOOM the instant it lands, with the camera jolt (CAMERA.TNTDrop).
		-- The HELD prop is the only asset here the kit can't resolve for us (kit.dropModel/vfxAt/sound
		-- read the kart's Skin_ attribute themselves), so it takes the skin explicitly -- without it
		-- previewing a skin showed its art everywhere EXCEPT the bomb in the driver's hand.
		local skinId = Karts.getSkin(kart, ABILITY_ID)
		kit.driverAction(ACTION, DriverActionConfig.holdFrameFor(ACTION))
		kit.handProp(heldCrate(skinId), PREVIEW_LAUNCH_DELAY)

		kit.after(PREVIEW_LAUNCH_DELAY, function()
			local bomb = kit.dropModel("Models/DefaultTNT", "kartfront", CONFIG.TossSeconds + 0.2, 10)
			if bomb then
				-- Throw FROM the hand that held the mini crate (right on the garage rig); dropModel
				-- parks it at the landing spot, so tossArc's immediate re-pivot avoids a one-frame flash.
				-- Spun 180: dropModel aims a model's LookVector at the camera, but the Time Bomb's clock
				-- reads off its BACK, so without this the throw films the bomb's backside.
				local land = bomb:GetPivot() * CFrame.Angles(0, math.pi, 0)
				local rig = kit.driver()
				local grip = if rig then HandProp.gripCFrame(rig, HandProp.handFor(kart)) else nil
				local start = if grip
					then CFrame.new(grip.Position) * land.Rotation
					else kart:GetPivot() * CFrame.new(0, 2.5, 0)
				tossArc(bomb, start, land, CONFIG.TossSeconds)
			end

			kit.after(CONFIG.TossSeconds, function()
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
		local launchAt = HandProp.windup(ownerId, ACTION, heldCrate(skinId), 0)

		task.delay(launchAt, function()
			if not kart.Parent then return end
			local liveBody = Karts.getBody(kart)
			if not liveBody then return end

			-- Aim taken at release, not at cast, so the crate follows where the kart is pointing NOW.
			local aimCF = Karts.getCFrame(kart) or liveBody.CFrame
			local heading = forwardOf(aimCF)
			local origin = (Karts.getPos(kart) or liveBody.Position)
				+ heading * CONFIG.LaunchAheadStuds
				+ Vector3.new(0, CONFIG.LaunchUpStuds, 0)
			local prop = Traps.loadProp(ABILITY_ID, "Models/DefaultTNT", CFrame.new(origin) * aimCF.Rotation, buildProceduralCrate, skinId)

			-- The thrower's own pace rides on the throw, or a crate hurled at racing speed lands level
			-- with the kart that threw it instead of ahead of the pack.
			local velocity = heading * (CONFIG.ThrowSpeedStudsSec + math.max(Karts.getSpeed(kart), 0))
				+ Vector3.new(0, CONFIG.ThrowUpStudsSec, 0)

			flyUntilImpact(ownerId, prop.container, origin, aimCF.Rotation, velocity, function(detonationPos)
				if prop.container.Parent then prop.container:Destroy() end
				playDetonationVFX(detonationPos, skinId)
				Traps.applyLocalAoE(ownerId, detonationPos, CONFIG.ExplosionRadiusStuds, function(victimKart)
					blastKart(victimKart, detonationPos)
					ActionFeed.report(ownerId, victimKart:GetAttribute("OwnerUserId"), ABILITY_ID)
				end)
			end)
		end)
	end,
})
