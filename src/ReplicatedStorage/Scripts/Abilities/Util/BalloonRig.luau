--!strict
local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Types = require(script.Parent.Parent.Parent.Kart:WaitForChild("Types"))
local MathUtil = require(script.Parent.Parent.Parent.Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local KartAnim = require(script.Parent.Parent.Parent.Kart:WaitForChild("KartAnim"))
local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local Karts = require(script.Parent:WaitForChild("Karts"))
local Assets = require(script.Parent:WaitForChild("Assets"))
local VFX = require(script.Parent:WaitForChild("VFX"))
local Mockups = require(script.Parent:WaitForChild("Mockups"))

local BalloonRig = {}

-- Tags balloon parts as "part of the kart, not a wall" so other karts' wall-sweeps don't bounce.
local KART_PROBE_TAG = "KartProbe"

-- Scrub collision/query flags on every descendant BasePart. Idempotent.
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

-- LIFT_STUDS: instant nudge so the next surface raycast reads airborne (else the grounded
-- branch zeroes verticalVel and eats the launch). Must clear GroundContactEpsilon (1.5) with margin.
local LIFT_STUDS = 4.0
local VERTICAL_IMPULSE = 40
local FLOAT_DURATION = 6.0
local GRAVITY_SCALE = 0.22
-- CAMERA_RETURN_DELAY > BALLOON_FADE_TIME so balloons are gone before the camera moves.
local BALLOON_FADE_TIME = 0.35
local CAMERA_RETURN_DELAY = 0.6
-- 1.0 = full air control so the kart stays pilotable mid-float.
local AIR_CONTROL = 1.0
local LAUNCH_COLOR = Color3.fromRGB(255, 200, 120)

-- Authored VFX nodes under AbilityAssets/BalloonBoost/VFX. Any missing one falls back to procedural.
local VFX_AIR_UP = "Air Up Effect"
local VFX_WIND = "Wind Effects"
local VFX_POP = "Pop Effect"
local VFX_POP_SMOKE = "Pop Smoke"
local VFX_FULL_POP = "FullPopEffect"

-- Balloon weld base: the BackMount attachment, else a body-local rear+up offset.
-- Kart rear = body-local +X (visual forward is -X).
local FALLBACK_BACK_STUDS = 4.0
local FALLBACK_UP_STUDS = 1.0

-- Placement tuning on TOP of the base. LIFT = world-up; BACK = toward rear; *_DEG = rotation about base axes.
local PROP_LIFT_STUDS = 0.0
local PROP_BACK_STUDS = 0.0
-- 0 = opaque, 1 = invisible.
local BALLOON_TRANSPARENCY = 0.5
-- Pitch the bunch backward about the tie so it leans behind the kart. Positive = lean back.
local PROP_PITCH_DEG = 22
local PROP_YAW_DEG = 0
local PROP_ROLL_DEG = 0

local function balloonMountCFrame(kart: Model, body: BasePart): CFrame
	local mount = Karts.getMount(kart, "BalloonBoost", "back")
	local basePos = if mount
		then mount.WorldCFrame.Position
		else (body.CFrame * CFrame.new(FALLBACK_BACK_STUDS, FALLBACK_UP_STUDS, 0)).Position
	-- Yaw-align to the kart's ACTUAL forward (body-local -X, NOT -Z) else the pitch lean tips sideways.
	local forward = -body.CFrame.RightVector
	local flat = Vector3.new(forward.X, 0, forward.Z)
	if flat.Magnitude < 1e-3 then
		flat = -body.CFrame.LookVector
	end
	local base = CFrame.lookAt(basePos, basePos + flat.Unit)
	-- Rotate about the base origin, then nudge in world space so lift/back behave the same regardless of orientation.
	local rotated = base * CFrame.Angles(
		math.rad(PROP_PITCH_DEG),
		math.rad(PROP_YAW_DEG),
		math.rad(PROP_ROLL_DEG)
	)
	return rotated
		+ Vector3.new(0, PROP_LIFT_STUDS, 0)
		+ body.CFrame.RightVector * PROP_BACK_STUDS
end

-- Connection point: a BalloonTie Attachment lined up with the BackMount (not the model's
-- bare pivot) so the balloons hang off the tie. First matching name wins; nil = plain pivot.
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


-- Balloon liveliness: a pure-rotation pendulum about the tie (no vertical bob, which would
-- lift the tie off the mount). Idle rock + a velocity-reactive lean.
local TWO_PI = math.pi * 2
local IDLE_ROCK_RAD = math.rad(7) -- resting side-to-side rock (roll) amplitude
local IDLE_BOB_RAD = math.rad(4) -- resting fore/aft sway (pitch) amplitude
local IDLE_YAW_RAD = math.rad(5) -- gentle swivel so the bunch isn't stiff
local IDLE_FREQ_A_HZ = 0.6 -- desynced frequencies so the float never visibly loops
local IDLE_FREQ_B_HZ = 0.95
local IDLE_FREQ_C_HZ = 0.5
local IDLE_FREQ_D_HZ = 0.37
local LEAN_RAD_PER_STUD = math.rad(0.28) -- reactive lean per stud/s of kart speed
local LEAN_MAX_RAD = math.rad(22) -- cap so a fast launch doesn't fold it flat
local LEAN_TAU = 0.16 -- lean smoothing; higher = lazier, more pendulum-y

-- Welds every part into a rigid bunch around `root`, then joints it to `body` with a
-- Motor6D pivoting at `tieCF`; animating motor.Transform swings the bunch. Motor6D
-- composes against the live body CFrame each frame, so the bunch stays glued.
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
		-- Rotate about the tie: Z tilt = fore/back, X tilt = side-to-side. Body forward = -X,
		-- so negate localVel.X so accelerating forward leans the bunch BACK, not over the kart.
		local targetFB = math.clamp(-localVel.X * LEAN_RAD_PER_STUD, -LEAN_MAX_RAD, LEAN_MAX_RAD)
		local targetLR = math.clamp(localVel.Z * LEAN_RAD_PER_STUD, -LEAN_MAX_RAD, LEAN_MAX_RAD)
		local a = MathUtil.expAlpha(dt, LEAN_TAU)
		leanFB += (targetFB - leanFB) * a
		leanLR += (targetLR - leanLR) * a
		-- Idle float: rock (roll) + fore/aft sway (pitch) + swivel (yaw), all desynced so it never loops.
		local idleLR = (math.sin(t * IDLE_FREQ_A_HZ * TWO_PI) * 0.7
			+ math.sin(t * IDLE_FREQ_B_HZ * TWO_PI + 1.3) * 0.3) * IDLE_ROCK_RAD
		local idleFB = math.sin(t * IDLE_FREQ_C_HZ * TWO_PI + 0.6) * IDLE_BOB_RAD
		local idleYaw = math.sin(t * IDLE_FREQ_D_HZ * TWO_PI) * IDLE_YAW_RAD
		-- Tie frame: X = side axis (pitch), Z = forward axis (roll), Y = up (yaw).
		motor.Transform = CFrame.Angles(leanFB + idleFB, idleYaw, leanLR + idleLR)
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

-- Split the bunch into N poppable groups so balloons burst one at a time across the float.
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

-- True if `p` is a string/tail (named like one, a Cylinder, or long-and-thin), not a balloon.
local STRING_NAME_HINTS = { "string", "tie", "tail", "cord", "knot", "thread" }
local function isTail(p: BasePart): boolean
	local n = string.lower(p.Name)
	for _, hint in STRING_NAME_HINTS do
		if string.find(n, hint, 1, true) then
			return true
		end
	end
	if p:IsA("Part") and p.Shape == Enum.PartType.Cylinder then
		return true
	end
	local s = p.Size
	local maxd = math.max(s.X, s.Y, s.Z)
	local mind = math.min(s.X, s.Y, s.Z)
	return maxd > 1.5 and mind <= 0.4 and mind <= 0.25 * maxd
end

-- Group parts so each balloon bursts WITH its own string: each non-tail part seeds a unit,
-- each tail joins its nearest balloon. Falls back to even chunks if nothing reads as a balloon.
local function proximityUnits(allParts: { BasePart }): { { BasePart } }
	local balloons: { BasePart } = {}
	local tails: { BasePart } = {}
	for _, p in allParts do
		if isTail(p) then
			table.insert(tails, p)
		else
			table.insert(balloons, p)
		end
	end
	if #balloons == 0 then
		return chunkUnits(allParts, POP_GROUPS)
	end
	local units: { { BasePart } } = {}
	for i, b in balloons do
		units[i] = { b }
	end
	for _, t in tails do
		local best, bestD = 1, math.huge
		for i, b in balloons do
			local d = (t.Position - b.Position).Magnitude
			if d < bestD then
				bestD, best = d, i
			end
		end
		table.insert(units[best], t)
	end
	return units
end

-- Prefer the authored sub-model layout (each balloon is its own Model): group parts by
-- parent Model, fold string-only/loose parts into the nearest balloon. Falls back to proximity.
local function buildPopUnits(allParts: { BasePart }): { { BasePart } }
	local byModel: { [Instance]: { BasePart } } = {}
	local order: { Instance } = {}
	local loose: { BasePart } = {}
	for _, p in allParts do
		local par = p.Parent
		if par and par:IsA("Model") then
			if not byModel[par] then
				byModel[par] = {}
				table.insert(order, par)
			end
			table.insert(byModel[par], p)
		else
			table.insert(loose, p)
		end
	end
	if #order < 2 then
		return proximityUnits(allParts)
	end
	local function hasBalloon(u: { BasePart }): boolean
		for _, p in u do
			if not isTail(p) then
				return true
			end
		end
		return false
	end
	local main: { { BasePart } } = {}
	local leftover: { BasePart } = {}
	for _, m in order do
		local u = byModel[m]
		if hasBalloon(u) then
			table.insert(main, u)
		else
			for _, p in u do
				table.insert(leftover, p)
			end
		end
	end
	for _, p in loose do
		table.insert(leftover, p)
	end
	if #main == 0 then
		return proximityUnits(allParts)
	end
	for _, p in leftover do
		local best, bestD = main[1], math.huge
		for _, u in main do
			for _, q in u do
				local d = (p.Position - q.Position).Magnitude
				if d < bestD then
					bestD, best = d, u
				end
			end
		end
		table.insert(best, p)
	end
	return main
end

-- One balloon popping: a ring flash + tumbling neon confetti. Per-client cosmetic.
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
		bit.Parent = MatchScene.localVfxParent()
		bit.AssemblyLinearVelocity = Vector3.new(math.random(-12, 12), math.random(6, 18), math.random(-12, 12))
		bit.AssemblyAngularVelocity = Vector3.new(math.random(-25, 25), math.random(-25, 25), math.random(-25, 25))
		Debris:AddItem(bit, 1.8)
	end
end

-- ── authored VFX helpers ─────────────────────────────────────────────────────

-- Fire every ParticleEmitter under `root` once, honoring its authored @EmitCount.
local function burstEmitters(root: Instance)
	local function fire(d: Instance)
		if d:IsA("ParticleEmitter") then
			local n = d:GetAttribute("EmitCount")
			d:Emit(if typeof(n) == "number" and n > 0 then n else 10)
		end
	end
	fire(root)
	for _, d in root:GetDescendants() do
		fire(d)
	end
end

-- Longest emitter lifetime under `root`, so we free the host only after it finishes.
local function maxEmitterLifetime(root: Instance): number
	local m = 0.5
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			m = math.max(m, d.Lifetime.Max)
		end
	end
	return m
end

-- One-shot burst of an authored VFX node (Attachment / Part / Model) at a world
-- CFrame. Attachments ride a temp invisible anchor part. Returns true if the asset
-- existed, so the caller can skip its procedural fallback.
local function spawnAuthoredBurst(name: string, worldCF: CFrame, skinId: string?, tint: Color3?): boolean
	local clone = Assets.get("BalloonBoost", "VFX/" .. name, skinId)
	if not clone then
		return false
	end
	local toClean: Instance = clone
	if clone:IsA("Attachment") then
		local host = Instance.new("Part")
		host.Anchored = true
		host.CanCollide = false
		host.CanQuery = false
		host.CanTouch = false
		host.Transparency = 1
		host.Size = Vector3.one
		host.CFrame = worldCF
		clone.Parent = host
		host.Parent = MatchScene.localVfxParent()
		toClean = host
	elseif clone:IsA("BasePart") then
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
		clone.CFrame = worldCF
		clone.Parent = MatchScene.localVfxParent()
	elseif clone:IsA("Model") then
		if clone.PrimaryPart then clone:PivotTo(worldCF) end
		clone.Parent = MatchScene.localVfxParent()
	else
		clone:Destroy()
		return false
	end
	-- Recolor every emitter to the balloon's colour so a blue balloon pops blue, etc.
	if tint then
		local seq = ColorSequence.new(tint)
		local function recolor(d: Instance)
			if d:IsA("ParticleEmitter") then d.Color = seq end
		end
		recolor(clone)
		for _, d in clone:GetDescendants() do recolor(d) end
	end
	burstEmitters(clone)
	Debris:AddItem(toClean, maxEmitterLifetime(clone) + 0.4)
	return true
end

-- Mount a sustained authored VFX (Attachment/Part) on the body, enabled. Returns a
-- cleanup that disables the emitters and frees it after they fade — or nil if absent.
local function mountSustainedVfx(name: string, body: BasePart, skinId: string?): (() -> ())?
	local clone = Assets.get("BalloonBoost", "VFX/" .. name, skinId)
	if not clone then
		return nil
	end
	if clone:IsA("BasePart") then
		scrubCollidable(clone)
		clone.Anchored = false
		clone.CFrame = body.CFrame
		local w = Instance.new("WeldConstraint")
		w.Part0 = body
		w.Part1 = clone
		w.Parent = clone
	end
	clone.Parent = body
	local function setEnabled(on: boolean)
		if clone:IsA("ParticleEmitter") then clone.Enabled = on end
		for _, d in clone:GetDescendants() do
			if d:IsA("ParticleEmitter") then d.Enabled = on end
		end
	end
	setEnabled(true)
	return function()
		setEnabled(false)
		Debris:AddItem(clone, maxEmitterLifetime(clone) + 0.4)
	end
end

function BalloonRig.apply(state: Types.KartState)
		-- Lift first so the next surface raycast registers airborne (else the grounded
		-- branch zeroes verticalVel before we leave the floor).
		state.position = state.position + Vector3.new(0, LIFT_STUDS, 0)
		state.onGround = false
		state.justLeftGround = true
		-- Launch along VELOCITY (velDirAngle lags yaw through a drift), not facing, so
		-- the leap follows momentum. Carries current speed (never freeze the player).
		-- BUT if the player was REVERSING (velocity < 0), following backward momentum
		-- strands the float going backward — you can't thrust forward and you land still
		-- reversing. A balloon is an escape leap, so flip it FORWARD along facing and
		-- clear the reverse velocity so steering/landing read forward.
		local launchSpeed = state.velocity
		local launchAngle = state.velDirAngle
		if launchSpeed < 0 then
			launchSpeed = -launchSpeed
			launchAngle = state.yaw
			state.velocity = launchSpeed
			state.velDirAngle = state.yaw
		end
		local fwd = MathUtil.forwardFromYaw(launchAngle)
		state.airHorizontalVel = Vector3.new(fwd.X * launchSpeed, 0, fwd.Z * launchSpeed)

		-- Gentle defensive float.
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

-- One balloon rig per owner. Cooldown (10) > FLOAT_DURATION (6) already prevents overlap, but
-- ending the owner's prior float before building a new one makes "replace, don't stack" hold by
-- construction — so a cooldown change or force-cast can't leave two bunches + two sway loops.
local activeByOwner: { [number]: () -> () } = {}

function BalloonRig.onActivated(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local prevEnd = activeByOwner[ownerId]
		if prevEnd then prevEnd() end

		-- Cosmetic skin overlay; nil = default look.
		local skinId = Karts.getSkin(kart, "BalloonBoost")

		-- Launch flash: authored "Air Up Effect" (speed lines) if present, else the
		-- legacy LaunchBurst asset, else procedural rings at the ground.
		if not spawnAuthoredBurst(VFX_AIR_UP, body.CFrame, skinId) then
			local groundPos = body.Position - Vector3.new(0, 1.5, 0)
			if not Assets.spawnVFX("BalloonBoost", "LaunchBurst", MatchScene.localVfxParent(), CFrame.new(groundPos), 1.2, skinId) then
				VFX.burstRing(groundPos, LAUNCH_COLOR, 1, 12, 0.55)
				VFX.burstSphere(groundPos, LAUNCH_COLOR, 1, 6, 0.4)
			end
		end
		Assets.playSound("BalloonBoost", "Liftoff", body, 0.7, skinId)

		-- Wind streaks for the whole float (authored; nil if absent).
		local stopWind = mountSustainedVfx(VFX_WIND, body, skinId)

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
		local units = buildPopUnits(parts)
		local popped: { boolean } = {}
		local function popUnit(i: number)
			if popped[i] then return end
			local unit = units[i]
			if not unit then return end
			popped[i] = true
			-- The balloon head (not its string) drives the pop colour + position.
			local head: BasePart? = nil
			for _, p in unit do
				if p.Parent and not isTail(p) then
					head = p
					break
				end
			end
			head = head or unit[1]
			if head and head.Parent then
				local at = CFrame.new(head.Position)
				if not spawnAuthoredBurst(VFX_POP, at, skinId, head.Color) then
					popBurst(head.Position, head.Color)
				end
				spawnAuthoredBurst(VFX_POP_SMOKE, at, skinId)
				Assets.playSound("BalloonBoost", "Pop", body, 0.6, skinId)
			end
			-- Remove the whole balloon (head + string) so nothing — and no leftover
			-- Highlight outline — lingers. Keep the rig root (it carries the Motor6D);
			-- just hide it, it's freed with the bunch at endFloat.
			for _, p in unit do
				if p.Parent then
					if p == root then
						p.Transparency = 1
					else
						p:Destroy()
					end
				end
			end
		end

		local unitCount = #units

		-- Stagger pops so one balloon remains for the final stretch.
		for i = 1, unitCount - 1 do
			task.delay(FLOAT_DURATION * (i / unitCount), function()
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
			if activeByOwner[ownerId] == endFloat then activeByOwner[ownerId] = nil end
			if landConn then
				landConn:Disconnect()
				landConn = nil
			end
			for i = 1, unitCount do
				popUnit(i)
			end
			-- Finale burst + stop the wind streaks.
			spawnAuthoredBurst(VFX_FULL_POP, body.CFrame, skinId)
			if stopWind then stopWind() end
			for _, inst in spawned do
				if inst.Parent then
					for _, d in inst:GetDescendants() do
						if d:IsA("ParticleEmitter") then d.Enabled = false end
					end
					Debris:AddItem(inst, 0.6) -- let trail particles finish, then free
				end
			end
		end

		activeByOwner[ownerId] = endFloat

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
