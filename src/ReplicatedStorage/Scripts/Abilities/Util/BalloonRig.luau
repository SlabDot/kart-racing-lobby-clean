--!strict
local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Types = require(script.Parent.Parent.Parent.Kart:WaitForChild("Types"))
local MathUtil = require(script.Parent.Parent.Parent.Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local KartAnim = require(script.Parent.Parent.Parent.Kart:WaitForChild("KartAnim"))
local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local Network = require(script.Parent.Parent.Parent:WaitForChild("Network"))
local Karts = require(script.Parent:WaitForChild("Karts"))
local Assets = require(script.Parent:WaitForChild("Assets"))
local VFX = require(script.Parent:WaitForChild("VFX"))
local Mockups = require(script.Parent:WaitForChild("Mockups"))

local BalloonRig = {}

-- The caster's own machine owns when the float really ended (the landing edge is simulated per
-- client), and the recharge only starts there. Every other copy stays quiet.
local function reportFinished(ownerId: number)
	local me = Players.LocalPlayer
	if not (RunService:IsClient() and me and me.UserId == ownerId) then return end
	task.spawn(function()
		Network:FireServer("AbilityFinished", "BalloonBoost")
	end)
end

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

-- Weld (JointInstance), NOT WeldConstraint: Model:ScaleTo rescales a Weld's C0 but not a
-- WeldConstraint's captured offset, so MiniMode/GiantMode would snap the prop back to the
-- full-size offset while its parts shrink.
local function weldJoint(parent: BasePart, child: BasePart)
	local w = Instance.new("Weld")
	w.Part0 = parent
	w.Part1 = child
	w.C0 = parent.CFrame:Inverse() * child.CFrame
	w.Parent = child
end

-- LIFT_STUDS: instant nudge so the next surface raycast reads airborne (else the grounded
-- branch zeroes verticalVel and eats the launch). Must clear GroundContactEpsilon (1.5) with margin.
local LIFT_STUDS = 4.0
-- Higher launch + weaker gravity + longer cap = "more up, floats longer". apex ~= impulse^2 /
-- (2*175*GRAVITY_SCALE); FLOAT_DURATION caps the hang so raising it lets the taller arc play out.
local VERTICAL_IMPULSE = 44
local FLOAT_DURATION = 6.0
local GRAVITY_SCALE = 0.13
-- CAMERA_RETURN_DELAY > BALLOON_FADE_TIME so balloons are gone before the camera moves.
local BALLOON_FADE_TIME = 0.35
local CAMERA_RETURN_DELAY = 0.6
-- 1.0 = full air control so the kart stays pilotable mid-float.
local AIR_CONTROL = 1.0
-- Overspeed bleed. Studs/s reads 1:1 as km/h on the speedometer, so a kart that leaves the ground
-- above OVERSPEED_ENTRY loses the excess smoothly across OVERSPEED_BLEED_TIME instead of parking a
-- boosted top speed in the air where nothing can contest it. Rate is derived per cast so the bleed
-- always lands on the target inside the float, whatever speed it started from.
local OVERSPEED_ENTRY = 200
local OVERSPEED_TARGET = 166
local OVERSPEED_BLEED_TIME = 4.5
local LAUNCH_COLOR = Color3.fromRGB(255, 200, 120)

-- The ability declares this as its in-use window, so the recharge starts on touchdown.
function BalloonRig.floatSeconds(): number
	return FLOAT_DURATION
end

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

-- `o` lets a prop override the balloon-tuned placement (see propPlacement): a paraglider is one wide
-- wing that has to sit ON the kart, not a bunch trailing off the tail.
local function balloonMountCFrame(kart: Model, body: BasePart, o): CFrame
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
	local dir = flat.Unit
	local lift, back = o.lift, o.back
	-- MountRoof: land the prop on the kart's ROOF, measured per kart. BackMount sits at wildly
	-- different heights across the roster (Kart2 +1.5, Kart6 -0.9 relative to kart centre), so one
	-- constant lift can't sit correctly on all of them. `back` likewise cancels BackMount's own
	-- fore/aft so a wide prop centres on the kart instead of hanging off the tail. o.lift/o.back
	-- then read as nudges ON TOP of that rather than absolutes.
	if o.roof then
		local kcf, ksize = Karts.chassisBounds(kart)
		lift += (kcf.Position.Y + ksize.Y * 0.5) - basePos.Y
		back += (basePos - kcf.Position):Dot(dir)
	end
	local base = CFrame.lookAt(basePos, basePos + dir)
	-- Rotate about the base origin, then nudge in world space so lift/back behave the same regardless of orientation.
	local rotated = base * CFrame.Angles(
		math.rad(o.pitch),
		math.rad(PROP_YAW_DEG),
		math.rad(PROP_ROLL_DEG)
	)
	return rotated
		+ Vector3.new(0, lift, 0)
		-- +RightVector is the REAR, so a negative `back` slides the prop FORWARD onto the kart.
		+ body.CFrame.RightVector * back
end

-- Placement read off the prop model itself, so a skin's geometry carries its own mounting instead of
-- this module learning skin ids (same principle as the VFX `Sustain`/`PlayAt` flags). Missing = the
-- balloon-bunch defaults.
local function propPlacement(clone: Instance?)
	local function num(name: string, fallback: number): number
		local v = clone and clone:GetAttribute(name)
		return if typeof(v) == "number" then v else fallback
	end
	return {
		back = num("MountBack", PROP_BACK_STUDS),
		lift = num("MountLift", PROP_LIFT_STUDS),
		pitch = num("MountPitch", PROP_PITCH_DEG),
		-- Sit on the kart's roof (measured per kart) instead of at BackMount's own height.
		roof = clone ~= nil and clone:GetAttribute("MountRoof") == true,
		-- The prop carries its own effects (the Paraglider kite's wind trails), so the ability's
		-- generic Air Up / Wind streaks are skipped rather than layered on top of them.
		ownVfx = clone ~= nil and clone:GetAttribute("OwnVfx") == true,
		-- A one-piece wing can't burst: it stays whole for the float and fades at the end.
		noPop = clone ~= nil and clone:GetAttribute("NoPop") == true,
	}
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


-- Balloon liveliness: a tie pendulum (rock/sway/swivel) + a gentle vertical BOB so the bunch visibly
-- floats up and down like real balloons, plus a velocity-reactive lean so it reacts to steering.
local TWO_PI = math.pi * 2
local IDLE_ROCK_RAD = math.rad(10) -- resting side-to-side rock (roll) amplitude
local IDLE_BOB_RAD = math.rad(6) -- resting fore/aft sway (pitch) amplitude
local IDLE_YAW_RAD = math.rad(7) -- gentle swivel so the bunch isn't stiff
local IDLE_FREQ_A_HZ = 0.6 -- desynced frequencies so the float never visibly loops
local IDLE_FREQ_B_HZ = 0.95
local IDLE_FREQ_C_HZ = 0.5
local IDLE_FREQ_D_HZ = 0.37
-- Vertical buoyancy bob (Y): the "up/down like balloons" read. Two desynced sines (a slow float + a
-- quick jiggle) so it feels alive, never a rigid loop.
local BOB_STUDS = 0.5
local BOB_FREQ_HZ = 0.7
local BOB2_STUDS = 0.12
local BOB2_FREQ_HZ = 1.5
local LEAN_RAD_PER_STUD = math.rad(0.42) -- reactive lean per stud/s of kart speed (steering swings it out)
local LEAN_MAX_RAD = math.rad(30) -- cap so a fast launch doesn't fold it flat
local LEAN_TAU = 0.13 -- lean smoothing; higher = lazier, more pendulum-y (snappier = more reactive)
-- Vertical-velocity lag: on launch the balloons get left BELOW the kart (droop + tip back), then catch
-- up and overshoot as it falls. This is what sells them as physical, buoyant props.
local VERT_LAG_PER_STUD = 0.014 -- studs of droop/rise per stud/s of the kart's vertical speed
local VERT_LAG_MAX = 2.0 -- cap so a big launch doesn't rip the bunch off the mount
local VERT_PITCH_PER_STUD = math.rad(0.16) -- tip back while rising, forward while falling
local VERT_PITCH_MAX = math.rad(20)
local VERT_TAU = 0.13 -- springy catch-up smoothing
-- Per-balloon jostle: each balloon swings about the shared tie on its OWN phase (so the bunch fans and
-- crosses instead of moving as a block), and a soft push-apart makes crowded balloons shove each other.
local BALLOON_SWING_RAD = math.rad(6) -- how far each balloon fans out from the bunch centre
local BALLOON_SWING_FREQ = 0.5
local SEP_RADIUS = 2.0 -- balloon heads closer than this push apart
local SEP_PUSH = 0.25 -- studs of shove per stud of overlap (summed over neighbours)
local SEP_MAX = 0.7 -- cap the shove so they don't fling apart
local SEP_TAU = 0.28 -- springy settle after a shove (higher = lazier)

-- The interactive rig (buildInteractiveRig / animateInteractive) is defined below the unit helpers
-- (isTail / buildPopUnits) since it splits the bunch into per-balloon units.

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
		weldJoint(body, clone)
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

-- A looping bed for the whole float. Not playSound: its Debris timer would truncate the loop.
-- Only skins that fly rather than float author one (the Paraglider's wind), so a nil is normal.
local function mountSustainedSound(name: string, body: BasePart, volume: number, skinId: string?): (() -> ())?
	local clone = Assets.get("BalloonBoost", "Sounds/" .. name, skinId)
	if not clone or not clone:IsA("Sound") then
		return nil
	end
	clone.Looped = true
	clone.Volume = VFX.gain(volume)
	clone.Parent = body
	clone:Play()
	return function()
		clone:Stop()
		clone:Destroy()
	end
end

type Balloon = { head: BasePart, restLocal: CFrame, phase: number, sep: Vector3, cf: CFrame? }

-- Anchor the tie hub (`root`, driven by the body sway) and split the rest into INDEPENDENTLY-driven
-- balloons: weld each unit's parts to its head, anchor the head, record its rest pose vs the tie. A unit
-- with no balloon head (loose strings) rides the hub. We drive by CFrame (not Motor6D.Transform, which
-- needs an Animator the kart body lacks). Returns the hub constants + the balloon list.
local function buildInteractiveRig(body: BasePart, root: BasePart, units: { { BasePart } }, tieCF: CFrame): (CFrame, CFrame, { Balloon })
	root.Anchored = true
	root.Name = "BalloonRoot"
	local tieLocalToBody = body.CFrame:Inverse() * tieCF
	local rootLocalToTie = tieCF:Inverse() * root.CFrame

	local balloons: { Balloon } = {}
	for i, unit in units do
		local head: BasePart? = nil
		for _, p in unit do
			if p ~= root and not isTail(p) then
				head = p
				break
			end
		end
		if head then
			head.Anchored = true
			for _, p in unit do
				if p ~= root and p ~= head then
					p.Anchored = false
					weldJoint(head, p)
				end
			end
			table.insert(balloons, {
				head = head,
				restLocal = tieCF:Inverse() * head.CFrame,
				phase = i * 1.7, -- desync each balloon so the bunch never moves as a block
				sep = Vector3.zero,
			})
		else
			for _, p in unit do
				if p ~= root then
					p.Anchored = false
					weldJoint(root, p)
				end
			end
		end
	end
	return tieLocalToBody, rootLocalToTie, balloons
end

-- Unique per-rig bind name (BindToRenderStep keys by string, so two concurrent floats mustn't collide).
local nextRigId = 0

-- Per-client render drive until `deadline`: the whole bunch sways from body motion (lean + bob +
-- vertical lag), and each balloon additionally swings on its own phase and shoves crowded neighbours.
-- Bound AFTER the kart body writer (ChassisTilt, Camera-1) rather than on RenderStepped -- RenderStepped
-- fires before all BindToRenderStep, so it'd read last frame's body.CFrame and the bunch would lag the
-- kart by a frame (invisible driving straight, but it swims off the mount when steering airborne).
-- `rigid` = the prop is bolted to the kart at its tie rather than hanging on strings: the tie stops
-- translating and only rotates, so the attach points stay glued to the bodywork.
local function animateInteractive(kart: Model, body: BasePart, root: BasePart, tieLocalToBody: CFrame, rootLocalToTie: CFrame, balloons: { Balloon }, deadline: number, rigid: boolean?)
	local t = 0
	local leanFB, leanLR = 0, 0
	local vertLag, vertPitch = 0, 0
	local prevPos = body.Position
	-- The cached local offsets were recorded at THIS scale; MiniMode/GiantMode ScaleTo the kart
	-- mid-float, so every frame re-scales their translation by the live ratio (else the shrunk
	-- bunch keeps hovering at the full-size offset).
	local buildScale = kart:GetScale()
	local function scaledCF(cf: CFrame, s: number): CFrame
		return cf.Rotation + cf.Position * s
	end
	nextRigId += 1
	local bindName = "BalloonSway_" .. nextRigId
	RunService:BindToRenderStep(bindName, Enum.RenderPriority.Camera.Value + 5, function(dt)
		if (not body.Parent) or (not root.Parent) or os.clock() >= deadline then
			RunService:UnbindFromRenderStep(bindName)
			return
		end
		t += dt
		local pos = body.Position
		-- Prefer the kart's real sim velocity (own kart stamps KartVel each frame) -- differentiating
		-- the interpolated render position beats against the 60Hz sim ticks and jitters the lean.
		-- Fallback (remote karts, no stamp): differentiate.
		local velAttr = body:GetAttribute("KartVel")
		local worldVel = if typeof(velAttr) == "Vector3" then velAttr else (pos - prevPos) / math.max(dt, 1e-3)
		prevPos = pos
		local localVel = body.CFrame:VectorToObjectSpace(worldVel)
		-- Body forward = -X, so negate localVel.X so accelerating forward leans the bunch BACK.
		local targetFB = math.clamp(-localVel.X * LEAN_RAD_PER_STUD, -LEAN_MAX_RAD, LEAN_MAX_RAD)
		local targetLR = math.clamp(localVel.Z * LEAN_RAD_PER_STUD, -LEAN_MAX_RAD, LEAN_MAX_RAD)
		local a = MathUtil.expAlpha(dt, LEAN_TAU)
		leanFB += (targetFB - leanFB) * a
		leanLR += (targetLR - leanLR) * a
		local vY = worldVel.Y
		local av = MathUtil.expAlpha(dt, VERT_TAU)
		vertLag += (math.clamp(-vY * VERT_LAG_PER_STUD, -VERT_LAG_MAX, VERT_LAG_MAX) - vertLag) * av
		vertPitch += (math.clamp(vY * VERT_PITCH_PER_STUD, -VERT_PITCH_MAX, VERT_PITCH_MAX) - vertPitch) * av
		local idleLR = (math.sin(t * IDLE_FREQ_A_HZ * TWO_PI) * 0.7
			+ math.sin(t * IDLE_FREQ_B_HZ * TWO_PI + 1.3) * 0.3) * IDLE_ROCK_RAD
		local idleFB = math.sin(t * IDLE_FREQ_C_HZ * TWO_PI + 0.6) * IDLE_BOB_RAD
		local idleYaw = math.sin(t * IDLE_FREQ_D_HZ * TWO_PI) * IDLE_YAW_RAD
		local bob = math.sin(t * BOB_FREQ_HZ * TWO_PI + 0.9) * BOB_STUDS
			+ math.sin(t * BOB2_FREQ_HZ * TWO_PI) * BOB2_STUDS
		-- A rigid prop is BOLTED to the kart at its tie (the paraglider's AttatchmentHood pads), so
		-- the tie point itself must not travel — it only PIVOTS, and the canopy sways about it.
		-- Balloons hang on strings, so their tie does bob and lag (up to ~2.6 studs), which on a
		-- bolted wing lifts the attach pads clean off the kart.
		local ms = kart:GetScale() / buildScale
		local sway = (if rigid then CFrame.identity else CFrame.new(0, (bob + vertLag) * ms, 0))
			* CFrame.Angles(leanFB + idleFB + vertPitch, idleYaw, leanLR + idleLR)
		local tieWorld = body.CFrame * scaledCF(tieLocalToBody, ms) * sway
		root.CFrame = tieWorld * scaledCF(rootLocalToTie, ms)

		-- Each balloon: swing about the tie on its own phase (provisional pose this frame).
		for _, b in balloons do
			if b.head.Parent then
				local ph = b.phase
				local sw = CFrame.Angles(
					math.sin(t * BALLOON_SWING_FREQ * TWO_PI + ph) * BALLOON_SWING_RAD,
					math.sin(t * BALLOON_SWING_FREQ * 0.7 * TWO_PI + ph * 1.3) * BALLOON_SWING_RAD * 0.5,
					math.cos(t * BALLOON_SWING_FREQ * TWO_PI + ph * 0.8) * BALLOON_SWING_RAD)
				b.cf = tieWorld * sw * scaledCF(b.restLocal, ms)
			else
				b.cf = nil
			end
		end
		-- Soft separation: shove balloons whose heads crowd together (springy, capped).
		local sa = MathUtil.expAlpha(dt, SEP_TAU)
		for i, b in balloons do
			if b.cf then
				local push = Vector3.zero
				for j, o in balloons do
					if i ~= j and o.cf then
						local d = (b.cf :: CFrame).Position - (o.cf :: CFrame).Position
						local dist = d.Magnitude
						if dist > 1e-3 and dist < SEP_RADIUS * ms then
							push += d.Unit * (SEP_RADIUS * ms - dist) * SEP_PUSH
						end
					end
				end
				if push.Magnitude > SEP_MAX * ms then
					push = push.Unit * SEP_MAX * ms
				end
				b.sep = b.sep:Lerp(push, sa)
			end
		end
		-- Apply: swing pose + separation nudge. Welded strings follow their anchored head.
		for _, b in balloons do
			if b.cf then
				b.head.CFrame = (b.cf :: CFrame) + b.sep
			end
		end
	end)
end

function BalloonRig.apply(state: Types.KartState)
		-- Lift first so the next surface raycast registers airborne (else the grounded
		-- branch zeroes verticalVel before we leave the floor). Clamp by headroom so the
		-- roof can't teleport through a low ceiling/overhang (the +Y bypasses collision).
		state.position = state.position + Vector3.new(0, Karts.ceilingClampedLift(state.position, LIFT_STUDS), 0)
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
		-- Cast MID-AIR (off a ramp, or straight after another float): state.velocity FROZE at takeoff,
		-- so rebuilding the launch from it alone hands back a stale — usually slower — speed and the
		-- float reads as a brake. Keep whichever is actually faster, flying the way that speed points.
		-- Safe on the ground: the landing tick clears airHorizontalVel, so there is nothing stale there.
		local airHV = state.airHorizontalVel
		if typeof(airHV) == "Vector3" then
			local horz = math.sqrt(airHV.X * airHV.X + airHV.Z * airHV.Z)
			if horz > launchSpeed then
				launchSpeed = horz
				launchAngle = math.atan2(airHV.Z, -airHV.X)
			end
		end
		local fwd = MathUtil.forwardFromYaw(launchAngle)
		state.airHorizontalVel = Vector3.new(fwd.X * launchSpeed, 0, fwd.Z * launchSpeed)
		-- Airborne velocity freezes at this value until touchdown, and the speedometer reads it, so
		-- leaving a stale number here makes an unchanged float LOOK like it cost speed.
		state.velocity = launchSpeed
		state.velDirAngle = launchAngle

		-- Gentle defensive float.
		state.verticalVel = VERTICAL_IMPULSE
		-- Cut gravity to ~22% so the impulse carries the kart up fast then floats it
		-- down slowly. The integrator auto-clears both fields at the Until.
		state.gravityScale = GRAVITY_SCALE
		state.gravityScaleUntil = os.clock() + FLOAT_DURATION
		state.airControl = AIR_CONTROL
		state.airControlUntil = os.clock() + FLOAT_DURATION
		-- A float must not cost you the race. Everything you were carrying at liftoff (nitro, drift
		-- and sustain bonus, coins) lives above the air-control cap and used to be shaved off the
		-- moment you left the ground; the floor holds it for the whole float and hands it back on
		-- landing. Braking still slows you.
		state.airSpeedFloor = launchSpeed
		state.airSpeedFloorUntil = os.clock() + FLOAT_DURATION
		if launchSpeed > OVERSPEED_ENTRY then
			state.airSpeedFloorTarget = OVERSPEED_TARGET
			state.airSpeedFloorRate = (launchSpeed - OVERSPEED_TARGET) / OVERSPEED_BLEED_TIME
		else
			state.airSpeedFloorTarget = nil
			state.airSpeedFloorRate = nil
		end
		-- Camera tracks altitude for the float (held past it so the balloons fade first).
		state.cameraFollowAirUntil = os.clock() + FLOAT_DURATION + CAMERA_RETURN_DELAY
		-- Rear-mounted balloons -> nose-down cosmetic tilt (ChassisTilt reads this).
		KartAnim.stage(state, { name = "BalloonTilt", duration = FLOAT_DURATION })
end

-- One balloon rig per owner. Cooldown (14.5) > FLOAT_DURATION (6) already prevents overlap, but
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

		-- Balloon prop: asset if present, else procedural. Resolved FIRST so the prop's own attributes
		-- can steer both where it hangs and whether the ability's generic VFX play at all. Accept
		-- "Balloon" or "Balloons" as the name.
		local clone = Assets.get("BalloonBoost", "Models/Balloon", skinId)
			or Assets.get("BalloonBoost", "Models/Balloons", skinId)
		local place = propPlacement(clone)

		-- Launch flash: authored "Air Up Effect" (speed lines) if present, else the
		-- legacy LaunchBurst asset, else procedural rings at the ground. Skipped for a prop that
		-- brings its own effects — the kite's trails read as the wind, and stacking the balloon
		-- speed-lines over them just muddies it.
		if not place.ownVfx then
			if not spawnAuthoredBurst(VFX_AIR_UP, body.CFrame, skinId) then
				local groundPos = body.Position - Vector3.new(0, 1.5, 0)
				if not Assets.spawnVFX("BalloonBoost", "LaunchBurst", MatchScene.localVfxParent(), CFrame.new(groundPos), 1.2, skinId) then
					VFX.burstRing(groundPos, LAUNCH_COLOR, 1, 12, 0.55)
					VFX.burstSphere(groundPos, LAUNCH_COLOR, 1, 6, 0.4)
				end
			end
		end
		Assets.playSound("BalloonBoost", "Liftoff", body, 0.35, skinId)

		-- Wind streaks for the whole float (authored; nil if absent, or if the prop has its own).
		local stopWind = if place.ownVfx then nil else mountSustainedVfx(VFX_WIND, body, skinId)
		local stopWindBed = mountSustainedSound("Wind", body, 0.3, skinId)

		local mountCF = balloonMountCFrame(kart, body, place)
		local deadline = os.clock() + FLOAT_DURATION
		local spawned: { Instance } = {}

		-- Resolve the bunch into (root, all parts, tie-point CFrame). The tie point is
		-- the Motor6D pivot the bunch swings from.
		local root: BasePart? = nil
		local parts: { BasePart } = {}
		local tieCF = mountCF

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

		-- Split the bunch into per-balloon units (shared by the sway rig AND the pop stagger). A
		-- one-piece prop takes NO units: buildPopUnits would read its 30-odd meshes as separate
		-- balloons and burst the wing apart panel by panel. With none, everything stays welded to the
		-- root and rides the body sway as a single rigid wing, and the pop loops below no-op.
		local units = if place.noPop then {} else buildPopUnits(parts)

		-- Anchor the tie hub + drive each balloon independently (own swing phase + push-apart).
		if root and #parts > 0 then
			local tieLocalToBody, rootLocalToTie, balloons = buildInteractiveRig(body, root, units, tieCF)
			-- A one-piece prop is bolted on, not strung: pass rigid so its tie stays put.
			animateInteractive(kart, body, root, tieLocalToBody, rootLocalToTie, balloons, deadline, place.noPop)
		end

		local trail = buildFloatTrail(body)
		table.insert(spawned, trail)

		-- Balloons burst one at a time across the float, down to the last before the drop.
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
				Assets.playSound("BalloonBoost", "Pop", body, 0.3, skinId)
			end
			-- Remove the whole balloon (head + string) so nothing — and no leftover
			-- Highlight outline — lingers. Keep the tie hub (root); just hide it,
			-- it's freed with the bunch at endFloat.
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
			-- A wing doesn't burst: fade it out instead of the balloon finale.
			if place.noPop then
				for _, p in parts do
					if p.Parent then
						TweenService:Create(p, TweenInfo.new(0.45), { Transparency = 1 }):Play()
					end
				end
			else
				spawnAuthoredBurst(VFX_FULL_POP, body.CFrame, skinId)
			end
			reportFinished(ownerId)
			if stopWind then stopWind() end
			if stopWindBed then stopWindBed() end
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
