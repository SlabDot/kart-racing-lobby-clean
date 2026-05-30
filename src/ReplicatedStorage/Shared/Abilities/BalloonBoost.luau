--!strict
local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")

local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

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
-- LIFT_STUDS is ONLY the minimal nudge needed to make the next surface
-- raycast read airborne (must exceed GroundContactEpsilon = 1.5 in
-- SurfaceFollow) so the integrator stops zeroing verticalVel. Keep it
-- small -- a big lift here teleports the kart up in a single frame
-- instead of letting the impulse carry it. The actual rise comes from
-- VERTICAL_IMPULSE under cut gravity: a gentler impulse means the kart
-- eases up like a balloon catching air rather than rocketing skyward.
local LIFT_STUDS = 2.0
local VERTICAL_IMPULSE = 26
local FLOAT_DURATION = 6.0
local GRAVITY_SCALE = 0.22
-- Why: ungated air physics freeze throttle. 1.0 = full ground-feel yaw
-- rate + snappy velocity bend + thrust slightly stronger than ground
-- (1.4x BaseAccel) so the kart feels actively pilotable mid-float, not
-- just nudged.
local AIR_CONTROL = 1.0
local LAUNCH_COLOR = Color3.fromRGB(255, 200, 120)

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
local PROP_LIFT_STUDS = 6.0
local PROP_BACK_STUDS = 0.0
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
	local layout = {
		{ color = Color3.fromRGB(220, 60, 60),  offset = Vector3.new(-1.1, 4.5, 0.6) },
		{ color = Color3.fromRGB(240, 215, 70), offset = Vector3.new( 0.0, 5.2, 0.0) },
		{ color = Color3.fromRGB(70, 130, 230), offset = Vector3.new( 1.1, 4.5, 0.6) },
	}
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
		if i == 2 then root = balloon end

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

-- Balloon liveliness tuning. The whole bunch swings as a pendulum from
-- the tie point: a buoyant vertical bob, a constant organic idle rock so
-- it's never dead-still, and a velocity-reactive lean so the balloons
-- trail behind the kart's acceleration and swing out through turns. All
-- amplitudes are easy to flip in sign / scale if a direction reads wrong.
local TWO_PI = math.pi * 2
local BOB_AMP_STUDS = 0.22
local BOB_FREQ_HZ = 1.5
local IDLE_ROCK_RAD = math.rad(5)
local IDLE_FREQ_X_HZ = 0.85
local IDLE_FREQ_Z_HZ = 1.25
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
	local leanX, leanZ = 0, 0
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
		-- Body forward is local -X. Balloons trail BEHIND motion: leaning
		-- back (about Z) when accelerating forward, sideways (about X)
		-- through turns. Capped so a fast launch doesn't fold them flat.
		local targetZ = math.clamp(-localVel.X * LEAN_RAD_PER_STUD, -LEAN_MAX_RAD, LEAN_MAX_RAD)
		local targetX = math.clamp(localVel.Z * LEAN_RAD_PER_STUD, -LEAN_MAX_RAD, LEAN_MAX_RAD)
		local a = 1 - math.exp(-dt / LEAN_TAU)
		leanX += (targetX - leanX) * a
		leanZ += (targetZ - leanZ) * a
		local idleX = math.sin(t * IDLE_FREQ_X_HZ * TWO_PI) * IDLE_ROCK_RAD
		local idleZ = math.cos(t * IDLE_FREQ_Z_HZ * TWO_PI) * IDLE_ROCK_RAD
		local bob = math.sin(t * BOB_FREQ_HZ * TWO_PI) * BOB_AMP_STUDS
		motor.Transform = CFrame.new(0, bob, 0) * CFrame.Angles(leanX + idleX, 0, leanZ + idleZ)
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

return {
	Id = "BalloonBoost",
	Name = "Balloon Boost",
	Icon = "🎈",
	Description = "Attaches balloons to the kart, lifting it high above the ground for a short float.",
	Cooldown = 10.0,
	Apply = function(state: Types.KartState)
		-- Lift first so the integrator's next surface raycast registers
		-- airborne -- same trick as Jump.luau (without it the grounded
		-- branch zeroes verticalVel before we ever leave the floor).
		state.position = state.position + Vector3.new(0, LIFT_STUDS, 0)
		state.verticalVel = VERTICAL_IMPULSE
		state.onGround = false
		state.justLeftGround = true
		local fwd = Vector3.new(-math.cos(state.yaw), 0, math.sin(state.yaw))
		state.airHorizontalVel = Vector3.new(fwd.X * state.velocity, 0, fwd.Z * state.velocity)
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
		-- their own kart while the camera holds ground level.
		state.cameraFollowAirUntil = os.clock() + FLOAT_DURATION
		-- Rear-mounted balloons lift the back of the kart -> nose-down
		-- cosmetic tilt for the whole float (ChassisTilt reads this).
		state.balloonTiltUntil = os.clock() + FLOAT_DURATION
	end,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart then return end
		local body = Karts.getBody(kart)
		if not body then return end

		-- Launch burst at the ground for the upward leap.
		local groundPos = body.Position - Vector3.new(0, 1.5, 0)
		if not Assets.spawnVFX("BalloonBoost", "LaunchBurst", workspace, CFrame.new(groundPos), 1.2) then
			VFX.burstRing(groundPos, LAUNCH_COLOR, 1, 12, 0.55)
			VFX.burstSphere(groundPos, LAUNCH_COLOR, 1, 6, 0.4)
		end
		Assets.playSound("BalloonBoost", "Liftoff", body, 0.7)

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
		local clone = Assets.get("BalloonBoost", "Models/Balloon")
			or Assets.get("BalloonBoost", "Models/Balloons")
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

		-- Joint the bunch to the body and start the per-client sway.
		if root and #parts > 0 then
			local motor = jointAssemblyToBody(body, root, parts, tieCF)
			animateAssembly(body, motor, deadline)
		end

		local trail = buildFloatTrail(body)
		table.insert(spawned, trail)

		task.delay(FLOAT_DURATION, function()
			for _, inst in spawned do
				if inst.Parent then
					for _, d in inst:GetDescendants() do
						if d:IsA("ParticleEmitter") then d.Enabled = false end
					end
					Debris:AddItem(inst, 1)
				end
			end
		end)
	end,
}
