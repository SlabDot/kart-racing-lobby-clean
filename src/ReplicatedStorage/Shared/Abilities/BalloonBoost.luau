--!strict
local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local MathUtil = require(script.Parent.Parent.Kart:WaitForChild("MathUtil"))
local KartAnim = require(script.Parent.Parent.Kart:WaitForChild("KartAnim"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

-- Same tag used by the kart Body so wall-sweeps from other karts treat
-- the balloon parts as "part of the kart, not a wall". Without this,
-- another player's wallcast hits the balloon and they bounce off
-- thin air.
local KART_PROBE_TAG = "KartProbe"

-- Scrubs collision/query flags on every descendant BasePart so an
-- artist-authored balloon model can't accidentally cause a hard
-- collision. Idempotent and safe to call on the procedural balloons
-- too.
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

-- Why: BalloonBoost lifts the kart and then lets it float down on
-- balloon-physics. The initial impulse pops the kart up; gravityScale
-- cuts gravity for the whole float so the kart hangs in the air and
-- drifts down slowly instead of arcing back like a normal jump.
--
-- LIFT_STUDS is an instant nudge so the next surface raycast reads airborne
-- (otherwise the integrator's grounded branch zeroes verticalVel and snaps the
-- kart back to rest, eating the launch). It must clear GroundContactEpsilon
-- (1.5) by enough margin to survive SurfaceFollow's look-ahead sampling HIGHER
-- ground on slopes/seams ahead. At 2.0 the margin was only 0.5 studs, so on any
-- rise it intermittently read grounded -> "sometimes it doesn't go up". 4.0
-- (matching Jump) gives a reliable 2.5-stud margin. The actual float still
-- comes from VERTICAL_IMPULSE under cut gravity, not from this lift.
local LIFT_STUDS = 4.0
local VERTICAL_IMPULSE = 40
local FLOAT_DURATION = 6.0
local GRAVITY_SCALE = 0.22
-- When the float ends we fade the balloons out, THEN ease the camera
-- back in -- otherwise the camera returns while the balloons still hang
-- there, which looks janky. The camera-follow window outlasts the float
-- by CAMERA_RETURN_DELAY (kept > BALLOON_FADE_TIME so the balloons are
-- fully gone before the camera moves).
local BALLOON_FADE_TIME = 0.35
local CAMERA_RETURN_DELAY = 0.6
-- Why: ungated air physics freeze throttle. 1.0 = full ground-feel yaw
-- rate + snappy velocity bend + thrust slightly stronger than ground
-- (1.4x BaseAccel) so the kart feels actively pilotable mid-float, not
-- just nudged.
local AIR_CONTROL = 1.0
local LAUNCH_COLOR = Color3.fromRGB(255, 200, 120)

-- BOMB (shift / drift variant). Casting BalloonBoost mid-drift swaps the gentle
-- defensive float for an offensive ground-pound, played as a TWO-PHASE arc:
--   1) RISE  -- a strong pop under LIGHT gravity floats the kart high (balloons
--               carrying it up), travelling along its VELOCITY direction.
--   2) SLAM  -- at the apex the balloons all POP in the air and gravity flips
--               HEAVY, dropping the kart fast. On touchdown the slam shockwaves
--               nearby karts (authoritative knockback fired server-side from the
--               LANDING position, mirroring Shockwave's Effects channel).
-- The asymmetric gravity (slow up, fast down) is what makes it read as a pop +
-- slam rather than a symmetric lob; we flip gravityScale at the apex via a timed
-- mutation of the live integrator state. Reuses the same balloon bunch + air
-- fields as the float, so the variant is mostly tuning, like Jump/NitroBoost's
-- shift moves. Momentum-preserving: the kart keeps its forward travel speed.
local BOMB_RISE_IMPULSE = 96   -- fast, hard pop UP (~36 studs, shoots up quick)
local BOMB_RISE_GRAVITY = 1.6  -- > 1 = decelerates the climb fast so the apex is snappy despite the big launch
-- The smash is a DELIBERATE downward ROCKET at the apex, not a gentle accel:
-- verticalVel is slammed negative so the kart spikes down fast regardless of
-- height, and heavy gravity keeps piling on. This is what makes it read as an
-- explosive ground-pound instead of a lob coming back down.
local BOMB_SLAM_SPEED = 130    -- instant downward velocity at the apex (studs/s)
local BOMB_SLAM_GRAVITY = 3.0  -- > 1 = heavy: keeps accelerating the smash down
local BOMB_AIR_CONTROL = 0.1   -- committed: you can't pilot the bomb
-- Horizontal travel kept into the air. The pop should go UP and SMASH nearly in
-- place, not sail forward -- so we keep only a fraction of the entry speed (the
-- balloons don't carry you ahead much). Momentum isn't fully killed (philosophy:
-- never freeze the player), just trimmed so the arc is tight and vertical.
local BOMB_FORWARD_KEEP = 0.35
-- Apex time = riseImpulse / (Gravity * riseGravity) = 96/(80*1.6) = 0.75s. At
-- this moment verticalVel ~ 0: balloons pop in the air and the smash fires.
-- Both Apply (the downward rocket) and OnActivated (air pop) key off it.
local BOMB_HANG_TIME = 0.75
-- Backstop window for the air modifiers + the knockback fallback timer. The
-- landing edge (Integrator ~1630) clears the air physics first; full air time is
-- ~0.75s up + ~0.2s smash ≈ 1.0s, so this leaves margin.
local BOMB_AIR_CAP = 2.5
-- Slam knockback, fired from the kart's landing position when it touches down.
-- Big blast radius -- ~2x the original, so the smash genuinely clears space.
local BOMB_RADIUS = 44
local BOMB_KNOCKBACK_STUDS_SEC = 200
local SLAM_COLOR = Color3.fromRGB(255, 150, 70)
-- Cross-machine marker the server stamps (synced GetServerTimeNow) when a bomb
-- is cast mid-drift, so every client knows to pop the balloons in the air (apex)
-- and draw the slam shockwave (landing). Read as "bomb" when newer than
-- BOMB_MARKER_FRESH: must cover the full ~1.1s air time, yet a base float (6s
-- air, 10s cooldown) can never land within it after a prior bomb, so no
-- false-positive shockwave.
local BOMB_MARKER_ATTR = "BalloonBombShot"
local BOMB_MARKER_FRESH = 2.5

-- Where the balloon prop welds. Prefer the kart's BackMount attachment
-- (Karts.getMount with "back") so the artist places and orients it in
-- Studio; fall back to a body-local rear+up offset for karts that don't
-- have the mount yet. Local +X is the kart's REAR (visual forward is
-- local -X), so a positive X offset sits the balloons behind the seat.
local FALLBACK_BACK_STUDS = 4.0
local FALLBACK_UP_STUDS = 1.0

-- Placement tuning applied on TOP of whatever base (mount OR fallback) we
-- end up with, so you can dial the look in code without re-rigging
-- attachments in Studio. These apply in BOTH cases:
--   PROP_LIFT_STUDS : extra WORLD-up height (raise the balloons).
--   PROP_BACK_STUDS : extra shove toward the kart's REAR. Negative pushes
--                     forward -- flip the sign if the balloons land over
--                     the seat instead of behind it.
--   PROP_*_DEG      : extra rotation about the base's local axes. Use to
--                     flip a prop authored "the wrong way round" -- e.g.
--                     PROP_ROLL_DEG = 180 turns it upside-down. Tweak one
--                     axis at a time to see which corrects the orientation.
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
	-- Rotate about the base origin first, then nudge in world space so the
	-- lift/back knobs behave the same regardless of the base orientation.
	-- The kart's rear is body-local +X, i.e. body.CFrame.RightVector.
	local rotated = base * CFrame.Angles(
		math.rad(PROP_PITCH_DEG),
		math.rad(PROP_YAW_DEG),
		math.rad(PROP_ROLL_DEG)
	)
	return rotated
		+ Vector3.new(0, PROP_LIFT_STUDS, 0)
		+ body.CFrame.RightVector * PROP_BACK_STUDS
end

-- The prop's own connection point. The artist marks where the balloon
-- rope meets the kart with an Attachment on the BalloonTie part; we line
-- THAT up with the kart's BackMount instead of the model's bare pivot,
-- so the balloons hang exactly off the tie point regardless of where the
-- model's origin happens to sit. First matching name wins; nil = no tie
-- attachment, caller falls back to a plain pivot.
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

-- Pivot CFrame to pass to PivotTo so the prop's tie Attachment lands
-- exactly on `mountCF`. Derives the attachment's fixed offset from the
-- prop's current pivot, then back-solves the pivot that puts the
-- attachment at the mount. Returns mountCF unchanged when there's no tie
-- attachment (plain pivot-on-mount behaviour).
local function pivotAligningTie(currentPivot: CFrame, tie: Attachment?, mountCF: CFrame): CFrame
	if not tie then
		return mountCF
	end
	local tieRelativeToPivot = currentPivot:Inverse() * tie.WorldCFrame
	return mountCF * tieRelativeToPivot:Inverse()
end

-- Procedural fallback bunch when no authored Balloon asset exists. Built
-- AROUND the tie point `tieCF` (balloons clustered above it, a string
-- from the tie up to each), returned UNWELDED as (parts, root). The
-- caller welds them into a rigid assembly and joints that to the body so
-- the bunch sways with the same animator as the asset path. Offsets are
-- in tie-local space: X=right, Y=up the rope, Z=depth.
local function buildBalloons(tieCF: CFrame): ({ BasePart }, BasePart)
	local parts: { BasePart } = {}
	-- A fuller bunch so the balloons can pop one at a time, more often, instead
	-- of a few chunky pops. Clustered above the tie point with varied colors.
	local layout = {
		{ color = Color3.fromRGB(220, 60, 60),  offset = Vector3.new(-1.5, 4.2, 0.5) },
		{ color = Color3.fromRGB(240, 215, 70), offset = Vector3.new(-0.6, 5.0, -0.5) },
		{ color = Color3.fromRGB(70, 130, 230), offset = Vector3.new( 0.6, 5.0, 0.6) },
		{ color = Color3.fromRGB(90, 200, 110), offset = Vector3.new( 1.5, 4.2, -0.3) },
		{ color = Color3.fromRGB(235, 120, 220), offset = Vector3.new( 0.0, 5.7, 0.1) },
		{ color = Color3.fromRGB(255, 150, 70),  offset = Vector3.new(-0.2, 3.9, -0.6) },
	}
	-- Root = the top-center balloon (a stable, central pivot for the Motor6D).
	local ROOT_INDEX = 5
	local root: BasePart? = nil

	for i, info in layout do
		local balloon = Instance.new("Part")
		balloon.Name = "BalloonBoostVisual"
		balloon.Shape = Enum.PartType.Ball
		balloon.Size = Vector3.new(2.0, 2.4, 2.0)
		balloon.Material = Enum.Material.SmoothPlastic
		balloon.Color = info.color
		balloon.CanCollide = false
		balloon.CanQuery = false
		balloon.CanTouch = false
		balloon.Massless = true
		balloon.Anchored = false
		balloon.CFrame = tieCF * CFrame.new(info.offset)
		table.insert(parts, balloon)
		if i == ROOT_INDEX then root = balloon end

		-- String from the tie origin up to this balloon.
		local stringLen = math.max(info.offset.Magnitude - 0.2, 0.5)
		local str = Instance.new("Part")
		str.Name = "BalloonBoostString"
		str.Shape = Enum.PartType.Cylinder
		str.Size = Vector3.new(stringLen, 0.08, 0.08)
		str.Material = Enum.Material.SmoothPlastic
		str.Color = Color3.fromRGB(30, 30, 30)
		str.CanCollide = false
		str.CanQuery = false
		str.CanTouch = false
		str.Massless = true
		str.Anchored = false
		local midLocal = info.offset * 0.5
		local dir = info.offset.Unit
		local up = math.abs(dir.Y) < 0.99 and Vector3.yAxis or Vector3.xAxis
		local right = dir
		local fwdAxis = right:Cross(up).Unit
		local upAxis = fwdAxis:Cross(right).Unit
		str.CFrame = tieCF * CFrame.fromMatrix(midLocal, right, upAxis, fwdAxis)
		table.insert(parts, str)
	end

	return parts, (root or parts[1])
end

-- Balloon liveliness tuning. The bunch swings as a PURE-ROTATION pendulum
-- about the tie point, so the tie stays pinned to the BackMount and only
-- the balloons above move. No vertical bob (that would lift the tie off
-- the mount). Motion = a constant organic side-to-side rock so it's never
-- dead-still, plus a velocity-reactive lean that trails the bunch BACK
-- under acceleration and out through turns. Signs/amplitudes easy to flip.
local TWO_PI = math.pi * 2
local IDLE_ROCK_RAD = math.rad(7) -- amplitude of the resting side-to-side rock
local IDLE_FREQ_A_HZ = 0.6 -- two desynced frequencies for an organic, non-robotic sway
local IDLE_FREQ_B_HZ = 0.95
local LEAN_RAD_PER_STUD = math.rad(0.32) -- reactive lean per stud/s of kart speed
local LEAN_MAX_RAD = math.rad(30)
local LEAN_TAU = 0.16 -- lean smoothing; higher = lazier, more pendulum-y

-- Welds every part into a rigid bunch around `root`, then joints `root`
-- to the kart `body` with a Motor6D that pivots at the tie point
-- `tieCF`. Animating motor.Transform swings the whole bunch about that
-- pivot. Motor6D composes against the LIVE body CFrame each render frame,
-- so the bunch stays glued to the (kinematic, tilt-animated) kart no
-- matter the callback ordering -- we only ever write the local Transform.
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

-- Per-client RenderStepped sway until `deadline`. Derives the kart's
-- velocity from body motion frame-to-frame (no dependency on KartState)
-- and feeds it into a smoothed pendulum lean, layered over the idle rock
-- and buoyant bob. Self-disconnects when the assembly is gone or time's
-- up.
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
		-- Rotation about the tie point. Z tilt = forward/back, X tilt =
		-- side-to-side (matches the BackMount axes). Body forward is local
		-- -X, so accelerating forward gives localVel.X < 0; using +localVel.X
		-- here tilts the bunch BACKward (trailing behind), the opposite of
		-- the earlier wrong-way lean. Lateral motion (localVel.Z) leans it
		-- out through turns. Capped so a fast launch can't fold it flat.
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

-- Split the bunch's parts into N poppable groups so the balloons burst one at
-- a time instead of all fading together. Contiguous chunks: the procedural
-- layout is [balloon1, string1, balloon2, string2, ...], so 3 groups of 2 land
-- as clean balloon+string pairs. Authored assets just get chunked evenly.
-- One pop = one balloon (each unit is a balloon + its string). Six balloons →
-- six staggered pops across the float, so they burst frequently and singly
-- instead of in big chunks. Authored assets get chunked into this many groups.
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

-- One balloon popping: a bright ring flash plus a handful of tumbling neon
-- shreds that arc out and fall under gravity (so the bits drop toward the
-- ground). MOCK confetti for now — designers can swap in an authored
-- confetti/Pop-sound asset later; this is purely per-client cosmetic.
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
		-- Arc out + up, then gravity pulls the shreds down to the ground.
		bit.AssemblyLinearVelocity = Vector3.new(math.random(-12, 12), math.random(6, 18), math.random(-12, 12))
		bit.AssemblyAngularVelocity = Vector3.new(math.random(-25, 25), math.random(-25, 25), math.random(-25, 25))
		Debris:AddItem(bit, 1.8)
	end
end

-- Chunks of debris blasted OUTWARD along the ground from the impact, arcing up
-- a little then falling -- the shrapnel of the smash. Heavier/faster than the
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
		-- Mostly horizontal blast (low + far) with a small upward kick; gravity
		-- drops it back to the ground. Reach scaled to the big radius.
		bit.AssemblyLinearVelocity = out * (75 + math.random() * 55) + Vector3.new(0, math.random(10, 26), 0)
		bit.AssemblyAngularVelocity = Vector3.new(math.random(-30, 30), math.random(-30, 30), math.random(-30, 30))
		Debris:AddItem(bit, 1.5)
	end
end

-- The bomb's touchdown EXPLOSION. Layered for punch: a bright white core flash,
-- a fast outer shock ring + a second staggered ring, a low dust dome, and
-- shrapnel blasted out along the ground. Asset-authored "Slam" burst first,
-- procedural juice always layered so it reads even without an uploaded asset.
-- Purely cosmetic; the knockback is authoritative server-side. (`pos` = landing
-- point, `body` parents the sound.)
local function slamShockwave(pos: Vector3, body: BasePart, skinId: string?)
	Assets.spawnVFX("BalloonBoost", "Slam", workspace, CFrame.new(pos), 1.2, skinId)
	-- Bright instant flash core for the "blast" pop.
	local flash = VFX.burstSphere(pos, Color3.fromRGB(255, 245, 210), 0.5, 16, 0.18)
	flash.Transparency = 0.1
	-- Fast outer shock ring, then a second slightly-bigger ring on its heels.
	VFX.burstRing(pos, SLAM_COLOR, 0.5, BOMB_RADIUS, 0.45)
	VFX.burstSphere(pos, SLAM_COLOR, 1.2, BOMB_RADIUS * 0.55, 0.35)
	task.delay(0.06, function()
		VFX.burstRing(pos, Color3.fromRGB(255, 210, 110), 0.5, BOMB_RADIUS * 1.25, 0.55)
	end)
	-- Shrapnel out along the ground.
	slamDebris(pos, 26)
	-- Deep boom; fall back to a default explosion id so there's a thump even
	-- without an uploaded asset (mirrors Shockwave).
	Assets.playSoundWithFallback("BalloonBoost", "Slam", body, 1.0, "rbxassetid://138186576", 1.0, skinId)
end

return {
	Id = "BalloonBoost",
	Name = "Balloon Boost",
	Icon = "🎈",
	Description = "Lifts the kart high for a short float. Cast mid-drift for a Balloon Bomb — pop up and slam down, knocking nearby karts.",
	Cooldown = 10.0,
	Apply = function(state: Types.KartState)
		-- Lift first so the integrator's next surface raycast registers
		-- airborne -- same trick as Jump.luau (without it the grounded
		-- branch zeroes verticalVel before we ever leave the floor). Shared
		-- by both variants.
		state.position = state.position + Vector3.new(0, LIFT_STUDS, 0)
		state.onGround = false
		state.justLeftGround = true
		-- Launch along the kart's VELOCITY (travel) direction, not its facing --
		-- velDirAngle is where it's actually going (it lags yaw through a drift),
		-- so the leap follows momentum instead of where the nose points. Carries
		-- the current speed (philosophy: never freeze the player). Both variants.
		local fwd = MathUtil.forwardFromYaw(state.velDirAngle)
		state.airHorizontalVel = Vector3.new(fwd.X * state.velocity, 0, fwd.Z * state.velocity)

		-- SHIFT VARIANT: casting mid-drift is the Balloon BOMB. Phase 1 here -- a
		-- strong pop under LIGHT gravity floats the kart high. Phase 2 (the heavy
		-- slam) flips in at the apex via a timed mutation of this same live state
		-- table. No nose-down balloon tilt -- that's the floaty look, not a slam.
		-- The slam's knockback is authoritative (OnServerActivated). Landing
		-- (Integrator ~1630) clears the air modifiers if we touch down early.
		if state.drift and state.driftDir ~= 0 then
			-- Trim the forward carry so the pop goes UP and smashes nearly in
			-- place instead of sailing ahead.
			state.airHorizontalVel = state.airHorizontalVel * BOMB_FORWARD_KEEP
			state.verticalVel = BOMB_RISE_IMPULSE
			state.gravityScale = BOMB_RISE_GRAVITY
			state.gravityScaleUntil = os.clock() + BOMB_AIR_CAP
			state.airControl = BOMB_AIR_CONTROL
			state.airControlUntil = os.clock() + BOMB_AIR_CAP
			state.cameraFollowAirUntil = os.clock() + BOMB_AIR_CAP
			-- At the apex, ROCKET the kart straight down -- an instant negative
			-- verticalVel (not a gentle gravity accel) plus heavy gravity, so it
			-- spikes into the ground explosively. Mutating the live state table
			-- from a delayed closure is safe on the owner's client -- its
			-- integrator reads this same table each tick. Guard: skip if we've
			-- already landed (early touchdown), since the integrator clears these
			-- on the landing edge.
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
		-- Why: balloons should feel like balloons — without scaling
		-- gravity the kart just does a fast arc. Cutting gravity to
		-- ~22% lets the impulse carry it up fast and then float down
		-- slowly. The integrator auto-clears both fields at the Until.
		state.gravityScale = GRAVITY_SCALE
		state.gravityScaleUntil = os.clock() + FLOAT_DURATION
		state.airControl = AIR_CONTROL
		state.airControlUntil = os.clock() + FLOAT_DURATION
		-- Camera tracks altitude tightly for the whole float so the
		-- player can see where they're flying instead of looking up at
		-- their own kart while the camera holds ground level. Held a touch
		-- past the float so the balloons finish fading before the camera
		-- eases back in.
		state.cameraFollowAirUntil = os.clock() + FLOAT_DURATION + CAMERA_RETURN_DELAY
		-- Rear-mounted balloons lift the back of the kart -> nose-down
		-- cosmetic tilt for the whole float (ChassisTilt reads this).
		KartAnim.stage(state, { name = "BalloonTilt", duration = FLOAT_DURATION })
	end,
	-- Authoritative slam knockback for the BOMB variant. Runs once on the
	-- server. We only bomb when the cast happened mid-drift -- the driver's live
	-- drift state replicates to the server as the "Drifting" attribute (set in
	-- KartService Net/Inbound). The shove is deferred to TOUCHDOWN (not cast
	-- time, unlike Shockwave) so it reads as the slam landing: watch the
	-- replicated OnGround attribute, arm once airborne, detonate on the next
	-- ground contact, with a timer backstop if the landing edge never reports.
	OnServerActivated = function(ownerId: number)
		local kart = Karts.findByOwner(ownerId)
		if not kart then return end
		if kart:GetAttribute("Drifting") ~= true then return end
		local body = Karts.getBody(kart)
		if not body then return end

		-- Cross-machine marker so every client's landing handler draws the slam
		-- shockwave (read at landing, by when it's replicated everywhere).
		kart:SetAttribute(BOMB_MARKER_ATTR, workspace:GetServerTimeNow())

		local detonated = false
		local conn: RBXScriptConnection? = nil
		-- Already airborne when we cast (e.g. cast off a ramp): arm immediately.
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
				-- Degenerate (kart on the origin): shove it somewhere horizontal.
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
		-- Backstop: if the landing edge never replicates, detonate anyway so the
		-- bomb always pays off (and the connection is cleaned up).
		task.delay(BOMB_AIR_CAP, detonate)
	end,

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		-- Cosmetic skin overlay (balloon model / launch burst / sounds). nil =
		-- default look; gameplay is identical regardless of skin.
		local skinId = Karts.getSkin(kart, "BalloonBoost")

		-- Launch burst at the ground for the upward leap.
		local groundPos = body.Position - Vector3.new(0, 1.5, 0)
		if not Assets.spawnVFX("BalloonBoost", "LaunchBurst", workspace, CFrame.new(groundPos), 1.2, skinId) then
			VFX.burstRing(groundPos, LAUNCH_COLOR, 1, 12, 0.55)
			VFX.burstSphere(groundPos, LAUNCH_COLOR, 1, 6, 0.4)
		end
		Assets.playSound("BalloonBoost", "Liftoff", body, 0.7, skinId)

		-- Balloon prop: prefer asset, else procedural balloons. Mount at the
		-- kart's BackMount attachment (artist-placed) so the balloons sit at
		-- the rear; falls back to a body-local rear offset.
		local mountCF = balloonMountCFrame(kart, body)
		local deadline = os.clock() + FLOAT_DURATION
		local spawned: { Instance } = {}

		-- Resolve the bunch into (root part, all parts, tie-point world CFrame).
		-- The tie point is the Motor6D pivot the bunch swings from.
		local root: BasePart? = nil
		local parts: { BasePart } = {}
		local tieCF = mountCF

		-- Accept either "Balloon" or "Balloons" as the asset name so the
		-- model name doesn't have to be exact.
		local clone = Assets.get("BalloonBoost", "Models/Balloon", skinId)
			or Assets.get("BalloonBoost", "Models/Balloons", skinId)
		if clone then
			scrubCollidable(clone)
			if clone:IsA("Model") then
				-- Align the BalloonTie attachment to the mount, then collect
				-- every part. Root = the tie part (so the swing pivots there);
				-- fall back to PrimaryPart / first part if there's no tie.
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
				-- Unknown asset type: just parent it, no animation.
				clone.Parent = body
			end
			table.insert(spawned, clone)
		else
			parts, root = buildBalloons(mountCF)
			for _, p in parts do
				scrubCollidable(p)
				p.Parent = body
				table.insert(spawned, p)
			end
		end

		-- Make the bunch a touch see-through. max() so any part the artist
		-- authored as MORE transparent keeps its value.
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

		-- Balloons burst one at a time across the float (instead of fading all at
		-- once): you start with the full bunch and are down to your LAST balloon
		-- right before you drop. Each pop bursts confetti + a pop sound; the
		-- shreds fall under gravity. Physics is unchanged — purely cosmetic.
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
					p.Transparency = 1 -- visually gone; the part is freed at final cleanup
					if not soundPlayed then
						-- MOCK: add an authored "Pop" sound asset later; silent if absent.
						Assets.playSound("BalloonBoost", "Pop", p, 0.6, skinId)
						soundPlayed = true
					end
				end
			end
		end

		-- Is THIS cast the drift-variant bomb? The server stamps a fresh marker
		-- in OnServerActivated; it has replicated by the apex (~1.5s), so callers
		-- that fire after takeoff can rely on it. (The broadcast that triggers
		-- OnActivated races ahead of the stamp, so we never read it at t=0.)
		local function isBombNow(): boolean
			local stamp = kart:GetAttribute(BOMB_MARKER_ATTR)
			return typeof(stamp) == "number"
				and workspace:GetServerTimeNow() - stamp <= BOMB_MARKER_FRESH
		end

		local unitCount = #units

		-- BOMB: the balloons all POP IN THE AIR at the apex (then gravity flips
		-- heavy and the kart slams down empty). Scheduled for every cast but
		-- gated on isBombNow so a base float ignores it.
		task.delay(BOMB_HANG_TIME, function()
			if not isBombNow() then return end
			for i = 1, unitCount do
				popUnit(i)
			end
		end)

		-- Base FLOAT only: stagger pops so exactly one balloon remains for the
		-- final stretch (pop at 2s -> 2 left, 4s -> 1 left; last on landing). A
		-- bomb suppresses these -- its balloons burst together at the apex above.
		for i = 1, unitCount - 1 do
			task.delay(FLOAT_DURATION * (i / unitCount), function()
				if isBombNow() then return end
				popUnit(i)
			end)
		end

		-- End: pop whatever's left (the last balloon at full duration, or ALL
		-- remaining on an early landing — "every balloon pops as you come down"),
		-- then free the assembly + trail. Idempotent; fires from EITHER the
		-- duration cap OR landing, whichever is first.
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
			-- BOMB landing: draw the touchdown shockwave at the kart. By landing
			-- the marker has replicated to every client (synced GetServerTimeNow
			-- makes the freshness check cross-machine). The balloons already
			-- popped in the air at the apex, so this is just the slam.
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

		-- Early end the instant the kart touches down. Watch the kart's OnGround
		-- attribute: arm once we've actually left the ground (or if we cast while
		-- already airborne), then end on the next ground contact. (The driver's
		-- own integrator independently clears the float physics on the same
		-- landing edge; this just clears the visuals.)
		local armed = kart:GetAttribute("OnGround") == false
		landConn = kart:GetAttributeChangedSignal("OnGround"):Connect(function()
			local onGround = kart:GetAttribute("OnGround")
			if onGround == false then
				armed = true
			elseif onGround == true and armed then
				endFloat()
			end
		end)
	end,
}
