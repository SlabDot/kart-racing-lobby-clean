--!strict
local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Types = require(script.Parent.Parent.Parent.Kart:WaitForChild("Types"))
local MathUtil = require(script.Parent.Parent.Parent.Kart:WaitForChild("MathUtil"))
local KartAnim = require(script.Parent.Parent.Parent.Kart:WaitForChild("KartAnim"))
local Karts = require(script.Parent:WaitForChild("Karts"))
local Assets = require(script.Parent:WaitForChild("Assets"))
local VFX = require(script.Parent:WaitForChild("VFX"))
local Effects = require(script.Parent:WaitForChild("Effects"))
local Mockups = require(script.Parent:WaitForChild("Mockups"))

local BalloonRig = {}

-- Same tag the kart Body uses so other karts' wall-sweeps treat balloon parts as
-- "part of the kart, not a wall" — else they bounce off thin air.
local KART_PROBE_TAG = "KartProbe"

-- Scrub collision/query flags on every descendant BasePart so an authored balloon
-- model can't cause a hard collision. Idempotent.
local function scrubCollidable(inst: Instance)
	local stack: { Instance } = { inst }
	while #stack > 0 do
		local node = table.remove(stack) :: Instance
		if node:IsA("BasePart") then
			node.CanCollide = false
			node.CanQuery = false
			node.CanTouch = false
			node.Massless = true
			CollectionService:AddTag(node, KART_PROBE_TAG)
		end
		for _, child in node:GetChildren() do
			table.insert(stack, child)
		end
	end
end

-- LIFT_STUDS: an instant nudge so the next surface raycast reads airborne (else the
-- grounded branch zeroes verticalVel and eats the launch). Must clear
-- GroundContactEpsilon (1.5) with margin to survive SurfaceFollow's look-ahead onto
-- higher ground ahead. The float itself comes from VERTICAL_IMPULSE under cut gravity.
local LIFT_STUDS = 4.0
local VERTICAL_IMPULSE = 40
local FLOAT_DURATION = 6.0
local GRAVITY_SCALE = 0.22
-- Fade the balloons out before easing the camera back in. CAMERA_RETURN_DELAY is
-- kept > BALLOON_FADE_TIME so the balloons are gone before the camera moves.
local BALLOON_FADE_TIME = 0.35
local CAMERA_RETURN_DELAY = 0.6
-- 1.0 = full ground-feel air control (ungated air physics otherwise freeze throttle),
-- so the kart stays pilotable mid-float.
local AIR_CONTROL = 1.0
local LAUNCH_COLOR = Color3.fromRGB(255, 200, 120)

-- BOMB (shift / drift variant): casting mid-drift swaps the float for a two-phase
-- ground-pound. RISE = a hard pop under light gravity along velocity; at the apex
-- the balloons pop and gravity flips heavy for a fast SLAM. The asymmetric gravity
-- (slow up, fast down) is what reads as pop+slam; touchdown shockwaves nearby karts
-- (authoritative knockback fired server-side from the landing position).
local BOMB_RISE_IMPULSE = 96   -- fast, hard pop UP
local BOMB_RISE_GRAVITY = 1.6  -- > 1 = decelerates the climb so the apex is snappy
-- Slam is a deliberate downward rocket at the apex (verticalVel slammed negative),
-- not a gentle accel, so it spikes down fast regardless of height.
local BOMB_SLAM_SPEED = 130    -- instant downward velocity at the apex (studs/s)
local BOMB_SLAM_GRAVITY = 3.0  -- > 1 = heavy: keeps accelerating the smash down
local BOMB_AIR_CONTROL = 0.1   -- committed: you can't pilot the bomb
-- Keep only a fraction of entry speed so the pop goes UP and smashes nearly in place
-- (not fully killed — never freeze the player).
local BOMB_FORWARD_KEEP = 0.35
-- Apex time = riseImpulse / (Gravity * riseGravity) = 96/(80*1.6) = 0.75s, where
-- verticalVel ~ 0. Both Apply (downward rocket) and OnActivated (air pop) key off it.
local BOMB_HANG_TIME = 0.75
-- Backstop window for the air modifiers + knockback fallback (full air time ~1.0s).
local BOMB_AIR_CAP = 2.5
-- Slam knockback, fired from the kart's landing position when it touches down.
-- Big blast radius -- ~2x the original, so the smash genuinely clears space.
local BOMB_RADIUS = 44
local BOMB_KNOCKBACK_STUDS_SEC = 200
local SLAM_COLOR = Color3.fromRGB(255, 150, 70)
-- Cross-machine marker (synced GetServerTimeNow) the server stamps on a mid-drift
-- bomb so every client pops the balloons at the apex + draws the slam at landing.
-- BOMB_MARKER_FRESH covers the full air time yet is short enough that a base float
-- can never land within it after a prior bomb (no false-positive shockwave).
local BOMB_MARKER_ATTR = "BalloonBombShot"
local BOMB_MARKER_FRESH = 2.5

-- Where the balloon prop welds: the kart's BackMount attachment, else a body-local
-- rear+up offset. Local +X is the kart's REAR (visual forward is local -X).
local FALLBACK_BACK_STUDS = 4.0
local FALLBACK_UP_STUDS = 1.0

-- Placement tuning applied on TOP of the base (mount OR fallback) so the look can be
-- dialed in code. LIFT = world-up height; BACK = shove toward the rear (negative =
-- forward); *_DEG = rotation about the base's local axes (e.g. ROLL 180 flips it).
local PROP_LIFT_STUDS = 0.0
local PROP_BACK_STUDS = 0.0
-- Slight see-through on the balloons (0 = opaque, 1 = invisible).
local BALLOON_TRANSPARENCY = 0.5
local PROP_PITCH_DEG = 0
local PROP_YAW_DEG = 0
local PROP_ROLL_DEG = 0

local function balloonMountCFrame(kart: Model, body: BasePart): CFrame
	local mount = Karts.getMount(kart, "BalloonBoost", "back")
	local base = if mount
		then mount.WorldCFrame
		else body.CFrame * CFrame.new(FALLBACK_BACK_STUDS, FALLBACK_UP_STUDS, 0)
	-- Rotate about the base origin, then nudge in world space so the lift/back knobs
	-- behave the same regardless of base orientation. Kart rear = body-local +X.
	local rotated = base * CFrame.Angles(
		math.rad(PROP_PITCH_DEG),
		math.rad(PROP_YAW_DEG),
		math.rad(PROP_ROLL_DEG)
	)
	return rotated
		+ Vector3.new(0, PROP_LIFT_STUDS, 0)
		+ body.CFrame.RightVector * PROP_BACK_STUDS
end

-- The prop's connection point: an Attachment on the BalloonTie part that we line up
-- with the BackMount (instead of the model's bare pivot) so the balloons hang off the
-- tie regardless of the model's origin. First matching name wins; nil = plain pivot.
local TIE_ATTACHMENT_NAMES = { "BalloonTie", "TieDown", "Tie" }
local function findTieAttachment(inst: Instance): Attachment?
	for _, name in TIE_ATTACHMENT_NAMES do
		local found = inst:FindFirstChild(name, true)
		if found and found:IsA("Attachment") then
			return found
		end
	end
	return nil
end

-- Pivot to pass to PivotTo so the prop's tie Attachment lands on `mountCF`. Back-
-- solves the pivot from the attachment's offset. Returns mountCF when there's no tie.
local function pivotAligningTie(currentPivot: CFrame, tie: Attachment?, mountCF: CFrame): CFrame
	if not tie then
		return mountCF
	end
	local tieRelativeToPivot = currentPivot:Inverse() * tie.WorldCFrame
	return mountCF * tieRelativeToPivot:Inverse()
end


-- Balloon liveliness. The bunch swings as a PURE-ROTATION pendulum about the tie
-- point, so the tie stays pinned to the BackMount. No vertical bob (it would lift the
-- tie off the mount). Idle side-to-side rock + a velocity-reactive lean.
local TWO_PI = math.pi * 2
local IDLE_ROCK_RAD = math.rad(7) -- amplitude of the resting side-to-side rock
local IDLE_FREQ_A_HZ = 0.6 -- two desynced frequencies for an organic sway
local IDLE_FREQ_B_HZ = 0.95
local LEAN_RAD_PER_STUD = math.rad(0.32) -- reactive lean per stud/s of kart speed
local LEAN_MAX_RAD = math.rad(30)
local LEAN_TAU = 0.16 -- lean smoothing; higher = lazier, more pendulum-y

-- Welds every part into a rigid bunch around `root`, then joints `root` to `body`
-- with a Motor6D pivoting at `tieCF`. Animating motor.Transform swings the bunch.
-- Motor6D composes against the live body CFrame each frame, so the bunch stays glued
-- to the kinematic kart regardless of callback ordering — we only write Transform.
local function jointAssemblyToBody(body: BasePart, root: BasePart, parts: { BasePart }, tieCF: CFrame): Motor6D
	for _, p in parts do
		p.Anchored = false
		if p ~= root then
			local w = Instance.new("WeldConstraint")
			w.Part0 = root
			w.Part1 = p
			w.Parent = p
		end
	end
	local motor = Instance.new("Motor6D")
	motor.Name = "BalloonMotor"
	motor.Part0 = body
	motor.Part1 = root
	motor.C0 = body.CFrame:Inverse() * tieCF
	motor.C1 = root.CFrame:Inverse() * tieCF
	motor.Parent = root
	return motor
end

-- Per-client RenderStepped sway until `deadline`. Derives velocity from body motion
-- (no KartState dependency) into a smoothed pendulum lean over the idle rock.
local function animateAssembly(body: BasePart, motor: Motor6D, deadline: number)
	local t = 0
	local leanFB, leanLR = 0, 0 -- smoothed forward/back and left/right lean
	local prevPos = body.Position
	local conn: RBXScriptConnection
	conn = RunService.RenderStepped:Connect(function(dt)
		if (not body.Parent) or (not motor.Parent) or os.clock() >= deadline then
			conn:Disconnect()
			return
		end
		t += dt
		local pos = body.Position
		local worldVel = (pos - prevPos) / math.max(dt, 1e-3)
		prevPos = pos
		local localVel = body.CFrame:VectorToObjectSpace(worldVel)
		-- Rotation about the tie point: Z tilt = forward/back, X tilt = side-to-side
		-- (BackMount axes). Body forward is local -X, so +localVel.X trails the bunch
		-- BACK under acceleration; localVel.Z leans it out through turns. Capped so a
		-- fast launch can't fold it flat.
		local targetFB = math.clamp(localVel.X * LEAN_RAD_PER_STUD, -LEAN_MAX_RAD, LEAN_MAX_RAD)
		local targetLR = math.clamp(localVel.Z * LEAN_RAD_PER_STUD, -LEAN_MAX_RAD, LEAN_MAX_RAD)
		local a = MathUtil.expAlpha(dt, LEAN_TAU)
		leanFB += (targetFB - leanFB) * a
		leanLR += (targetLR - leanLR) * a
		-- Idle side-to-side rock only (no vertical bob -> tie stays on mount).
		local idleLR = (math.sin(t * IDLE_FREQ_A_HZ * TWO_PI) * 0.7
			+ math.sin(t * IDLE_FREQ_B_HZ * TWO_PI + 1.3) * 0.3) * IDLE_ROCK_RAD
		motor.Transform = CFrame.Angles(leanLR + idleLR, 0, leanFB)
	end)
end

local function buildFloatTrail(body: BasePart): Instance
	local att = Instance.new("Attachment")
	att.Name = "BalloonBoostTrail"
	att.Position = Vector3.new(0, -0.5, 0)
	att.Parent = body

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 240, 180)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(180, 220, 255)),
	})
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.3),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.8, 1.4)
	pe.Rate = 35
	pe.Size = NumberSequence.new(0.5, 0.05)
	pe.Speed = NumberRange.new(0.5, 2)
	pe.SpreadAngle = Vector2.new(60, 60)
	pe.LightEmission = 0.5
	pe.Acceleration = Vector3.new(0, -3, 0)
	pe.Parent = att

	return att
end

-- Split the bunch into N contiguous poppable groups so balloons burst one at a time
-- across the float. The procedural layout is [balloon, string, ...], so each group of
-- 2 is a clean balloon+string pair; authored assets are chunked evenly.
local POP_GROUPS = 6
local function chunkUnits(allParts: { BasePart }, groups: number): { { BasePart } }
	local n = math.min(groups, #allParts)
	local units: { { BasePart } } = {}
	if n <= 0 then return units end
	for i = 1, n do
		units[i] = {}
	end
	local per = math.ceil(#allParts / n)
	for idx, p in allParts do
		local g = math.min(n, math.floor((idx - 1) / per) + 1)
		table.insert(units[g], p)
	end
	return units
end

-- One balloon popping: a ring flash + tumbling neon shreds that arc out and fall.
-- MOCK confetti; per-client cosmetic.
local POP_CONFETTI = {
	Color3.fromRGB(255, 90, 90),
	Color3.fromRGB(255, 220, 90),
	Color3.fromRGB(90, 170, 255),
	Color3.fromRGB(120, 255, 140),
	Color3.fromRGB(255, 255, 255),
}
local function popBurst(pos: Vector3, color: Color3)
	VFX.burstRing(pos, color, 0.5, 4, 0.28)
	for i = 1, 9 do
		local bit = Instance.new("Part")
		bit.Name = "BalloonConfetti"
		bit.Size = Vector3.new(0.32, 0.32, 0.08)
		bit.Material = Enum.Material.Neon
		bit.Color = if i <= 2 then color else POP_CONFETTI[(i % #POP_CONFETTI) + 1]
		bit.CanCollide = false
		bit.CanQuery = false
		bit.CanTouch = false
		bit.Anchored = false
		bit.CFrame = CFrame.new(pos) * CFrame.Angles(math.random() * 6, math.random() * 6, math.random() * 6)
		bit.Parent = workspace
		bit.AssemblyLinearVelocity = Vector3.new(math.random(-12, 12), math.random(6, 18), math.random(-12, 12))
		bit.AssemblyAngularVelocity = Vector3.new(math.random(-25, 25), math.random(-25, 25), math.random(-25, 25))
		Debris:AddItem(bit, 1.8)
	end
end

-- Shrapnel blasted outward along the ground from the impact. Heavier/faster than the
-- balloon confetti so the slam reads as an explosion, not a pop.
local SLAM_DEBRIS = {
	Color3.fromRGB(255, 150, 70),
	Color3.fromRGB(255, 210, 110),
	Color3.fromRGB(200, 90, 40),
	Color3.fromRGB(120, 120, 120),
}
local function slamDebris(pos: Vector3, count: number)
	for i = 1, count do
		local angle = (i / count) * math.pi * 2 + math.random() * 0.5
		local out = Vector3.new(math.cos(angle), 0, math.sin(angle))
		local bit = Instance.new("Part")
		bit.Name = "BombShrapnel"
		bit.Size = Vector3.new(0.6, 0.6, 0.6)
		bit.Material = Enum.Material.Neon
		bit.Color = SLAM_DEBRIS[(i % #SLAM_DEBRIS) + 1]
		bit.CanCollide = false
		bit.CanQuery = false
		bit.CanTouch = false
		bit.Anchored = false
		bit.CFrame = CFrame.new(pos + Vector3.new(0, 0.5, 0))
			* CFrame.Angles(math.random() * 6, math.random() * 6, math.random() * 6)
		bit.Parent = workspace
		-- Mostly horizontal blast with a small upward kick; reach scaled to the radius.
		bit.AssemblyLinearVelocity = out * (75 + math.random() * 55) + Vector3.new(0, math.random(10, 26), 0)
		bit.AssemblyAngularVelocity = Vector3.new(math.random(-30, 30), math.random(-30, 30), math.random(-30, 30))
		Debris:AddItem(bit, 1.5)
	end
end

-- The bomb's touchdown explosion: asset-authored "Slam" burst first, procedural juice
-- always layered so it reads without an asset. Cosmetic; the knockback is authoritative.
local function slamShockwave(pos: Vector3, body: BasePart, skinId: string?)
	Assets.spawnVFX("BalloonBoost", "Slam", workspace, CFrame.new(pos), 1.2, skinId)
	local flash = VFX.burstSphere(pos, Color3.fromRGB(255, 245, 210), 0.5, 16, 0.18)
	flash.Transparency = 0.1
	-- Fast outer shock ring, then a second slightly-bigger ring on its heels.
	VFX.burstRing(pos, SLAM_COLOR, 0.5, BOMB_RADIUS, 0.45)
	VFX.burstSphere(pos, SLAM_COLOR, 1.2, BOMB_RADIUS * 0.55, 0.35)
	task.delay(0.06, function()
		VFX.burstRing(pos, Color3.fromRGB(255, 210, 110), 0.5, BOMB_RADIUS * 1.25, 0.55)
	end)
	slamDebris(pos, 26)
	-- Deep boom; fall back to a default explosion id so there's a thump without an asset.
	Assets.playSoundWithFallback("BalloonBoost", "Slam", body, 1.0, "rbxassetid://138186576", 1.0, skinId)
end

function BalloonRig.apply(state: Types.KartState)
		-- Lift first so the next surface raycast registers airborne (else the grounded
		-- branch zeroes verticalVel before we leave the floor). Both variants.
		state.position = state.position + Vector3.new(0, LIFT_STUDS, 0)
		state.onGround = false
		state.justLeftGround = true
		-- Launch along VELOCITY (velDirAngle lags yaw through a drift), not facing, so
		-- the leap follows momentum. Carries current speed (never freeze the player).
		local fwd = MathUtil.forwardFromYaw(state.velDirAngle)
		state.airHorizontalVel = Vector3.new(fwd.X * state.velocity, 0, fwd.Z * state.velocity)

		-- SHIFT VARIANT: casting mid-drift is the Balloon BOMB. Phase 1 (pop under light
		-- gravity) here; phase 2 (heavy slam) flips in at the apex via a timed mutation
		-- of this same live state table. Knockback is authoritative (OnServerActivated).
		if state.drift and state.driftDir ~= 0 then
			-- Trim the forward carry so the pop goes UP and smashes nearly in place.
			state.airHorizontalVel = state.airHorizontalVel * BOMB_FORWARD_KEEP
			state.verticalVel = BOMB_RISE_IMPULSE
			state.gravityScale = BOMB_RISE_GRAVITY
			state.gravityScaleUntil = os.clock() + BOMB_AIR_CAP
			state.airControl = BOMB_AIR_CONTROL
			state.airControlUntil = os.clock() + BOMB_AIR_CAP
			state.cameraFollowAirUntil = os.clock() + BOMB_AIR_CAP
			-- At the apex, rocket the kart straight down (instant negative verticalVel +
			-- heavy gravity). Mutating the live state from a delayed closure is safe on
			-- the owner's client. Skip if we already landed (integrator clears these).
			task.delay(BOMB_HANG_TIME, function()
				if not state.onGround then
					state.verticalVel = -BOMB_SLAM_SPEED
					state.gravityScale = BOMB_SLAM_GRAVITY
					state.gravityScaleUntil = os.clock() + BOMB_AIR_CAP
				end
			end)
			return
		end

		-- BASE: gentle defensive float.
		state.verticalVel = VERTICAL_IMPULSE
		-- Cut gravity to ~22% so the impulse carries the kart up fast then floats it
		-- down slowly. The integrator auto-clears both fields at the Until.
		state.gravityScale = GRAVITY_SCALE
		state.gravityScaleUntil = os.clock() + FLOAT_DURATION
		state.airControl = AIR_CONTROL
		state.airControlUntil = os.clock() + FLOAT_DURATION
		-- Camera tracks altitude for the float (held past it so the balloons fade first).
		state.cameraFollowAirUntil = os.clock() + FLOAT_DURATION + CAMERA_RETURN_DELAY
		-- Rear-mounted balloons -> nose-down cosmetic tilt (ChassisTilt reads this).
		KartAnim.stage(state, { name = "BalloonTilt", duration = FLOAT_DURATION })
end
	-- Authoritative slam knockback for the BOMB variant (server, once). Only bombs on a
	-- mid-drift cast (the replicated "Drifting" attribute). The shove is deferred to
	-- TOUCHDOWN so it reads as the slam landing: watch the replicated OnGround attr, arm
	-- once airborne, detonate on the next ground contact, with a timer backstop.
function BalloonRig.onServerActivated(ownerId: number)
		local kart = Karts.findByOwner(ownerId)
		if not kart then return end
		if kart:GetAttribute("Drifting") ~= true then return end
		local body = Karts.getBody(kart)
		if not body then return end

		-- Cross-machine marker so every client's landing handler draws the slam shockwave.
		kart:SetAttribute(BOMB_MARKER_ATTR, workspace:GetServerTimeNow())

		local detonated = false
		local conn: RBXScriptConnection? = nil
		-- Already airborne when we cast (e.g. off a ramp): arm immediately.
		local armed = kart:GetAttribute("OnGround") == false
		local function detonate()
			if detonated then return end
			detonated = true
			if conn then
				conn:Disconnect()
				conn = nil
			end
			local origin = body.Position
			for _, opp in Karts.opponentsInRadius(origin, ownerId, BOMB_RADIUS) do
				local flat = opp.body.Position - origin
				flat = Vector3.new(flat.X, 0, flat.Z)
				-- Degenerate (kart on the origin): shove it any horizontal way.
				local dir = if flat.Magnitude > 0.001 then flat.Unit else Vector3.new(1, 0, 0)
				Effects.knockback(opp.kart, dir, BOMB_KNOCKBACK_STUDS_SEC)
			end
		end
		conn = kart:GetAttributeChangedSignal("OnGround"):Connect(function()
			local og = kart:GetAttribute("OnGround")
			if og == false then
				armed = true
			elseif og == true and armed then
				detonate()
			end
		end)
		-- Backstop if the landing edge never replicates, so the bomb always pays off.
		task.delay(BOMB_AIR_CAP, detonate)
end

function BalloonRig.onActivated(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		-- Cosmetic skin overlay; nil = default look.
		local skinId = Karts.getSkin(kart, "BalloonBoost")

		-- Launch burst at the ground for the upward leap.
		local groundPos = body.Position - Vector3.new(0, 1.5, 0)
		if not Assets.spawnVFX("BalloonBoost", "LaunchBurst", workspace, CFrame.new(groundPos), 1.2, skinId) then
			VFX.burstRing(groundPos, LAUNCH_COLOR, 1, 12, 0.55)
			VFX.burstSphere(groundPos, LAUNCH_COLOR, 1, 6, 0.4)
		end
		Assets.playSound("BalloonBoost", "Liftoff", body, 0.7, skinId)

		-- Balloon prop: asset if present, else procedural, mounted at the rear.
		local mountCF = balloonMountCFrame(kart, body)
		local deadline = os.clock() + FLOAT_DURATION
		local spawned: { Instance } = {}

		-- Resolve the bunch into (root, all parts, tie-point CFrame). The tie point is
		-- the Motor6D pivot the bunch swings from.
		local root: BasePart? = nil
		local parts: { BasePart } = {}
		local tieCF = mountCF

		-- Accept "Balloon" or "Balloons" as the asset name.
		local clone = Assets.get("BalloonBoost", "Models/Balloon", skinId)
			or Assets.get("BalloonBoost", "Models/Balloons", skinId)
		if clone then
			scrubCollidable(clone)
			if clone:IsA("Model") then
				-- Align the BalloonTie to the mount; root = the tie part (so the swing
				-- pivots there), else PrimaryPart / first part.
				clone:PivotTo(pivotAligningTie(clone:GetPivot(), findTieAttachment(clone), mountCF))
				for _, d in clone:GetDescendants() do
					if d:IsA("BasePart") then
						table.insert(parts, d)
					end
				end
				local tie = findTieAttachment(clone)
				if tie and tie.Parent and tie.Parent:IsA("BasePart") then
					root = tie.Parent :: BasePart
					tieCF = tie.WorldCFrame
				else
					root = clone.PrimaryPart or parts[1]
				end
				clone.Parent = body
			elseif clone:IsA("BasePart") then
				clone.CFrame = pivotAligningTie(clone.CFrame, findTieAttachment(clone), mountCF)
				local tie = findTieAttachment(clone)
				if tie then tieCF = tie.WorldCFrame end
				root = clone
				table.insert(parts, clone)
				clone.Parent = body
			else
				-- Unknown asset type: parent it, no animation.
				clone.Parent = body
			end
			table.insert(spawned, clone)
		else
			parts, root = Mockups.balloonBunch(mountCF)
			for _, p in parts do
				scrubCollidable(p)
				p.Parent = body
				table.insert(spawned, p)
			end
		end

		-- Make the bunch a touch see-through. max() keeps a more-transparent authored part.
		for _, p in parts do
			p.Transparency = math.max(p.Transparency, BALLOON_TRANSPARENCY)
		end

		-- Joint the bunch to the body and start the per-client sway.
		if root and #parts > 0 then
			local motor = jointAssemblyToBody(body, root, parts, tieCF)
			animateAssembly(body, motor, deadline)
		end

		local trail = buildFloatTrail(body)
		table.insert(spawned, trail)

		-- Balloons burst one at a time across the float, down to the last before the
		-- drop. Each pop = confetti + a pop sound. Purely cosmetic.
		local units = chunkUnits(parts, POP_GROUPS)
		local popped: { boolean } = {}
		local function popUnit(i: number)
			if popped[i] then return end
			local unit = units[i]
			if not unit then return end
			popped[i] = true
			local soundPlayed = false
			for _, p in unit do
				if p.Parent then
					popBurst(p.Position, p.Color)
					p.Transparency = 1 -- visually gone; freed at final cleanup
					if not soundPlayed then
						Assets.playSound("BalloonBoost", "Pop", p, 0.6, skinId)
						soundPlayed = true
					end
				end
			end
		end

		-- Is THIS cast the drift-variant bomb? The server's marker has replicated by the
		-- apex (~1.5s), so anything firing after takeoff can rely on it (never at t=0).
		local function isBombNow(): boolean
			local stamp = kart:GetAttribute(BOMB_MARKER_ATTR)
			return typeof(stamp) == "number"
				and workspace:GetServerTimeNow() - stamp <= BOMB_MARKER_FRESH
		end

		local unitCount = #units

		-- BOMB: all balloons pop in the air at the apex. Scheduled every cast, gated on
		-- isBombNow so a base float ignores it.
		task.delay(BOMB_HANG_TIME, function()
			if not isBombNow() then return end
			for i = 1, unitCount do
				popUnit(i)
			end
		end)

		-- Base FLOAT only: stagger pops so one balloon remains for the final stretch.
		-- A bomb suppresses these (its balloons burst together at the apex above).
		for i = 1, unitCount - 1 do
			task.delay(FLOAT_DURATION * (i / unitCount), function()
				if isBombNow() then return end
				popUnit(i)
			end)
		end

		-- End: pop whatever's left, then free the assembly + trail. Idempotent; fires
		-- from EITHER the duration cap OR landing, whichever is first.
		local ended = false
		local landConn: RBXScriptConnection? = nil
		local function endFloat()
			if ended then return end
			ended = true
			if landConn then
				landConn:Disconnect()
				landConn = nil
			end
			for i = 1, unitCount do
				popUnit(i)
			end
			-- BOMB landing: draw the touchdown shockwave (the balloons already popped at
			-- the apex, so this is just the slam).
			if isBombNow() then
				slamShockwave(body.Position, body, skinId)
			end
			for _, inst in spawned do
				if inst.Parent then
					for _, d in inst:GetDescendants() do
						if d:IsA("ParticleEmitter") then d.Enabled = false end
					end
					Debris:AddItem(inst, 0.6) -- let trail particles finish, then free
				end
			end
		end

		-- Hard cap at the float duration.
		task.delay(FLOAT_DURATION, endFloat)

		-- Early end on touchdown: arm once airborne (or if cast while already airborne),
		-- end on the next ground contact. Clears visuals only (the integrator clears the
		-- float physics itself on the same edge).
		local armed = kart:GetAttribute("OnGround") == false
		landConn = kart:GetAttributeChangedSignal("OnGround"):Connect(function()
			local onGround = kart:GetAttribute("OnGround")
			if onGround == false then
				armed = true
			elseif onGround == true and armed then
				endFloat()
			end
		end)
end

return BalloonRig
