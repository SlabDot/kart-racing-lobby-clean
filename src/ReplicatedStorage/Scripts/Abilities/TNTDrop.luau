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
local Targeting = require(script.Parent.Util:WaitForChild("Targeting"))
local Threat = require(script.Parent.Util:WaitForChild("Threat"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local KartDamage = require(script.Parent.Util:WaitForChild("KartDamage"))
local HandProp = require(script.Parent.Util:WaitForChild("HandProp"))
local DriverActionConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("DriverActionConfig"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local ActionFeed = require(script.Parent.Parent:WaitForChild("ActionFeed"))

local ABILITY_ID = "TNTDrop"
local ACTION = "OverhandThrow"
local CONFIG = {
	-- Kart HP at the centre of the blast; the rim of the radius takes 35% of it.
	BlastDamage = 40,
	LaunchAheadStuds = 5,
	LaunchUpStuds = 3,
	-- RELATIVE throw speed: how much faster than the KART the crate leaves the hand. The kart's own
	-- velocity is added as a VECTOR (aimVelocity solves in the kart's frame), never baked into this
	-- magnitude -- a crate leaving a kart doing 130 forward is still doing 130 forward whichever way
	-- the arm swings, so an over-the-shoulder throw comes out drifting slowly forward while its target
	-- drives into it, and a forward throw still outruns the pack. Baking it in would have a rear throw
	-- flying backwards at 205 studs/s, which is not a thing an arm can do.
	ThrowSpeedStudsSec = 75,
	-- Unaimed lob only. An aimed throw solves its own vertical leg.
	ThrowUpStudsSec = 48,
	GravityStudsSec2 = 80,
	MaxFlightSeconds = 4.0,
	-- Contact is dead for this long after release, so a throw made alongside somebody still leaves the
	-- hand and reads as thrown instead of going off across the caster's own bonnet.
	ArmAfterSeconds = 0.15,
	-- THE ARC IS SOLVED BY PICKING A FLIGHT TIME; the vertical leg falls out of it. Clamping that leg
	-- instead is what used to send the crate climbing away to pop in mid-air: on the terminal approach
	-- the right answer is a dive, and a +26 studs/s floor turned every one of those frames into a
	-- fresh launch. Floor the TIME and the arc stays an arc without ever fighting the descent.
	MinAirSeconds = 0.55,
	-- Ceiling on the solved arc, and with it the throw's real reach: the target carries the pace the
	-- crate inherited, so only ThrowSpeedStudsSec closes the gap and 1.7s buys ~130 studs of lead.
	-- AutoAimRangeStuds is held to the same number -- a lock the arc cannot reach is a promise the
	-- ability breaks, and the old 320 locked karts the crate then landed 90 studs short of.
	MaxAimSeconds = 1.7,
	-- The in-flight re-solve's floor. Small, so a crate already above its target drops onto it.
	HomingMinSeconds = 0.12,
	-- AUTO-AIM, ALL ROUND. Free-aiming a lobbed arc at a kart doing 130 studs/s is not a skill anyone
	-- can learn, and this is the starter ability -- so there is no cone to line up. Anyone within range
	-- is a target, ahead, alongside or on your tail, and the throw solves onto where they WILL be
	-- (aimVelocity) then keeps correcting in flight (HomingRate). No one in range = a plain arc forward.
	AutoAimRangeStuds = 130,
	-- Studs of score penalty per degree off the nose. Only a tie-break: distance decides the lock, and
	-- this just means a dead heat throws at the car ahead rather than the one beside you.
	AimAngleWeightStuds = 0.25,
	-- How fast the crate's velocity is pulled back onto the intercept, per second. High enough to catch
	-- a kart that swerves, slow enough that the flight still reads as a thrown object rather than a
	-- tracking missile.
	HomingRate = 5.0,
	-- THE CATCH RADIUS -- what counts as contact. A kart is wider than 6 studs, so a tight radius let the
	-- crate pass THROUGH one and register nothing; at 150+ studs/s the flight steps ~2.5 studs a frame,
	-- and a near miss was the normal outcome.
	--
	-- Sized for the DISAGREEMENT, not for the kart. The client draws the crate off its own copy of where
	-- the karts are and the server decides the damage off its sim, and at racing pace those two are
	-- several studs apart before any latency -- so a radius cut to a kart's half-length lands hits the
	-- thrower never saw and misses ones they watched connect. The slack is what makes the two agree.
	KartHitStuds = 28,
	SpinRateRadSec = math.rad(720),
	LaunchDelay = 0, -- derived below: the PREVIEW launch beat (see PREVIEW_LAUNCH_DELAY)
	TossSeconds = 0.35,
	TossArcStuds = 4,
	HeldMaxStuds = 1.2, -- longest edge of the bomb in the driver's hand, whatever size the skin's art is
	-- Same reasoning as the catch radius: a blast this wide forgives the studs of drift between the
	-- picture and the damage, so the bang that goes off next to a kart on screen is the one that
	-- moves it.
	ExplosionRadiusStuds = 52,
	ExplosionPeakStuds = 54,
	BoomColor = Color3.fromRGB(255, 140, 30),
	BoomCore = Color3.fromRGB(255, 90, 30),
	-- A POP, NOT A LAUNCH. The blast lifts the kart off the road and drops the pace for a moment; it
	-- never spins the heading. Any rotation at all costs the victim their line for the whole landing,
	-- which read as far more punishing than the hit was worth.
	BlastFlingOutStudsSec = 16,
	BlastFlingUpStudsSec = 34,
	-- A CEILING, not a brake. Effects.slow multiplies velocity every tick, so it compounds against
	-- the integrator and parks a driving kart whatever the factor reads as -- the bomb landed as a
	-- full stop. A cap costs the victim pace and the place, never the race.
	BlastCapFactor = 0.75,
	BlastCapSeconds = 1.5,
	-- DRIFT COMBO, PAID BY THE BAR. The blast throws bomblets across the road a beat later, ONE PER
	-- DRIFT TIER held at the press: a flick of a slide buys one, a fully charged drift buys three and
	-- denies the width of the track. Tier 0 -- sliding with nothing on the bar -- is a plain bomb, so
	-- the combo is something you build rather than something you brush against.
	--
	-- Read off `ctx.act.driftTier`: the press-frame snapshot AbilityService sanitizes and then
	-- broadcasts VERBATIM to every client, so both halves branch on one identical number with no
	-- replication race between them. The `Drifting` attribute cannot do this job -- the tier is
	-- deliberately not an attribute (it rides the culled pose broadcast), so an attribute can only
	-- ever answer drift-or-not, which is the all-or-nothing payoff this replaced.
	ClusterByTier = { 1, 2, 3 },
	ClusterFuseSeconds = 0.7,
	ClusterSpreadDeg = 42,
	ClusterThrowStuds = 30,
	ClusterRadiusStuds = 34,
	ClusterPower = 0.7,
	-- CONTACT FUSE. It goes off ON the kart it clips, that frame. It used to stick and ride the victim
	-- for a burning second and a half before detonating, which put the bang somewhere down the road
	-- from the throw that earned it -- the hit did not read as a hit.
	FallbackBoomId = "rbxassetid://138081500",
}
-- SoundLibrary's "TNT Fuse", used raw until AbilityAssets/TNTDrop/Sounds/Fuse is filled in from the
-- SoundManifest entry (a skin that authors its own Fuse then overrides both).
local FALLBACK_FUSE_ID = "rbxassetid://103607738665997"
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

-- Called from the SERVER blast: Effects.* stamp attributes on the victim kart, and those replicate to
-- every sim -- the bot's, which the server runs, and each human's own.
local function blastKart(kart: Model, detonationPos: Vector3, power: number, falloff: number?)
	local body = Karts.getBody(kart)
	if not body then return end
	local away = (Karts.getPos(kart) or body.Position) - detonationPos
	local flat = Vector3.new(away.X, 0, away.Z)
	if flat.Magnitude < 1e-3 then flat = -(Karts.getCFrame(kart) or body.CFrame).RightVector end
	-- Direct Effects calls skip Runtime.applyEffect, so the victim's Toughness is applied here.
	local toughness = kart:GetAttribute("Toughness")
	local keep = if typeof(toughness) == "number" and toughness > 0 then 1 - math.clamp(toughness, 0, 0.9) else 1
	Effects.fling(kart, flat, CONFIG.BlastFlingOutStudsSec * power * keep, CONFIG.BlastFlingUpStudsSec * power * keep)
	-- A bomblet nudges; it does not land. The cap eases back toward 1 with its power rather than
	-- stacking a full parent-strength ceiling three more times across the road.
	Effects.speedCap(kart, 1 - (1 - CONFIG.BlastCapFactor) * power * keep, CONFIG.BlastCapSeconds * power * keep)
	KartDamage.hit(kart, CONFIG.BlastDamage * power * keep * (falloff or 1), flat)
end

-- Kart forward is body-local -X (-RightVector); LookVector is its SIDE. Flattened, so a throw off a
-- ramp still goes down the road instead of into the sky or the tarmac.
local function forwardOf(cf: CFrame): Vector3
	local fwd = cf:VectorToWorldSpace(Vector3.new(-1, 0, 0))
	local flat = Vector3.new(fwd.X, 0, fwd.Z)
	return if flat.Magnitude > 1e-3 then flat.Unit else fwd
end

-- The whole match scene is excluded so the crate flies through the caster's own kart and every VFX
-- carrier — karts are hit through Karts.opponents instead, which already drops the caster, their
-- allies and anyone shielded.
local function flightRaycastParams(): RaycastParams
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.IgnoreWater = true
	local sceneRoot = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	params.FilterDescendantsInstances = if sceneRoot then { sceneRoot } else {}
	return params
end

local function kartVelocity(kart: Model): Vector3
	local cf = Karts.getCFrame(kart)
	if not cf then return Vector3.zero end
	return forwardOf(cf) * Karts.getSpeed(kart)
end

local function flatUnit(v: Vector3, fallback: Vector3): Vector3
	local flat = Vector3.new(v.X, 0, v.Z)
	return if flat.Magnitude > 1e-3 then flat.Unit else fallback
end

-- The racer this throw locks AND the direction it leaves in, bots included: Karts.opponents (which
-- findAll runs on) resolves a bot's negative owner id exactly like a player's. `forward` is only the
-- fallback heading and the angle the score is measured from -- the returned heading points at whoever
-- was picked, so the launch offset and the cluster fan follow the throw instead of the bodywork.
local function lockTarget(kart: Model, forward: Vector3): (Model?, Vector3)
	local best: Model? = nil
	local bestScore = math.huge
	for _, t in Targeting.findAll(kart, {
		forwardOverride = forward,
		maxStuds = CONFIG.AutoAimRangeStuds,
	}) do
		local score = t.classification.distance
			+ math.abs(t.classification.angleDeg) * CONFIG.AimAngleWeightStuds
		if score < bestScore then
			best, bestScore = t.kart, score
		end
	end
	local from, to = Karts.getPos(kart), if best then Karts.getPos(best) else nil
	if not (best and from and to) then return nil, forward end
	return best, flatUnit(to - from, forward)
end

-- When a throw leaving at `speed` catches a target `rel` away travelling at `vel` (all flat XZ):
-- |rel + vel*t| = speed*t, a quadratic in t. Closed form, so the lead is exact rather than converged
-- -- and it needs to be, because the target carries the same pace the throw inherited and only
-- ThrowSpeedStudsSec of closing speed is left over. nil when the target simply outruns the throw.
local function interceptTime(rel: Vector3, vel: Vector3, speed: number): number?
	local a = vel:Dot(vel) - speed * speed
	local b = 2 * rel:Dot(vel)
	local c = rel:Dot(rel)
	if math.abs(a) < 1e-4 then
		return if b < -1e-4 then -c / b else nil
	end
	local disc = b * b - 4 * a * c
	if disc < 0 then return nil end
	local root = math.sqrt(disc)
	local lo = math.min((-b - root) / (2 * a), (-b + root) / (2 * a))
	local hi = math.max((-b - root) / (2 * a), (-b + root) / (2 * a))
	if lo > 1e-4 then return lo end
	return if hi > 1e-4 then hi else nil
end

-- The arc that puts the crate ON the target: intercept their travel, then take the vertical leg that
-- lands at their height after exactly that flight time. `minSeconds` is the floor on that time and is
-- the only thing shaping the arc -- MinAirSeconds at launch keeps a short throw a lob, HomingMinSeconds
-- in flight lets a crate that is already above its target dive straight down onto it.
--
-- SOLVED IN `frameVel`'s FRAME, which is what makes a throw in ANY direction physical. At launch the
-- frame is the caster's own velocity and `speed` is the relative throw speed, so the kart's pace is
-- added as a vector: forward it stacks, over the shoulder it cancels most of the throw and the crate
-- hangs on the road for the chaser, sideways it does both. In flight the frame is the world and
-- `speed` is whatever the crate itself is doing.
local function aimVelocity(
	origin: Vector3,
	target: Model,
	frameVel: Vector3,
	speed: number,
	minSeconds: number
): Vector3?
	local targetPos = Karts.getPos(target)
	if not targetPos then return nil end
	local rel = targetPos - origin
	local relFlat = Vector3.new(rel.X, 0, rel.Z)
	local tv = kartVelocity(target) - frameVel
	local relVel = Vector3.new(tv.X, 0, tv.Z)

	local flight = math.clamp(
		interceptTime(relFlat, relVel, speed) or CONFIG.MaxAimSeconds,
		minSeconds,
		CONFIG.MaxAimSeconds
	)

	local aimFlat = relFlat + relVel * flight
	local horiz = if aimFlat.Magnitude > 1e-3 then aimFlat / flight else Vector3.zero
	return frameVel + horiz + Vector3.new(0, rel.Y / flight + 0.5 * CONFIG.GravityStudsSec2 * flight, 0)
end

-- One frame of flight: gravity, then a pull back onto the locked kart's live intercept. The re-solve
-- is what makes the throw forgiving -- a target that brakes, boosts or swerves is re-led every frame
-- instead of being missed by whatever they did after the crate left the hand.
--
-- HOMING STEERS, IT NEVER RE-THROWS. Two clamps, and both are what keep this a thrown object rather
-- than a missile:
--   vertical -- the correction may lower the crate's vertical speed, never raise it. Guiding it upward
--     is guiding it back into the launch it already made, which is exactly how the old vertical clamp
--     kept it in the sky. Falling monotonically, the crate has to come down and touch something.
--   horizontal -- it may never end up travelling back along `launchDir`. A target that ends up BEHIND
--     the crate (routine on a rear throw, where the chaser overtakes it) makes the solver ask for a
--     reversal in mid-air; the crate slows and waits for them instead, which is the throw anyway.
local function stepVelocity(pos: Vector3, vel: Vector3, locked: Model?, launchDir: Vector3, dt: number): Vector3
	vel -= Vector3.new(0, CONFIG.GravityStudsSec2 * dt, 0)
	if not locked or not locked.Parent then return vel end
	local flatSpeed = Vector3.new(vel.X, 0, vel.Z).Magnitude
	local want = aimVelocity(pos, locked, Vector3.zero, flatSpeed, CONFIG.HomingMinSeconds)
	if not want then return vel end
	local steered = vel:Lerp(want, 1 - math.exp(-CONFIG.HomingRate * dt))
	local flat = Vector3.new(steered.X, 0, steered.Z)
	local along = flat:Dot(launchDir)
	if along < 0 then flat -= launchDir * along end
	return Vector3.new(flat.X, math.min(steered.Y, vel.Y), flat.Z)
end

-- Where the drift combo's bomblets land, as offsets from the blast: one straight on down the crate's
-- heading, one each side. Derived rather than random, so the server's damage and every client's
-- picture land on the same three spots without a thing being replicated.
local function clusterOffsets(heading: Vector3, count: number): { Vector3 }
	local out: { Vector3 } = {}
	local first = -CONFIG.ClusterSpreadDeg * (count - 1) / 2
	for i = 1, count do
		local yaw = math.rad(first + CONFIG.ClusterSpreadDeg * (i - 1))
		table.insert(out, CFrame.Angles(0, yaw, 0):VectorToWorldSpace(heading) * CONFIG.ClusterThrowStuds)
	end
	return out
end

-- How many bomblets this press earned, off the drift bar it was made on. Both halves call this with
-- the same `ctx`, so the picture and the damage never disagree about the tier.
local function clusterCount(kart: Model, ctx: any): number
	local act = if type(ctx) == "table" then ctx.act else nil
	if type(act) ~= "table" then return 0 end
	if act.drift == true then
		local tier = math.clamp(math.floor(tonumber(act.driftTier) or 0), 0, #CONFIG.ClusterByTier)
		return CONFIG.ClusterByTier[tier] or 0
	end
	-- A cast with no press behind it -- a bot, an admin force-cast -- carries the neutral snapshot and
	-- reports neither drift nor tier. The replicated attribute stands in for the bottom rung there: we
	-- can see they are sliding, we cannot see how charged, and a bot that never clusters stops reading
	-- like a player (docs/bots.md).
	if kart:GetAttribute("Drifting") == true then return CONFIG.ClusterByTier[1] end
	return 0
end

-- Sparks and smoke off the crate for its whole flight. The lob runs well over a second and most of it
-- is out past the kart's own bodywork; without a trail there is nothing to follow between the throw
-- and the bang, which is half of what made the arc unreadable. `hot` is the drift combo's brighter fuse.
local function attachFuseTrail(part: BasePart, hot: boolean)
	local att = Instance.new("Attachment")
	att.Parent = part

	local sparks = Instance.new("ParticleEmitter")
	sparks.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	sparks.Color = ColorSequence.new(if hot then Color3.fromRGB(150, 225, 255) else Color3.fromRGB(255, 205, 90))
	sparks.LightEmission = 1
	sparks.Lifetime = NumberRange.new(0.25, 0.5)
	sparks.Rate = if hot then 150 else 90
	sparks.Size = NumberSequence.new(0.5, 0)
	sparks.Speed = NumberRange.new(2, 6)
	sparks.SpreadAngle = Vector2.new(180, 180)
	sparks.Parent = att

	local smoke = Instance.new("ParticleEmitter")
	smoke.Texture = "rbxasset://textures/particles/smoke_main.dds"
	smoke.Color = ColorSequence.new(Color3.fromRGB(125, 115, 110))
	smoke.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.45),
		NumberSequenceKeypoint.new(1, 1),
	})
	smoke.Lifetime = NumberRange.new(0.35, 0.7)
	smoke.Rate = 45
	smoke.Size = NumberSequence.new(0.4, 2.2)
	smoke.Speed = NumberRange.new(0, 2)
	smoke.Parent = att
end

-- Ballistic flight, stepped per frame and detonated on the first contact: world geometry by raycast,
-- racers by proximity.
--
-- Runs on every client off the same launch pose and the same lock, so the arc is the same everywhere;
-- the damage is decided once, on the server (OnServerActivated), because a bot has no client.
local function flyUntilImpact(
	ownerId: number,
	container: Model,
	startPos: Vector3,
	baseRot: CFrame,
	velocity: Vector3,
	locked: Model?,
	launchDir: Vector3,
	onImpact: (pos: Vector3, hitKart: Model?) -> ()
)
	local params = flightRaycastParams()

	local spinAxis = if velocity.Magnitude > 1e-3 then velocity.Unit:Cross(Vector3.yAxis) else Vector3.xAxis
	if spinAxis.Magnitude < 1e-3 then spinAxis = Vector3.xAxis end
	spinAxis = spinAxis.Unit

	task.spawn(function()
		local pos, vel, t = startPos, velocity, 0
		while container.Parent and t < CONFIG.MaxFlightSeconds do
			local dt = RunService.Heartbeat:Wait()
			t += dt
			vel = stepVelocity(pos, vel, locked, launchDir, dt)
			local step = vel * dt
			local hit = workspace:Raycast(pos, step, params)
			pos += step
			-- KARTS BEAT GEOMETRY on the same frame. A crate diving onto a kart clips the road under it
			-- in the same step it reaches the car; scoring the road first is a contact fuse that goes
			-- off next to its target instead of on it.
			--
			-- NEAREST, not first-past-the-post: at this catch radius two karts running side by side can
			-- both be in range on the same frame, and the crate should go off on the one it actually
			-- flew into rather than on whoever the roster happened to list first.
			local hitKart: Model? = nil
			local bestDist = math.huge
			if t >= CONFIG.ArmAfterSeconds then
				for _, opp in Karts.opponents(ownerId) do
					local d = (opp.pos - pos).Magnitude
					if d <= CONFIG.KartHitStuds and d < bestDist then
						bestDist, hitKart = d, opp.kart
					end
				end
			end
			local impact = if hitKart then pos elseif hit then hit.Position else nil
			container:PivotTo(CFrame.fromAxisAngle(spinAxis, t * CONFIG.SpinRateRadSec) * baseRot + (impact or pos))
			if impact then
				onImpact(impact, hitKart)
				return
			end
		end
		if container.Parent then
			onImpact(pos)
		end
	end)
end

local function playDetonationVFX(detonationPos: Vector3, skinId: string?, scale: number)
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
	-- A bomblet always takes the procedural path: the authored pack has one size, and firing it four
	-- times inside a second reads as one indistinct wall of fire and costs a phone dearly for it.
	local authored = scale >= 1 and Assets.burstVFX(ABILITY_ID, "Explosion", detonationCF, skinId)
	if not authored then
		VFX.burstSphere(detonationPos, CONFIG.BoomColor, 1, CONFIG.ExplosionPeakStuds * scale, 0.4)
		VFX.burstRing(detonationPos, CONFIG.BoomCore, 2, CONFIG.ExplosionPeakStuds * 1.3 * scale, 0.55)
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
		pe:Emit(math.max(8, math.floor(40 * scale)))
		Debris:AddItem(debrisAtt, 2)
	end
	Assets.playSoundWithFallback(ABILITY_ID, "Boom", anchor, scale, CONFIG.FallbackBoomId, scale, skinId)
end

-- Cosmetic half of the drift combo: a bomblet hops from the blast onto one of the fan spots and pops
-- there. Its damage is the server's, off the same derived offsets (serverBlast in the cluster loop).
local function throwBomblet(from: Vector3, to: Vector3, skinId: string?, ownerId: number)
	local part = Instance.new("Part")
	part.Name = "TNTBomblet"
	part.Size = Vector3.new(1.6, 1.6, 1.6)
	part.Material = Enum.Material.WoodPlanks
	part.Color = Color3.fromRGB(170, 40, 30)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CFrame = CFrame.new(from)
	part.Parent = MatchScene.localVfxParent()
	attachFuseTrail(part, true)
	Threat.mark(part, ownerId)

	local fuse = CONFIG.ClusterFuseSeconds
	task.spawn(function()
		local t = 0
		while part.Parent and t < fuse do
			t += RunService.Heartbeat:Wait()
			local a = math.clamp(t / fuse, 0, 1)
			part.CFrame = CFrame.new(from:Lerp(to, a) + Vector3.new(0, math.sin(a * math.pi) * CONFIG.TossArcStuds * 2, 0))
				* CFrame.Angles(t * 9, t * 6, 0)
		end
		if part.Parent then part:Destroy() end
		playDetonationVFX(to, skinId, 0.6)
	end)
end

-- THE AUTHORITATIVE FLIGHT, server-side, with no model attached to it. The client runs the same arc to
-- draw the crate; this one decides what it hits. They can disagree by a few studs -- each side reads its
-- own copy of where the karts are -- and that is the right way round: the picture is the client's, the
-- damage is the server's (CLAUDE.md, server authority).
local function serverFlightImpact(
	ownerId: number,
	startPos: Vector3,
	velocity: Vector3,
	locked: Model?,
	launchDir: Vector3
): (Vector3, Model?)
	local params = flightRaycastParams()

	local pos, vel, t = startPos, velocity, 0
	while t < CONFIG.MaxFlightSeconds do
		local dt = RunService.Heartbeat:Wait()
		t += dt
		vel = stepVelocity(pos, vel, locked, launchDir, dt)
		local step = vel * dt
		local hit = workspace:Raycast(pos, step, params)
		pos += step
		-- Karts before geometry, same as the client's copy: the road under a kart is not what the crate
		-- hit.
		local bestDist, hitKart = math.huge, nil :: Model?
		if t >= CONFIG.ArmAfterSeconds then
			for _, opp in Karts.opponents(ownerId) do
				local d = (opp.pos - pos).Magnitude
				if d <= CONFIG.KartHitStuds and d < bestDist then
					bestDist, hitKart = d, opp.kart
				end
			end
		end
		if hit and not hitKart then
			return hit.Position, nil
		end
		if hitKart then
			return pos, hitKart
		end
	end
	return pos, nil
end


-- Everyone inside the blast, bots included. `Karts.opponents` already drops the caster, their allies and
-- anyone shielded, and a bot's negative owner id resolves through it exactly like a player's.
--
-- `direct` is the kart the crate physically clipped. It is blasted whether or not the radius loop finds
-- it: the loop reads each kart's position a second time, from a roster built a frame after the contact
-- that produced it, and a kart doing racing pace has moved since. The one thing a contact fuse must
-- never do is fail to hurt the car it went off against.
local function serverBlast(ownerId: number, at: Vector3, direct: Model?, radius: number, power: number)
	local done: { [Model]: true } = {}
	if direct and direct.Parent then
		done[direct] = true
		blastKart(direct, at, power)
		local vid = direct:GetAttribute("OwnerUserId")
		if typeof(vid) == "number" then
			ActionFeed.report(ownerId, vid, ABILITY_ID)
		end
	end
	for _, opp in Karts.opponents(ownerId) do
		if not opp.body.Parent or done[opp.kart] then continue end
		local dist = (opp.pos - at).Magnitude
		if dist <= radius then
			blastKart(opp.kart, at, power, 1 - 0.65 * math.clamp(dist / radius, 0, 1))
			ActionFeed.report(ownerId, opp.ownerId, ABILITY_ID)
		end
	end
end

-- The drift combo's damage, scheduled off the parent blast. Each bomblet lands on a derived offset, so
-- this never has to agree with the client about anything but the impact point it already shares.
local function scheduleCluster(ownerId: number, at: Vector3, heading: Vector3, count: number)
	for _, off in clusterOffsets(heading, count) do
		local spot = at + off
		task.delay(CONFIG.ClusterFuseSeconds, function()
			serverBlast(ownerId, spot, nil, CONFIG.ClusterRadiusStuds, CONFIG.ClusterPower)
		end)
	end
end

-- The same launch beat the client throws on: HandProp.windup returns `windupSeconds + releaseFor`, and
-- the in-race throw passes a zero windup. Read off the config rather than guessed, so retiming the
-- clip moves the picture and the damage together.
local SERVER_LAUNCH_DELAY = DriverActionConfig.releaseFor(ACTION)

return Runtime.compile({
	Id = "TNTDrop",
	Name = "Bomb Throw",
	Icon = "💣",
	Image = "rbxassetid://74128411656261",
	Description = "Homing bomb at any racer near you. Drift charge adds bomblets.",
	Cooldown = 15.0,
	Shape = "trap",

	Config = CONFIG,

	-- WHAT ACTUALLY HITS ANYONE. Runs once, on the server, where the bots are simulated -- the client
	-- half below is the crate you see and nothing more.
	OnServerActivated = function(ownerId: number, ctx: any)
		-- Counted at CAST off the press snapshot, not at release: the windup is long enough for a slide
		-- to have ended, and the bar the player was holding when they pressed is what they earned.
		local castKart = Karts.findByOwner(ownerId)
		local bomblets = if castKart then clusterCount(castKart, ctx) else 0
		task.delay(SERVER_LAUNCH_DELAY, function()
			local kart = Karts.findByOwner(ownerId)
			local body = Karts.getBody(kart)
			if not kart or not body then
				return
			end
			local aimCF = Karts.getCFrame(kart) or body.CFrame
			local locked, heading = lockTarget(kart, forwardOf(aimCF))
			local origin = (Karts.getPos(kart) or body.Position)
				+ heading * CONFIG.LaunchAheadStuds
				+ Vector3.new(0, CONFIG.LaunchUpStuds, 0)
			local kartVel = kartVelocity(kart)
			local velocity = (if locked
					then aimVelocity(origin, locked, kartVel, CONFIG.ThrowSpeedStudsSec, CONFIG.MinAirSeconds)
					else nil)
				or kartVel + heading * CONFIG.ThrowSpeedStudsSec + Vector3.new(0, CONFIG.ThrowUpStudsSec, 0)
			local launchDir = flatUnit(velocity, heading)

			local at, hitKart = serverFlightImpact(ownerId, origin, velocity, locked, launchDir)
			-- Contact fuse: it goes off where it stopped, centred on the kart it clipped if it clipped
			-- one, and that kart is blasted by name (serverBlast's `direct`).
			local center = Karts.getPos(hitKart) or at
			serverBlast(ownerId, center, hitKart, CONFIG.ExplosionRadiusStuds, 1)
			if bomblets > 0 then
				scheduleCluster(ownerId, center, heading, bomblets)
			end
		end)
	end,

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

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?, ctx: any)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local skinId = Karts.getSkin(kart, ABILITY_ID)
		-- Same snapshot, same instant as OnServerActivated's count: the two halves have to agree on the
		-- tier or the picture shows bomblets the damage never scheduled.
		local bomblets = clusterCount(kart, ctx)
		local launchAt = HandProp.windup(ownerId, ACTION, heldCrate(skinId), 0)

		task.delay(launchAt, function()
			if not kart.Parent then return end
			local liveBody = Karts.getBody(kart)
			if not liveBody then return end

			-- Aim taken at release, not at cast, so the crate follows the grid as it is NOW.
			local aimCF = Karts.getCFrame(kart) or liveBody.CFrame
			-- Lock and solve exactly as OnServerActivated does, or the crate you watch and the crate
			-- that explodes are two different arcs.
			local locked, heading = lockTarget(kart, forwardOf(aimCF))
			local origin = (Karts.getPos(kart) or liveBody.Position)
				+ heading * CONFIG.LaunchAheadStuds
				+ Vector3.new(0, CONFIG.LaunchUpStuds, 0)
			local prop = Traps.loadProp(ABILITY_ID, "Models/DefaultTNT", CFrame.new(origin) * aimCF.Rotation, buildProceduralCrate, skinId)

			local kartVel = kartVelocity(kart)
			local velocity = (if locked
					then aimVelocity(origin, locked, kartVel, CONFIG.ThrowSpeedStudsSec, CONFIG.MinAirSeconds)
					else nil)
				or kartVel + heading * CONFIG.ThrowSpeedStudsSec + Vector3.new(0, CONFIG.ThrowUpStudsSec, 0)
			local launchDir = flatUnit(velocity, heading)

			attachFuseTrail(prop.trigger, bomblets > 0)
			-- Not marked in Traps.loadProp: this crate is nobody's trap, so the rear markers only learn
			-- about it here. Client-only by design (see Threat) -- a lock aimed at one player is not
			-- news for the rest of the grid.
			Threat.mark(prop.container, ownerId)
			Assets.playSoundWithFallback(ABILITY_ID, "Fuse", prop.trigger, 0.45, FALLBACK_FUSE_ID, 0.45, skinId)

			-- COSMETIC ONLY. The blast that actually moves karts is OnServerActivated's, because this half
			-- cannot reach a bot: it used to run through Traps.applyLocalAoE, which only ever reacts on
			-- `localVictimKart` -- the machine's OWN kart. Every human victim applied their own knockback
			-- and an NPC, having no client, applied nothing at all. The bomb could not hit a bot.
			local function detonate(at: Vector3)
				if prop.container.Parent then prop.container:Destroy() end
				playDetonationVFX(at, skinId, 1)
				if bomblets <= 0 then return end
				for _, off in clusterOffsets(heading, bomblets) do
					throwBomblet(at, at + off, skinId, ownerId)
				end
			end

			-- Ground, a wall, a kart, or the flight timing out: it goes off where it stopped, on the
			-- clipped kart's own position when it clipped one, so the boom is drawn where the server
			-- centred the blast.
			flyUntilImpact(ownerId, prop.container, origin, aimCF.Rotation, velocity, locked, launchDir, function(detonationPos, hitKart)
				detonate(if hitKart then (Karts.getPos(hitKart) or detonationPos) else detonationPos)
			end)
		end)
	end,
})
