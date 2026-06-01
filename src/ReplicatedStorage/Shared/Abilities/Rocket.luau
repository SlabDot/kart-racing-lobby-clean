--!strict
--@title: Abilities.Rocket
--[[
	Rocket launcher. Always activatable: a gunner rig mounts on the kart's
	NpcMountSit seat loaded with 3 rockets and stays armed, auto-firing one at
	the nearest enemy in range — ahead OR behind. Each rocket homes onto that
	kart and explodes on proximity, YEETing the victim sky-high in a dizzy spin
	— same launch beat as TNTDrop. The ability ends (rig despawns) once the 3
	rockets are spent, or after a MaxArmedSeconds fallback if no enemy ever
	comes into range.

	Sync model (mirrors TNTDrop, so all players stay agreed):
	  * OnActivated multicasts to EVERY client (AbilityService.AbilityActivated),
	    so every client spawns the rig + missiles and renders the same burst.
	  * The actual gameplay hit is victim-authoritative: detonation routes through
	    Traps.applyLocalAoE, which only ever fires on the hit kart's OWN client and
	    stamps a Fling/Tumble effect their local integrator applies next tick. No
	    server-side position check (server kart positions lag), no double hits.
	  * Each missile picks the nearest opponent to the LAUNCHER at fire time. Kart
	    positions are roughly synced, so every client converges on the same target;
	    minor disagreement on the flight path is cosmetic because the blast is
	    decided locally on the victim.

	Authored art:
	  * Shared/Rigs/RocketRig  — the R6 gunner holding the launcher. Spawned at
	                       the kart Body's "NpcMountSit" attachment and mounted to
	                       the Body so it rides along. Its launcher carries a
	                       "RocketAmmoSpawn" attachment = the muzzle each rocket
	                       fires from. (Keep its joints/Animator for fire anim later.)
	  * AbilityAssets/Rocket/Models/Ammo — the rocket projectile (needs a
	                       PrimaryPart). Carries a "RocketLaunchVfx" attachment whose
	                       particle emitters are kicked on launch (flame / trail).
	  * AbilityAssets/Rocket/Models/Rocket Launcher — source launcher (the rig
	                       holds a copy); referenced for art only.
	  * VFX/Explosion, Sounds/Launch, Sounds/Boom — optional; procedural fallbacks
	                       cover everything if any of the above are absent.

	TODO(anim): once the rig has an Animator + AnimationController, play the
	fire/reload animation when a rocket launches. Marked PLAY_FIRE_ANIM below.
]]

local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local Targeting = require(script.Parent.Util:WaitForChild("Targeting"))

local CONFIG = {
	-- Targeting
	LockRangeStuds = 120, -- a missile won't home onto a target farther than this

	-- Armed launcher. The rig sits on the kart with ShotCount rockets loaded
	-- and auto-fires one at the nearest enemy in range — ahead OR behind — then
	-- reloads. The ability ends when the rockets run out (RigLingerSec after the
	-- last shot), or after MaxArmedSeconds if no enemy ever comes into range.
	ShotCount = 3, -- rockets loaded per activation
	ReloadSec = 0.6, -- minimum time between launches
	FireRangeStuds = 110, -- fire at any enemy within this range (any direction)
	MaxArmedSeconds = 20, -- safety: despawn the rig if it never spends its ammo
	RigLingerSec = 0.6, -- keep the rig a beat after the last shot clears the tube

	-- Missile flight. It HOMES but imperfectly, so a sharp dodge can shake it:
	--   * TurnRate is capped, so it can't snap onto a hard juke.
	--   * Each missile gets a fixed random aim bias (AimSpread) — it leads to a
	--     spot near the kart, not dead-centre, so straight-line hits aren't
	--     guaranteed either.
	--   * It detonates at closest approach once it gets within ArmingDistance of
	--     its target (a graze still pops), or harmlessly in the distance on a
	--     clean miss (timeout / max range).
	MissileSpeedStudsSec = 90,
	MissileTurnRateDeg = 135, -- capped homing (deg/sec); lower = easier to dodge
	AimSpreadStuds = 14, -- max lateral aim error — how far off-centre it leads
	ArmingDistanceStuds = 13, -- within this of the target, detonate at closest approach
	MissileSpawnUpStuds = 2, -- spawn slightly above the muzzle
	MaxFlightSeconds = 4, -- detonate in place if it never reaches anyone
	MaxRangeStuds = 240, -- detonate if it flies this far without a hit

	-- Proximity fuse + blast. Tighter and gentler than TNTDrop — a rocket is a
	-- nudge that catches a dodge, not a screen-clearing bomb.
	ProximityFuseStuds = 6, -- detonate when this close to a kart
	ExplosionRadiusStuds = 15,
	ExplosionPeakStuds = 17,
	BlastFlingOutStudsSec = 30,
	BlastFlingUpStudsSec = 34,
	TumbleSpinRate = math.rad(360),
	TumbleSeconds = 1.0,

	BoomColor = Color3.fromRGB(255, 140, 30),
	BoomCore = Color3.fromRGB(255, 90, 30),
	MissileColor = Color3.fromRGB(220, 220, 225),
	MissileTipColor = Color3.fromRGB(220, 50, 40),
	ExhaustColor = Color3.fromRGB(255, 170, 60),

	-- Attachment on the kart Body that marks where the R6 gunner is seated.
	-- Authored in Studio; its WorldCFrame is the rig spawn pose.
	NpcMountAttach = "NpcMountSit",

	-- Authored assets (see header). RigName lives under Shared/Rigs; the rest
	-- under AbilityAssets/Rocket. Procedural fallbacks cover any that are absent.
	RigName = "RocketRig", -- ReplicatedStorage/Shared/Rigs/RocketRig
	AmmoModelPath = "Models/Ammo", -- the projectile model
	LauncherModelPath = "Models/Rocket Launcher", -- (reference; the rig holds it)
	AmmoSpawnAttach = "RocketAmmoSpawn", -- muzzle: attachment in the rig/launcher
	LaunchVfxAttach = "RocketLaunchVfx", -- launch flame: attachment in the Ammo model

	-- If RocketRig doesn't already carry the launcher, the standalone
	-- Models/Rocket Launcher gets welded onto the NPC's shoulder. Place a
	-- "LauncherMount" attachment on the rig (e.g. on the right shoulder) for
	-- exact control; otherwise this offset from the torso is used. Tune freely.
	LauncherMountAttach = "LauncherMount",
	LauncherShoulderOffset = CFrame.new(1, 1.1, 0) * CFrame.Angles(0, 0, 0),

	Cooldown = 14.0,
}

-- Clone the authored gunner rig from ReplicatedStorage/Shared/Rigs/<RigName>.
-- Returns nil if it isn't there yet (caller falls back to the procedural rig).
local function loadRig(): Model?
	local shared = ReplicatedStorage:FindFirstChild("Shared")
	local rigs = shared and shared:FindFirstChild("Rigs")
	local rig = rigs and rigs:FindFirstChild(CONFIG.RigName)
	if rig and rig:IsA("Model") and rig.Archivable then
		return rig:Clone()
	end
	return nil
end

-- Resolve the world CFrame where the gunner rig sits: the Body's
-- `NpcMountSit` attachment first (the seat the artist placed), then the
-- generic per-ability mount, then a body-local fallback so it still works on
-- karts that haven't been retrofitted yet.
local function rigMountCFrame(kart: Model, body: BasePart): CFrame
	local seat = kart:FindFirstChild(CONFIG.NpcMountAttach, true)
	if seat and seat:IsA("Attachment") then
		return seat.WorldCFrame
	end
	return Karts.mountCFrame(kart, "Rocket", "front") or body.CFrame * CFrame.new(0, 1.5, -3)
end

-- ───────────────────────── procedural fallbacks ─────────────────────────

-- Build one blocky body part in the rig's LOCAL space (placeCFrame is the
-- seat; localCF is relative to it). Non-colliding cosmetic part.
local function rigPart(container: Model, placeCFrame: CFrame, name: string, size: Vector3, color: Color3, localCF: CFrame): BasePart
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.Color = color
	p.Material = Enum.Material.SmoothPlastic
	p.Anchored = false
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.CFrame = placeCFrame * localCF
	p.Parent = container
	return p
end

-- Stand-in gunner: a classic-noob R6 blocky figure shouldering an RPG, used
-- until the authored Shared/Rigs/RocketRig is added. Parts are UNanchored;
-- mountRig welds them to the kart Body (no joints → it welds every part). The
-- figure faces the seat's forward (-Z), so orient NpcMountSit rearward and the
-- RPG points behind the kart. PrimaryPart is a transparent HumanoidRootPart
-- anchor; a "Muzzle" attachment marks the barrel tip (the real rig uses
-- RocketAmmoSpawn instead). No Humanoid — purely cosmetic.
local function buildProceduralLauncher(placeCFrame: CFrame): (Model, BasePart)
	local container = Instance.new("Model")
	container.Name = "RocketGunner"

	-- Classic noob palette.
	local YELLOW = Color3.fromRGB(245, 205, 48)
	local BLUE = Color3.fromRGB(13, 105, 172)
	local GREEN = Color3.fromRGB(75, 151, 75)
	local GUNMETAL = Color3.fromRGB(55, 60, 65)

	-- Invisible anchor at torso height; everything welds back to the Body
	-- anyway, this is just the PrimaryPart for pivoting.
	local hrp = rigPart(container, placeCFrame, "HumanoidRootPart", Vector3.new(2, 2, 1), BLUE, CFrame.new(0, 3, 0))
	hrp.Transparency = 1
	container.PrimaryPart = hrp

	rigPart(container, placeCFrame, "Torso", Vector3.new(2, 2, 1), BLUE, CFrame.new(0, 3, 0))
	rigPart(container, placeCFrame, "Head", Vector3.new(1.3, 1.3, 1.3), YELLOW, CFrame.new(0, 4.5, 0))
	rigPart(container, placeCFrame, "LeftLeg", Vector3.new(1, 2, 1), GREEN, CFrame.new(-0.5, 1, 0))
	rigPart(container, placeCFrame, "RightLeg", Vector3.new(1, 2, 1), GREEN, CFrame.new(0.5, 1, 0))
	-- Arms raised forward to hold the RPG across the chest.
	rigPart(container, placeCFrame, "RightArm", Vector3.new(1, 2, 1), YELLOW, CFrame.new(1.3, 3.1, -0.6) * CFrame.Angles(math.rad(-75), 0, 0))
	rigPart(container, placeCFrame, "LeftArm", Vector3.new(1, 2, 1), YELLOW, CFrame.new(-1.0, 3.1, -1.2) * CFrame.Angles(math.rad(-80), 0, 0))

	-- RPG: a tube + flared muzzle + rear grip, pointing forward (-Z).
	local tube = rigPart(container, placeCFrame, "RPGTube", Vector3.new(0.7, 0.7, 3.6), GUNMETAL, CFrame.new(0.3, 3.4, -1.4))
	tube.Material = Enum.Material.Metal
	local flare = rigPart(container, placeCFrame, "RPGMuzzle", Vector3.new(1.1, 1.1, 0.6), Color3.fromRGB(35, 38, 42), CFrame.new(0.3, 3.4, -3.2))
	flare.Material = Enum.Material.Metal
	local warhead = rigPart(container, placeCFrame, "RPGWarhead", Vector3.new(0.95, 0.95, 1), Color3.fromRGB(180, 60, 50), CFrame.new(0.3, 3.4, -3.7))
	warhead.Material = Enum.Material.Metal
	warhead.Shape = Enum.PartType.Ball

	-- Muzzle attachment at the barrel tip (front of the warhead, -Z). Tube is
	-- axis-aligned to placeCFrame, so a local -Z offset points out the barrel.
	local muzzle = Instance.new("Attachment")
	muzzle.Name = "Muzzle"
	muzzle.Position = Vector3.new(0, 0, -2.8)
	muzzle.Parent = tube

	return container, hrp
end

-- Single part so it follows the anchored CFrame-driven flight cleanly (child
-- Parts wouldn't track; Attachments do). Oriented along -Z to match
-- CFrame.lookAt's forward axis: nose at -Z, exhaust at +Z.
local function buildProceduralMissile(): BasePart
	local proj = Instance.new("Part")
	proj.Name = "Missile"
	proj.Size = Vector3.new(0.7, 0.7, 2.6)
	proj.Anchored = true
	proj.CanCollide = false
	proj.CanQuery = false
	proj.CanTouch = false
	proj.Material = Enum.Material.Metal
	proj.Color = CONFIG.MissileColor

	-- Glowing nose at the front (-Z).
	local nose = Instance.new("Attachment")
	nose.Position = Vector3.new(0, 0, -1.3)
	nose.Parent = proj
	local glow = Instance.new("PointLight")
	glow.Color = CONFIG.MissileTipColor
	glow.Range = 6
	glow.Brightness = 2
	glow.Parent = nose

	-- Exhaust trail off the back (+Z).
	local att = Instance.new("Attachment")
	att.Name = "Exhaust"
	att.Position = Vector3.new(0, 0, 1.3)
	att.Parent = proj

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/fire_main.dds"
	pe.Color = ColorSequence.new(CONFIG.ExhaustColor)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.2, 0.4)
	pe.Rate = 120
	pe.Size = NumberSequence.new(1.2, 0.1)
	pe.Speed = NumberRange.new(2, 6)
	pe.SpreadAngle = Vector2.new(12, 12)
	pe.LightEmission = 1
	pe.Acceleration = Vector3.new(0, 0, 0)
	pe.Parent = att

	local light = Instance.new("PointLight")
	light.Color = CONFIG.ExhaustColor
	light.Range = 10
	light.Brightness = 2
	light.Parent = proj

	return proj
end

-- ───────────────────────── helpers ─────────────────────────

local function weldTo(body: BasePart, part: BasePart)
	part.Anchored = false
	local w = Instance.new("WeldConstraint")
	w.Name = "_rocketRigWeld"
	w.Part0 = body
	w.Part1 = part
	w.Parent = part
end

-- Mount a spawned rig onto the kart Body so it rides along (Body is the only
-- anchored part on a kart; anything welded to it follows the server's per-tick
-- PivotTo). Two cases:
--   * Authored rig with internal joints (Humanoid + Motor6D): weld only the
--     ROOT to the Body and let the rig's own joints hold the limbs, so the
--     pose survives and an Animator can still drive the limbs later. Park the
--     Humanoid (PlatformStand) so it doesn't try to balance/fall.
--   * Procedural rig (no joints): weld every part, since nothing else holds them.
-- Either way, scrub collisions so karts never bump the cosmetic.
local function mountRig(container: Model, body: BasePart)
	for _, d in container:GetDescendants() do
		if d:IsA("BasePart") then
			-- Unanchor every part so it can ride the kart: welded parts follow
			-- the Body weld, joint-held limbs follow their Motor6D. (An anchored
			-- limb would otherwise stay frozen in world space.)
			d.Anchored = false
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		end
	end
	local hum = container:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.PlatformStand = true
		hum.EvaluateStateMachine = false
	end

	local hasJoints = container:FindFirstChildWhichIsA("Motor6D", true) ~= nil
	local root = container.PrimaryPart
		or (container:FindFirstChild("HumanoidRootPart") :: BasePart?)
		or container:FindFirstChildWhichIsA("BasePart")

	if hasJoints and root then
		weldTo(body, root) -- internal Motor6Ds carry the rest
	else
		for _, d in container:GetDescendants() do
			if d:IsA("BasePart") then
				weldTo(body, d)
			end
		end
	end
end

-- Bolt the standalone Models/Rocket Launcher onto the rig's shoulder. Only used
-- when the rig doesn't already carry its own launcher. Placement: a rig-local
-- "LauncherMount" attachment if the artist placed one (exact), else a default
-- offset from the torso. The launcher is parented UNDER the rig (so its
-- RocketAmmoSpawn muzzle is found) and welded to the shoulder part so it tracks
-- the gunner — including through animation if the shoulder is joint-driven.
local function attachLauncherToShoulder(rig: Model)
	local launcher = Assets.get("Rocket", CONFIG.LauncherModelPath)
	if not (launcher and launcher:IsA("Model")) then
		if launcher then launcher:Destroy() end
		return
	end

	-- Resolve where it goes + which part it rides.
	local anchorPart: BasePart?
	local placeCF: CFrame
	local mountAtt = rig:FindFirstChild(CONFIG.LauncherMountAttach, true)
	if mountAtt and mountAtt:IsA("Attachment") and mountAtt.Parent and mountAtt.Parent:IsA("BasePart") then
		anchorPart = mountAtt.Parent :: BasePart
		placeCF = mountAtt.WorldCFrame
	else
		local shoulder = rig:FindFirstChild("Torso")
			or rig:FindFirstChild("UpperTorso")
			or rig:FindFirstChild("RightUpperArm")
			or rig.PrimaryPart
		if not (shoulder and shoulder:IsA("BasePart")) then
			launcher:Destroy()
			return
		end
		anchorPart = shoulder :: BasePart
		placeCF = (shoulder :: BasePart).CFrame * CONFIG.LauncherShoulderOffset
	end

	if launcher.PrimaryPart then
		launcher:PivotTo(placeCF)
	else
		launcher:MoveTo(placeCF.Position)
	end
	launcher.Parent = rig

	for _, d in launcher:GetDescendants() do
		if d:IsA("BasePart") then
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			weldTo(anchorPart :: BasePart, d)
		end
	end
end

-- Where rockets spawn from: the rig/launcher's RocketAmmoSpawn attachment
-- (authored muzzle), then a legacy "Muzzle", then the rig pivot, then a body
-- offset. The attachment's facing is honoured so the rocket leaves the barrel.
local function muzzleCFrame(rig: Model?, body: BasePart): CFrame
	if rig then
		local m = rig:FindFirstChild(CONFIG.AmmoSpawnAttach, true)
			or rig:FindFirstChild("Muzzle", true)
		if m and m:IsA("Attachment") then
			return m.WorldCFrame
		end
		if rig.PrimaryPart then
			return rig.PrimaryPart.CFrame
		end
	end
	return body.CFrame * CFrame.new(0, 1.5, -3)
end

-- Detonation reaction for a caught kart. Runs on the VICTIM's own client only
-- (applyLocalAoE), so the Fling/Tumble stamp lands on the locally-integrated
-- kart and actually launches it next tick. Lifted from TNTDrop.blastKart.
local function blastKart(kart: Model, detonationPos: Vector3)
	local body = Karts.getBody(kart)
	if not body then return end
	local away = body.Position - detonationPos
	local flat = Vector3.new(away.X, 0, away.Z)
	if flat.Magnitude < 1e-3 then
		flat = -body.CFrame.RightVector
	end
	Effects.fling(kart, flat, CONFIG.BlastFlingOutStudsSec, CONFIG.BlastFlingUpStudsSec)
	Effects.tumble(kart, CONFIG.TumbleSpinRate, CONFIG.TumbleSeconds)
end

local function detonate(ownerId: number, pos: Vector3)
	-- Boom VFX (authored or procedural).
	if not Assets.spawnVFX("Rocket", "Explosion", workspace, CFrame.new(pos), 1.5) then
		VFX.burstSphere(pos, CONFIG.BoomColor, 1, CONFIG.ExplosionPeakStuds, 0.4)
		VFX.burstRing(pos, CONFIG.BoomCore, 2, CONFIG.ExplosionPeakStuds * 1.3, 0.55)
	end
	if not Assets.playSound("Rocket", "Boom", workspace, 1.0) then
		VFX.playSound(workspace.Terrain, "rbxassetid://138081500", 1.0)
	end
	-- Victim-authoritative blast — only the hit kart's client reacts.
	Traps.applyLocalAoE(ownerId, pos, CONFIG.ExplosionRadiusStuds, function(kart)
		blastKart(kart, pos)
	end)
end

-- Fire one homing missile from `startCF` at `initialTarget` (the enemy that
-- got behind us). It homes onto that kart and detonates on proximity (or on
-- timeout / max range); if the target dies mid-flight it re-acquires the
-- nearest opponent. Self-contained: its own Scope cleans the Heartbeat.
local function fireMissile(ownerId: number, launcherKart: Model, startCF: CFrame, initialTarget: Model?)
	local scope = Scope.new()

	-- Projectile: authored Ammo model (carries its own RocketLaunchVfx) or a
	-- procedural part. Ammo parts are anchored + non-colliding; we CFrame/PivotTo
	-- it each frame.
	local missileInst: Instance? = Assets.get("Rocket", CONFIG.AmmoModelPath)
	local model: Model? = nil
	local proj: BasePart
	if missileInst and missileInst:IsA("Model") and missileInst.PrimaryPart then
		model = missileInst
		for _, d in model:GetDescendants() do
			if d:IsA("BasePart") then
				d.Anchored = true
				d.CanCollide = false
				d.CanQuery = false
				d.CanTouch = false
			end
		end
		model:PivotTo(startCF)
		model.Parent = workspace
		proj = model.PrimaryPart :: BasePart
	else
		if missileInst then missileInst:Destroy() end
		proj = buildProceduralMissile()
		proj.CFrame = startCF
		proj.Parent = workspace
	end
	scope:Add(if model then (model :: any) else proj)

	-- Kick the launch VFX (RocketLaunchVfx attachment in the Ammo): enable any
	-- emitters so the trail rides the rocket, and burst once for the launch flame.
	local vfxAtt = proj:FindFirstChild(CONFIG.LaunchVfxAttach, true)
		or (if model then model:FindFirstChild(CONFIG.LaunchVfxAttach, true) else nil)
	if vfxAtt then
		for _, d in vfxAtt:GetDescendants() do
			if d:IsA("ParticleEmitter") then
				local rate = d.Rate
				d.Enabled = true
				if rate <= 0 then d:Emit(20) end
			end
		end
	end

	Assets.playSound("Rocket", "Launch", proj, 0.7)

	-- Home onto the enemy that triggered the shot; re-acquire if it vanishes.
	local lockedKart: Model? = initialTarget

	local pos = startCF.Position + Vector3.new(0, CONFIG.MissileSpawnUpStuds, 0)
	-- Launch STRAIGHT AT the target (it's behind us), not along the muzzle's
	-- facing — otherwise the rocket flies forward and has to U-turn via the
	-- capped homing rate, which reads as "it shot the wrong way".
	local dir = startCF.LookVector
	do
		local tb = Karts.getBody(initialTarget)
		if tb then
			local toTarget = tb.Position - pos
			if toTarget.Magnitude > 1e-3 then dir = toTarget.Unit end
		end
	end
	-- Imperfect lock: a fixed lateral aim bias so the missile leads to a spot
	-- near the kart, not dead-centre. Random direction + magnitude per missile,
	-- so the same target can be hit or missed across the 3-rocket volley.
	local rng = Random.new()
	local biasAng = rng:NextNumber(0, math.pi * 2)
	local biasMag = rng:NextNumber(CONFIG.AimSpreadStuds * 0.4, CONFIG.AimSpreadStuds)
	local aimBias = Vector3.new(math.cos(biasAng), 0, math.sin(biasAng)) * biasMag

	local travelled = 0
	local elapsed = 0
	local prevTargetDist = math.huge -- for closest-approach (graze) detonation
	local done = false

	local function place(cf: CFrame)
		if model and model.Parent then
			model:PivotTo(cf)
		elseif proj.Parent then
			proj.CFrame = cf
		end
	end

	local function finish(detonateAt: Vector3)
		if done then return end
		done = true
		detonate(ownerId, detonateAt)
		scope:Clean()
	end

	scope:Connect(RunService.Heartbeat, function(dt: number)
		if done then return end
		dt = math.min(dt, 1 / 30) -- clamp so a hitch doesn't tunnel the missile
		elapsed += dt

		-- Re-pick a target if the locked one died/despawned.
		if not Karts.isAlive(lockedKart) then
			local nearest = Karts.findNearestOpponent(launcherKart, ownerId, CONFIG.LockRangeStuds)
			lockedKart = if nearest then nearest.kart else nil
		end

		-- Steer toward the target's biased aim point (capped turn rate so it
		-- arcs, not snaps — leaving room to dodge).
		local targetBody = Karts.getBody(lockedKart)
		if targetBody then
			local want = (targetBody.Position + aimBias - pos)
			if want.Magnitude > 1e-3 then
				want = want.Unit
				local maxTurn = math.rad(CONFIG.MissileTurnRateDeg) * dt
				local angle = math.acos(math.clamp(dir:Dot(want), -1, 1))
				if angle <= maxTurn or angle ~= angle then
					dir = want
				else
					-- Rotate `dir` toward `want` by maxTurn via slerp.
					local t = maxTurn / angle
					dir = (dir:Lerp(want, t))
					if dir.Magnitude > 1e-3 then dir = dir.Unit end
				end
			end
		end

		local step = CONFIG.MissileSpeedStudsSec * dt
		pos += dir * step
		travelled += step
		place(CFrame.lookAt(pos, pos + dir))

		-- Proximity fuse: explode near ANY opponent, not just the locked one
		-- (a missile clipping a bystander should still pop, TNT-style).
		for _, opp in Karts.opponents(ownerId) do
			if (opp.body.Position - pos).Magnitude <= CONFIG.ProximityFuseStuds then
				finish(pos)
				return
			end
		end

		-- Graze fuse: once it's close to its target, detonate at the closest
		-- approach (the frame distance starts growing again). This pops a near
		-- miss — the blast may still catch them — without letting the missile
		-- loop back around and orbit a dodging kart forever.
		if targetBody then
			local d = (targetBody.Position - pos).Magnitude
			if d <= CONFIG.ArmingDistanceStuds and d > prevTargetDist then
				finish(pos)
				return
			end
			prevTargetDist = d
		else
			prevTargetDist = math.huge
		end

		if elapsed >= CONFIG.MaxFlightSeconds or travelled >= CONFIG.MaxRangeStuds then
			finish(pos)
		end
	end)

	-- Safety net: never let a missile linger if its kart is destroyed mid-flight.
	scope:CleanAfter(CONFIG.MaxFlightSeconds + 1)
end

-- Keep the rig armed: each frame, once reloaded, look for the nearest enemy in
-- range (any direction — ahead or behind) and fire a rocket at them, spending
-- one round. When the ammo runs out the session ends and the rig despawns; a
-- MaxArmedSeconds fallback tears it down if no enemy ever comes into range.
--
-- Runs on every client (OnActivated multicasts). Each client tracks its own
-- ammo with identical logic off roughly-synced kart positions, and the blast
-- itself is victim-authoritative (detonate → applyLocalAoE), so clients agree.
local SESSION_ATTR = "Rocket_Session"

local function armLauncher(ownerId: number, launcherKart: Model, rig: Model, body: BasePart, token: number)
	local scope = Scope.new()
	scope:Add(rig) -- despawn the rig when the session ends

	local ammo = CONFIG.ShotCount
	local sinceShot = CONFIG.ReloadSec -- allow the first shot immediately
	local armedFor = 0
	local ended = false

	local function endSession()
		if ended then return end
		ended = true
		scope:Clean()
	end

	scope:Connect(RunService.Heartbeat, function(dt: number)
		if ended then return end
		-- A newer activation superseded this rig — fold up so we don't stack
		-- two launchers on the same seat.
		if not Karts.isAlive(launcherKart) or not rig.Parent
			or launcherKart:GetAttribute(SESSION_ATTR) ~= token
		then
			endSession()
			return
		end
		if ammo <= 0 then return end -- spent; waiting on the linger timer to end
		armedFor += dt
		if armedFor >= CONFIG.MaxArmedSeconds then
			endSession()
			return
		end

		sinceShot += dt
		if sinceShot < CONFIG.ReloadSec then return end

		-- Nearest enemy in range, ANY direction (ahead or behind). No `directions`
		-- filter so a racer in front is fair game too.
		local target = Targeting.find(launcherKart, {
			maxStuds = CONFIG.FireRangeStuds,
			allyFilter = "enemy",
		})
		if not target then return end

		sinceShot = 0
		ammo -= 1
		-- PLAY_FIRE_ANIM: trigger the rig's fire/reload animation here once
		-- the authored Launcher rig ships with an Animator.
		fireMissile(ownerId, launcherKart, muzzleCFrame(rig, body), target.kart)

		if ammo <= 0 then
			-- Out of rockets: let the last one clear the tube, then end.
			task.delay(CONFIG.RigLingerSec, endSession)
		end
	end)
end

return {
	Id = "Rocket",
	Name = "Rocket Launcher",
	Icon = "🚀",
	Description = "Mount a rocket launcher loaded with 3 homing rockets. It auto-fires at the nearest racer in range — ahead or behind — and YEETs them sky-high. Runs dry after 3 shots.",
	Cooldown = CONFIG.Cooldown,
	Config = CONFIG,

	-- Always activatable (no CanActivate gate) — the rig just mounts and waits
	-- for an enemy to come into range.

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		-- Spawn the gunner at the Body's NpcMountSit seat: the authored
		-- Shared/Rigs/RocketRig (R6 + launcher) if present, else a procedural
		-- stand-in. Mounted to the Body so it rides with the kart.
		local mountCF = rigMountCFrame(kart, body)
		local authoredRig = loadRig()
		local rig: Model = authoredRig or (buildProceduralLauncher(mountCF))
		-- Character rigs often ship without PrimaryPart set; fall back to the
		-- HumanoidRootPart so PivotTo orients (not just positions) the gunner.
		local hrp = rig:FindFirstChild("HumanoidRootPart")
		if not rig.PrimaryPart and hrp and hrp:IsA("BasePart") then
			rig.PrimaryPart = hrp
		end
		if rig.PrimaryPart then
			rig:PivotTo(mountCF)
		else
			rig:MoveTo(mountCF.Position)
		end
		rig.Parent = workspace
		mountRig(rig, body)

		-- If the authored rig didn't come with its launcher, bolt the standalone
		-- Rocket Launcher onto its shoulder so the gunner is actually armed.
		if authoredRig and not authoredRig:FindFirstChild(CONFIG.AmmoSpawnAttach, true) then
			attachLauncherToShoulder(authoredRig)
		end

		-- Bump the session token so any rig still armed from a previous
		-- activation folds up instead of stacking a second launcher.
		local token = (kart:GetAttribute(SESSION_ATTR) :: number? or 0) + 1
		kart:SetAttribute(SESSION_ATTR, token)

		-- Stay armed until the 3 rockets are spent (rig despawns then).
		armLauncher(ownerId, kart, rig, body, token)
	end,
}
