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
	-- A HIGH, SLOW LOB -- and every number here moved together, so read them as one arc.
	--
	-- It used to be 150 / 32 / 110: a flat 0.58s dart. That is under a second between the press and
	-- the bang, most of it behind the kart's own bodywork, so the throw could not be watched, judged,
	-- or learned from. 48 up against 80 of gravity is 1.2s of airtime -- twice as long, and high
	-- enough to clear the nose and be seen the whole way.
	--
	-- THE KART'S FULL SPEED IS INHERITED, and it is not a tuning knob -- it is the only value that is
	-- physically right. A crate leaving a kart doing 138 studs/s is already doing 138 studs/s; carrying
	-- less than that means the THROWER OVERTAKES THE THROW, and all the player sees is a bomb dropping
	-- out of the sky behind them. A brief experiment with a 1/3 carry did exactly that.
	--
	-- So the number below is RELATIVE speed -- how much faster than the kart the crate leaves -- and
	-- that makes the range self-correcting:
	--
	--   distance ahead of the player = ThrowSpeedStudsSec x airtime = 75 x 1.2 ~= 90 studs
	--
	-- independent of how fast the kart is going, because both sides carry the same pace. Which is what
	-- makes it learnable: one press, one distance, every time. ~90 is also where gatherAhead parks the
	-- opponents for the tutorial beat.
	ThrowSpeedStudsSec = 75,
	ThrowUpStudsSec = 48,
	GravityStudsSec2 = 80,
	MaxFlightSeconds = 5.0,
	-- AUTO-AIM. Free-aiming a lobbed arc at a kart doing 130 studs/s is not a skill anyone can learn,
	-- so the throw locks the nearest racer inside this cone and solves the arc onto where they WILL be
	-- (aimVelocity), then keeps correcting in flight (HomingRate). Nothing is locked outside the cone:
	-- pointing away from the pack still throws a plain arc down the road.
	AutoAimRangeStuds = 320,
	AutoAimConeDeg = 100,
	-- How fast the crate's velocity is pulled back onto the intercept, per second. High enough to catch
	-- a kart that swerves, slow enough that the flight still reads as a thrown object rather than a
	-- tracking missile.
	HomingRate = 5.0,
	-- The solved arc's vertical leg is clamped here: the floor keeps a short throw an arc instead of a
	-- flat dart, the ceiling keeps a long one from being lobbed out of the world.
	MinArcUpStudsSec = 26,
	MaxArcUpStudsSec = 120,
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
	BlastFlingOutStudsSec = 48,
	BlastFlingUpStudsSec = 58,
	-- A LURCH, NOT A SPIN CYCLE. This was 540 deg/s for 1.5s -- two and a quarter full rotations, on top
	-- of the fling, with no control the whole way down. Being hit has to read as being hit, then hand the
	-- kart straight back; 220 for 0.75s is ~165 degrees, so the kart is knocked well off line without the
	-- player watching the horizon go round.
	TumbleSpinRate = math.rad(220),
	TumbleSeconds = 0.75,
	-- CONTACT FUSE. It goes off ON the kart it clips, that frame. It used to stick and ride the victim
	-- for a burning second and a half before detonating, which put the bang somewhere down the road
	-- from the throw that earned it -- the hit did not read as a hit.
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

-- Called from the SERVER blast: Effects.* stamp attributes on the victim kart, and those replicate to
-- every sim -- the bot's, which the server runs, and each human's own.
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

-- Nearest racer inside the throw cone, bots included: Karts.opponents (which findAll runs on) resolves
-- a bot's negative owner id exactly like a player's. `forwardOverride` is the launch heading rather
-- than the kart's own facing so the lock and the arc always start from the same direction.
local function lockTarget(kart: Model, heading: Vector3): Model?
	local t = Targeting.find(kart, {
		forwardOverride = heading,
		maxStuds = CONFIG.AutoAimRangeStuds,
		coneHalfAngleDeg = CONFIG.AutoAimConeDeg,
		limit = 1,
	})
	return if t then t.kart else nil
end

-- Solve the arc that puts the crate ON the target: lead their travel, then pick the vertical leg that
-- lands at their height after that flight time. Three passes converge the lead — each one re-times the
-- flight for the aim point the last one produced. nil when there is nothing sane to solve for.
local function aimVelocity(origin: Vector3, target: Model, ownSpeed: number): Vector3?
	local targetPos = Karts.getPos(target)
	if not targetPos then return nil end
	local targetVel = kartVelocity(target)
	local horizSpeed = CONFIG.ThrowSpeedStudsSec + math.max(ownSpeed, 0)

	local flight, aimAt = 0, targetPos
	for _ = 1, 3 do
		aimAt = targetPos + targetVel * flight
		local rel = aimAt - origin
		local flatDist = Vector3.new(rel.X, 0, rel.Z).Magnitude
		flight = math.clamp(flatDist / horizSpeed, 0.1, CONFIG.MaxFlightSeconds)
	end

	local rel = aimAt - origin
	local flat = Vector3.new(rel.X, 0, rel.Z)
	if flat.Magnitude < 1e-3 then return nil end
	local up = (rel.Y + 0.5 * CONFIG.GravityStudsSec2 * flight * flight) / flight
	return flat.Unit * (flat.Magnitude / flight)
		+ Vector3.new(0, math.clamp(up, CONFIG.MinArcUpStudsSec, CONFIG.MaxArcUpStudsSec), 0)
end

-- One frame of flight: gravity, then a pull back onto the locked kart's live intercept. The re-solve
-- is what makes the throw forgiving — a target that brakes, boosts or swerves is re-led every frame
-- instead of being missed by whatever they did after the crate left the hand.
local function stepVelocity(pos: Vector3, vel: Vector3, locked: Model?, ownSpeed: number, dt: number): Vector3
	vel -= Vector3.new(0, CONFIG.GravityStudsSec2 * dt, 0)
	if not locked or not locked.Parent then return vel end
	local want = aimVelocity(pos, locked, ownSpeed)
	if not want then return vel end
	return vel:Lerp(want, 1 - math.exp(-CONFIG.HomingRate * dt))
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
	ownSpeed: number,
	onImpact: (pos: Vector3, hitKart: Model?) -> ()
)
	local params = flightRaycastParams()

	local spinAxis = velocity.Unit:Cross(Vector3.yAxis)
	if spinAxis.Magnitude < 1e-3 then spinAxis = Vector3.xAxis end
	spinAxis = spinAxis.Unit

	task.spawn(function()
		local pos, vel, t = startPos, velocity, 0
		while container.Parent and t < CONFIG.MaxFlightSeconds do
			local dt = RunService.Heartbeat:Wait()
			t += dt
			vel = stepVelocity(pos, vel, locked, ownSpeed, dt)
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
			for _, opp in Karts.opponents(ownerId) do
				local d = (opp.pos - pos).Magnitude
				if d <= CONFIG.KartHitStuds and d < bestDist then
					bestDist, hitKart = d, opp.kart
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

-- THE AUTHORITATIVE FLIGHT, server-side, with no model attached to it. The client runs the same arc to
-- draw the crate; this one decides what it hits. They can disagree by a few studs -- each side reads its
-- own copy of where the karts are -- and that is the right way round: the picture is the client's, the
-- damage is the server's (CLAUDE.md, server authority).
local function serverFlightImpact(
	ownerId: number,
	startPos: Vector3,
	velocity: Vector3,
	locked: Model?,
	ownSpeed: number
): (Vector3, Model?)
	local params = flightRaycastParams()

	local pos, vel, t = startPos, velocity, 0
	while t < CONFIG.MaxFlightSeconds do
		local dt = RunService.Heartbeat:Wait()
		t += dt
		vel = stepVelocity(pos, vel, locked, ownSpeed, dt)
		local step = vel * dt
		local hit = workspace:Raycast(pos, step, params)
		pos += step
		-- Karts before geometry, same as the client's copy: the road under a kart is not what the crate
		-- hit.
		local bestDist, hitKart = math.huge, nil :: Model?
		for _, opp in Karts.opponents(ownerId) do
			local d = (opp.pos - pos).Magnitude
			if d <= CONFIG.KartHitStuds and d < bestDist then
				bestDist, hitKart = d, opp.kart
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

-- The bomb's own trace, off the `Kart_BombLog` workspace attribute. Every step of the SERVER half
-- prints, because "it explodes and nothing happens" is the client half working perfectly on its own:
-- the crate you watch is a local prediction (AbilityPredict.playSelf), so it flies and bangs whether
-- or not the server ever ran a cast. Nothing below is inferable from the seat.
local function bombLog(): boolean
	return workspace:GetAttribute("Kart_BombLog") == true or workspace:GetAttribute("Kart_LogVerbose") == true
end

-- An empty opponent roster in a full race is the one failure the numbers above cannot explain: every
-- filter inside Karts.opponents (layer, body, cloak, immunity, allies) rejects silently and they all
-- read as "nobody there". So when the roster comes back empty, say what the scan actually saw and
-- which test each kart failed.
local function logEmptyRoster(ownerId: number)
	local selfKart = Karts.findByOwner(ownerId)
	local lines = { string.format("[Bomb Throw] EMPTY ROSTER for %d — self layer=%q team=%s",
		ownerId, Karts.layer(selfKart), tostring(Karts.getTeam(selfKart))) }
	for _, m in MatchScene.eachKart() do
		local oid = m:GetAttribute("OwnerUserId")
		local why = if typeof(oid) ~= "number" then "no OwnerUserId"
			elseif oid == ownerId then "the caster"
			elseif not Karts.getBody(m) then "no Body part"
			elseif Karts.isCloaked(m) then "cloaked"
			elseif not Karts.sameLayer(m, selfKart) then "other layer"
			elseif Karts.isImmune(m) then "immune"
			elseif Karts.areAllies(selfKart, m) then "ally"
			else "PASSES"
		table.insert(lines, string.format("   %s owner=%s layer=%q team=%s -> %s",
			m.Name, tostring(oid), Karts.layer(m), tostring(Karts.getTeam(m)), why))
	end
	if #lines == 1 then
		table.insert(lines, "   (no karts in any scene at all — MatchScene.eachKart is empty)")
	end
	warn(table.concat(lines, "\n"))
end

-- Everyone inside the blast, bots included. `Karts.opponents` already drops the caster, their allies and
-- anyone shielded, and a bot's negative owner id resolves through it exactly like a player's.
--
-- `direct` is the kart the crate physically clipped. It is blasted whether or not the radius loop finds
-- it: the loop reads each kart's position a second time, from a roster built a frame after the contact
-- that produced it, and a kart doing racing pace has moved since. The one thing a contact fuse must
-- never do is fail to hurt the car it went off against.
local function serverBlast(ownerId: number, at: Vector3, how: string, direct: Model?)
	local hits, nearest, roster = 0, math.huge, 0
	local done: { [Model]: true } = {}
	if direct and direct.Parent then
		hits += 1
		done[direct] = true
		blastKart(direct, at)
		local vid = direct:GetAttribute("OwnerUserId")
		if typeof(vid) == "number" then
			ActionFeed.report(ownerId, vid, ABILITY_ID)
		end
	end
	for _, opp in Karts.opponents(ownerId) do
		if not opp.body.Parent or done[opp.kart] then continue end
		roster += 1
		local d = (opp.pos - at).Magnitude
		nearest = math.min(nearest, d)
		if d <= CONFIG.ExplosionRadiusStuds then
			hits += 1
			blastKart(opp.kart, at)
			ActionFeed.report(ownerId, opp.ownerId, ABILITY_ID)
		end
	end
	-- WHY NOTHING BLEW UP, said out loud. The numbers separate the ways this ends in silence, which look
	-- identical from the driver's seat: an empty roster (opponents() dropped everyone -- allies,
	-- shielded, another layer, a layer id that does not match the caster's), a full roster with nobody
	-- near (the crate landed where no one was), and a hit that landed but moved nothing.
	if bombLog() then
		warn(string.format("[Bomb Throw] %s at (%.0f, %.0f, %.0f) — %d hit, %d others in roster, radius %d, nearest %.0f, direct=%s",
			how, at.X, at.Y, at.Z, hits, roster, CONFIG.ExplosionRadiusStuds,
			if nearest < math.huge then nearest else -1,
			if direct then direct.Name else "none"))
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
	Description = "Lobs a homing bomb at the racer ahead. Blows up the moment it touches them.",
	Cooldown = 15.0,
	Shape = "trap",

	Config = CONFIG,

	-- WHAT ACTUALLY HITS ANYONE. Runs once, on the server, where the bots are simulated -- the client
	-- half below is the crate you see and nothing more.
	OnServerActivated = function(ownerId: number)
		if bombLog() then
			warn(string.format("[Bomb Throw] server cast by %d", ownerId))
		end
		task.delay(SERVER_LAUNCH_DELAY, function()
			local kart = Karts.findByOwner(ownerId)
			local body = Karts.getBody(kart)
			if not kart or not body then
				if bombLog() then
					warn(string.format("[Bomb Throw] no kart for %d at launch — cast dropped", ownerId))
				end
				return
			end
			local aimCF = Karts.getCFrame(kart) or body.CFrame
			local heading = forwardOf(aimCF)
			local origin = (Karts.getPos(kart) or body.Position)
				+ heading * CONFIG.LaunchAheadStuds
				+ Vector3.new(0, CONFIG.LaunchUpStuds, 0)
			local ownSpeed = math.max(Karts.getSpeed(kart), 0)
			local locked = lockTarget(kart, heading)
			local velocity = (if locked then aimVelocity(origin, locked, ownSpeed) else nil)
				or heading * (CONFIG.ThrowSpeedStudsSec + ownSpeed) + Vector3.new(0, CONFIG.ThrowUpStudsSec, 0)

			if bombLog() then
				local roster = #Karts.opponents(ownerId)
				warn(string.format("[Bomb Throw] launch by %d — layer=%q opponents=%d speed=%.0f locked=%s",
					ownerId, Karts.layer(kart), roster, ownSpeed,
					if locked then locked.Name else "none"))
				if roster == 0 then
					logEmptyRoster(ownerId)
				end
			end

			local at, hitKart = serverFlightImpact(ownerId, origin, velocity, locked, ownSpeed)
			-- Contact fuse: it goes off where it stopped, centred on the kart it clipped if it clipped
			-- one, and that kart is blasted by name (serverBlast's `direct`).
			serverBlast(ownerId, Karts.getPos(hitKart) or at, if hitKart then "contact" else "landed", hitKart)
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

			-- The kart's whole pace rides along (see CONFIG): carry less and the thrower overtakes the
			-- throw. Lock and solve exactly as OnServerActivated does, or the crate you watch and the
			-- crate that explodes are two different arcs.
			local ownSpeed = math.max(Karts.getSpeed(kart), 0)
			local locked = lockTarget(kart, heading)
			local velocity = (if locked then aimVelocity(origin, locked, ownSpeed) else nil)
				or heading * (CONFIG.ThrowSpeedStudsSec + ownSpeed) + Vector3.new(0, CONFIG.ThrowUpStudsSec, 0)

			-- COSMETIC ONLY. The blast that actually moves karts is OnServerActivated's, because this half
			-- cannot reach a bot: it used to run through Traps.applyLocalAoE, which only ever reacts on
			-- `localVictimKart` -- the machine's OWN kart. Every human victim applied their own knockback
			-- and an NPC, having no client, applied nothing at all. The bomb could not hit a bot.
			local function detonate(at: Vector3)
				if prop.container.Parent then prop.container:Destroy() end
				playDetonationVFX(at, skinId)
			end

			-- Ground, a wall, a kart, or the flight timing out: it goes off where it stopped, on the
			-- clipped kart's own position when it clipped one, so the boom is drawn where the server
			-- centred the blast.
			flyUntilImpact(ownerId, prop.container, origin, aimCF.Rotation, velocity, locked, ownSpeed, function(detonationPos, hitKart)
				detonate(if hitKart then (Karts.getPos(hitKart) or detonationPos) else detonationPos)
			end)
		end)
	end,
})
