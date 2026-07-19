--!strict
--@title: Abilities.Rocket
--[[
	Rocket launcher. A gunner rig mounts on the kart's NpcMountSit seat with 3 rockets
	and auto-fires at the nearest enemy in range (ahead or behind). Each rocket homes
	and explodes on proximity. The rig despawns once the rockets are spent, or after
	MaxArmedSeconds if no enemy ever comes into range.

	Sync (mirrors TNTDrop): OnActivated multicasts to every client, so each spawns the
	rig + missiles and renders the burst. The hit is victim-authoritative — detonation
	routes through Traps.applyLocalAoE on the hit kart's own client only, no server
	position check, no double hits. Missiles target the nearest opponent to the launcher;
	roughly-synced kart positions converge clients on the same target.

	Authored art (procedural fallbacks cover any that are absent):
	  * Shared/Rigs/RocketRig — R6 gunner; spawned at the Body's "NpcMountSit" and
	    mounted to it. Launcher carries a "RocketAmmoSpawn" muzzle attachment.
	  * AbilityAssets/Rocket/Models/Ammo — projectile (needs a PrimaryPart). Carries a
	    "RocketLaunchVfx" attachment kicked on launch.
	  * AbilityAssets/Rocket/Models/Rocket Launcher — source launcher (rig holds a copy).
	  * VFX/Explosion, Sounds/Launch, Sounds/Boom — optional.

	Animation: the gunner rig plays Spawn on mount, Shoot on each launch, then ShootEnd
	after the last rocket — partway through which it bails off the kart, ragdolls, and
	despawns. Clips are Animation instances (published ids) under the rig's Animations folder.
]]

local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Karts = require(script.Parent:WaitForChild("Karts"))
local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local Assets = require(script.Parent:WaitForChild("Assets"))
local VFX = require(script.Parent:WaitForChild("VFX"))
local Traps = require(script.Parent:WaitForChild("Traps"))
local Effects = require(script.Parent:WaitForChild("Effects"))
local Scope = require(script.Parent:WaitForChild("Scope"))
local Targeting = require(script.Parent:WaitForChild("Targeting"))
local Mockups = require(script.Parent:WaitForChild("Mockups"))

local CONFIG = {
	-- Targeting
	LockRangeStuds = 200, -- a missile won't home onto a target farther than this
	NoTargetYawOffsetDeg = 0, -- direction rockets fire when there's NO target (0 = behind the kart; 90/-90/180 to spin it)

	-- Armed launcher: ShotCount rockets, auto-fired at the nearest enemy in range then
	-- reloaded. Ends when ammo runs out (RigLingerSec after the last shot) or after
	-- MaxArmedSeconds if no enemy ever comes into range.
	ShotCount = 3, -- rockets loaded per activation
	ReloadSec = 1.3, -- minimum time between launches (normal aimed cadence)
	FireRangeStuds = 190, -- fire at any enemy within this range (any direction)
	MaxArmedSeconds = 20, -- safety: despawn the rig if it never spends its ammo
	AutoFireWhenSolo = true, -- if there are NO opponents at all (solo testing), fire anyway out the barrel
	-- DRIFT COMBO ("Cluster Rocket"): firing while drifting launches one carrier rocket
	-- (one shot) with 3 sub-rockets spiralling around it. The carrier arcs up, comes
	-- down, and bursts on the ground; the 3 subs streak off to the nearest players.
	ClusterLaunchSpeedStudsSec = 60, -- carrier forward speed
	ClusterUpSpeedStudsSec = 55, -- carrier initial upward kick (the arc)
	ClusterGravityStudsSec2 = 80, -- pulls the carrier back down to the ground
	ClusterMaxFlightSeconds = 4, -- burst in place if it never finds ground
	ClusterGroundProbeStuds = 4, -- burst when this close to ground (while descending)
	ClusterHomeRate = 3, -- how hard the cruiser bends toward a target (0 = none, ballistic)
	ClusterHitRadiusStuds = 7, -- burst when this close to its target
	ClusterSubCount = 3, -- sub-rockets deployed on the burst
	ClusterOrbitRadiusStuds = 1.6, -- how wide the subs spiral around the carrier (tight)
	ClusterOrbitRateDeg = 720, -- how fast they spin around it (deg/sec)
	RigLingerSec = 0.6, -- keep the rig a beat after the last shot clears the tube

	-- Missile flight. Homes imperfectly so a sharp dodge can shake it: capped TurnRate,
	-- a fixed random aim bias (AimSpread) leading off-centre, and detonation at closest
	-- approach within ArmingDistance (a graze pops) or harmlessly on a clean miss.
	-- Launches at >= the firing kart's speed (never lags it), then accelerates up to
	-- MissileMaxSpeed (above kart top speed ~138). Inherited speed is a scalar along the
	-- aim direction, so forward and backward fire the same.
	MissileStartSpeedStudsSec = 18, -- launch speed floor (slow out of the tube)
	InheritKartSpeedFactor = 0.35, -- how much of the kart's speed it inherits (0 = none, 1 = full)
	MissileMaxSpeedStudsSec = 95, -- top speed it ramps up to
	MissileAccelStudsSec2 = 14, -- ramp rate (studs/sec²); higher = winds up sooner
	MissileTurnRateDeg = 135, -- capped homing (deg/sec); lower = easier to dodge
	AimSpreadStuds = 14, -- max lateral aim error — how far off-centre it leads
	ArmingDistanceStuds = 13, -- within this of the target, detonate at closest approach
	MissileSpawnUpStuds = 0, -- spawn right at the muzzle (where the loaded rocket sits)
	MaxFlightSeconds = 18, -- detonate in place if it never reaches anyone
	MaxRangeStuds = 700, -- detonate if it flies this far without a hit

	-- Proximity fuse + blast. A hit is a momentum nick: a brief speed cap plus a small
	-- shove, not TNTDrop's sky-high fling.
	ProximityFuseStuds = 6, -- detonate when this close to a kart
	ExplosionRadiusStuds = 15,
	ExplosionPeakStuds = 17,
	HitSlowFactor = 0.7, -- cap forward speed to 70% on hit (1 = no slow)
	HitSlowSeconds = 1.2, -- ...for this long
	-- Impact shove. Effects.knockback does nothing to a grounded kart (GroundedStep
	-- zeroes airHorizontalVel each tick), so use a small fling: a tiny hop makes the
	-- kart briefly airborne so the outward shove lands. Set both to 0 for none.
	HitShoveOutStudsSec = 26, -- outward shove
	HitHopUpStudsSec = 13, -- little hop so the shove registers on the ground

	BoomColor = Color3.fromRGB(255, 140, 30),
	BoomCore = Color3.fromRGB(255, 90, 30),
	MissileColor = Color3.fromRGB(220, 220, 225),
	MissileTipColor = Color3.fromRGB(220, 50, 40),
	ExhaustColor = Color3.fromRGB(255, 170, 60),

	-- Attachment on the kart Body that marks where the R6 gunner is seated.
	-- Authored in Studio; its WorldCFrame is the rig spawn pose.
	NpcMountAttach = "NpcMountSit",
	-- Spin the gunner if it faces wrong on the seat (it faces NpcMountSit's LookVector).
	-- 90/-90 for sideways, 180 for backwards.
	RigYawOffsetDeg = -90,
	-- Drop the rig down a bit if it sits too high on the seat (studs lowered).
	RigDownStuds = 1.5,

	-- Per-kart gunner rigs live under Assets/Rigs/<GunnersFolder> keyed by the kart's
	-- KartId attribute, with <DefaultRigName> as the fallback. Each rig carries an
	-- "Animations" folder holding Spawn/Shoot/ShootEnd Animation instances (published
	-- ids); a blank/absent id just skips that beat. RigName is the legacy single rig.
	GunnersFolder = "RocketGunners",
	DefaultRigName = "Kart5", -- karts without their own gunner rig use Kart5's (fully animated)
	AnimSpawn = "Spawn",
	AnimShoot = "Shoot",
	AnimShootEnd = "ShootEnd",
	-- The Spawn clip ends with a looping IDLE baked into its tail (not a separate clip): after
	-- the mount-up, loop just this final stretch as the between-shots idle.
	SpawnIdleTailSec = 1.0,

	-- After the last rocket the gunner plays ShootEnd, then bails off the kart partway
	-- through, ragdolls, and despawns.
	BailAtFrac = 1.0, -- fraction of ShootEnd elapsed before the gunner leaves the seat + ragdolls
	-- (1.0 = let ShootEnd play out fully, THEN go ragdoll — not mid-animation)
	BailUpStudsSec = 38, -- upward hop as it bails
	BailOutStudsSec = 20, -- outward shove off the seat (behind the kart)
	RagdollLingerSec = 2.5, -- ragdoll flops this long before despawn

	-- Authored assets (see header). RigName lives under Shared/Rigs; the rest
	-- under AbilityAssets/Rocket. Procedural fallbacks cover any that are absent.
	RigName = "RocketRig", -- ReplicatedStorage/Shared/Rigs/RocketRig
	AmmoModelPath = "Models/Ammo", -- the projectile model
	AmmoScale = 1.0, -- rocket size multiplier (1 = authored size; raise slightly to enlarge)
	AmmoYawOffsetDeg = -90, -- spin the Ammo model if its nose isn't its -Z (90/-90 = sideways fix, 180 = backwards)
	LoadedAmmoExtraYawDeg = -90, -- EXTRA yaw for the rocket sitting loaded in the muzzle (on top of AmmoYawOffsetDeg)
	LauncherModelPath = "Models/Rocket Launcher", -- (reference; the rig holds it)
	-- Unified gunner (R15 body with its Rocket Launcher + Ammo welded in) at AbilityAssets/
	-- Rocket/Models/KartRPG. Spawned in preference to the per-kart RocketGunners rigs; because
	-- it carries its own launcher (RocketAmmoSpawn muzzle) + loaded Ammo, the shoulder bolt-on
	-- and the duplicate loaded-rocket are both skipped.
	GunnerModelPath = "Models/KartRPG",
	AmmoSpawnAttach = "RocketAmmoSpawn", -- muzzle: attachment in the rig/launcher
	LaunchVfxAttach = "RocketLaunchVfx", -- launch flame: attachment in the Ammo model
	-- Launcher backblast: on fire, the launcher's own RocketLaunchVfx (rear blast,
	-- resolved before the loaded rocket parents so it doesn't clash with the Ammo's)
	-- and its RocketWind attachment each burst once. Skipped on procedural rigs.
	LauncherWindAttach = "RocketWind",

	-- High-speed wind/ring VFX in the Ammo model. OFF at launch; kicked on once the
	-- missile ramps past HighSpeedVfxFrac of its top speed. Each named attachment's
	-- whole subtree is enabled.
	HighSpeedVfxAttaches = { "FontWind", "FontRing" },
	HighSpeedVfxFrac = 0.7, -- fraction of MissileMaxSpeedStudsSec that counts as "high speed"

	-- If RocketRig doesn't carry the launcher, Models/Rocket Launcher is welded onto the
	-- NPC's shoulder: at a "LauncherMount" attachment if present, else this torso offset.
	LauncherMountAttach = "LauncherMount",
	LauncherShoulderOffset = CFrame.new(0, 1.1, -1.5) * CFrame.Angles(0, 0, 0), -- X = shoulder (0 = centered), Z = fore/aft (−Z = ahead)
	LauncherYawOffsetDeg = 90, -- spin the launcher if its barrel axis is off (try 90 / -90 / 180)

	Cooldown = 16.0,
}

local RocketLauncher = {}
RocketLauncher.CONFIG = CONFIG

-- Values the reusable Mockups.dartMissile fallback needs (was CONFIG-coupled).
local MISSILE_OPTS = {
	scale = CONFIG.AmmoScale,
	color = CONFIG.MissileColor,
	tipColor = CONFIG.MissileTipColor,
	exhaustColor = CONFIG.ExhaustColor,
}

-- Clone the gunner rig for this kart: Assets/Rigs/<GunnersFolder>/<KartId>, then the
-- <DefaultRigName> fallback, then the legacy Assets/Rigs/<RigName>. Returns nil if none
-- are authored yet (caller falls back to the procedural rig).
local function loadRig(kartId: string?): Model?
	-- Preferred: the unified KartRPG gunner (carries its own launcher + loaded ammo). Used for
	-- every kart; Assets.get already returns a clone.
	local unified = Assets.get("Rocket", CONFIG.GunnerModelPath)
	if unified and unified:IsA("Model") then
		return unified :: Model
	end
	if unified then unified:Destroy() end

	-- Legacy fallback: per-kart RocketGunners rigs, then the default, then Rigs/RocketRig.
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local rigs = assets and assets:FindFirstChild("Rigs")
	if not rigs then return nil end
	local gunners = rigs:FindFirstChild(CONFIG.GunnersFolder)
	local function pick(parent: Instance?, name: string?): Model?
		local m = name and parent and parent:FindFirstChild(name)
		return if m and m:IsA("Model") and m.Archivable then m :: Model else nil
	end
	local rig = pick(gunners, kartId)
		or pick(gunners, CONFIG.DefaultRigName)
		or pick(rigs, CONFIG.RigName)
	return if rig then rig:Clone() else nil
end

-- World CFrame where the gunner rig sits: the Body's `NpcMountSit` attachment, then
-- the generic per-ability mount, then a body-local fallback.
local function rigMountCFrame(kart: Model, body: BasePart): CFrame
	local seat = kart:FindFirstChild(CONFIG.NpcMountAttach, true)
	if seat and seat:IsA("Attachment") then
		return seat.WorldCFrame
	end
	return Karts.mountCFrame(kart, "Rocket", "front") or (Karts.getCFrame(kart) or body.CFrame) * CFrame.new(0, 1.5, -3)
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

-- Mount a spawned rig onto the kart Body so it rides along. Authored rig with joints
-- (Humanoid + Motor6D): weld only the root and let the joints hold the limbs (pose
-- survives, Animator can drive later); park the Humanoid (PlatformStand). Procedural
-- rig: weld every part. Either way, scrub collisions.
local function mountRig(container: Model, body: BasePart)
	for _, d in container:GetDescendants() do
		if d:IsA("BasePart") then
			-- Unanchor so it rides the kart (an anchored limb stays frozen in world).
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
		weldTo(body, root) -- the rig's Motor6Ds carry the rest
	else
		for _, d in container:GetDescendants() do
			if d:IsA("BasePart") then
				weldTo(body, d)
			end
		end
	end
end

-- Bolt Models/Rocket Launcher onto the rig's shoulder, when the rig lacks its own.
-- Placement: a "LauncherMount" attachment if present, else a torso offset. Parented
-- under the rig (so its RocketAmmoSpawn muzzle is found) and welded to the shoulder.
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

	-- Spin the launcher if its model axis is off (LauncherYawOffsetDeg).
	placeCF = placeCF * CFrame.Angles(0, math.rad(CONFIG.LauncherYawOffsetDeg), 0)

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

-- Where rockets spawn from: the rig's RocketAmmoSpawn attachment, then a legacy
-- "Muzzle", then the rig pivot, then a body offset. The attachment's facing is honoured.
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
	return (Karts.getCFrame(Karts.modelFromDescendant(body)) or body.CFrame) * CFrame.new(0, 1.5, -3)
end

-- Detonation reaction for a caught kart. Runs on the victim's own client only
-- (applyLocalAoE), so the stamp lands on the locally-integrated kart.
local function blastKart(kart: Model, detonationPos: Vector3)
	local body = Karts.getBody(kart)
	if not body then return end
	-- A nick, not a launch: cap their speed briefly, plus an optional light shove
	-- away from the blast. Momentum-preserving — no fling/tumble.
	Effects.slow(kart, CONFIG.HitSlowFactor, CONFIG.HitSlowSeconds)
	if CONFIG.HitShoveOutStudsSec > 0 or CONFIG.HitHopUpStudsSec > 0 then
		local away = (Karts.getPos(kart) or body.Position) - detonationPos
		local flat = Vector3.new(away.X, 0, away.Z)
		if flat.Magnitude < 1e-3 then
			flat = -(Karts.getCFrame(kart) or body.CFrame).RightVector
		end
		Effects.fling(kart, flat, CONFIG.HitShoveOutStudsSec, CONFIG.HitHopUpStudsSec)
	end
end

-- Fire every ParticleEmitter under `root` once at its authored @EmitCount (with a
-- fallback). For the launcher backblast and explosion rig (Enabled=false bursters).
-- No-op on nil.
local function burstEmitters(root: Instance?)
	if not root then return end
	local function fire(d: Instance)
		if d:IsA("ParticleEmitter") then
			local n = d:GetAttribute("EmitCount")
			d:Emit(if typeof(n) == "number" and n > 0 then n else 12)
		end
	end
	fire(root)
	for _, d in root:GetDescendants() do
		fire(d)
	end
end

local function detonate(ownerId: number, pos: Vector3)
	-- Boom VFX. The authored VFX/Explosion is a burst rig (Enabled=false emitters), so
	-- parenting isn't enough — kick every emitter once. Generous lifetime for slow smoke.
	local boom = Assets.spawnVFX("Rocket", "RocketExplosion", MatchScene.localVfxParent(), CFrame.new(pos), 3)
	if boom then
		burstEmitters(boom)
	else
		VFX.burstSphere(pos, CONFIG.BoomColor, 1, CONFIG.ExplosionPeakStuds, 0.4)
		VFX.burstRing(pos, CONFIG.BoomCore, 2, CONFIG.ExplosionPeakStuds * 1.3, 0.55)
	end
	-- Positional host in the viewer's scene so the boom is 3D (not a 2D workspace-root sound).
	local boomAnchor = Instance.new("Part")
	boomAnchor.Transparency = 1
	boomAnchor.Size = Vector3.one
	boomAnchor.Anchored = true
	boomAnchor.CanCollide = false
	boomAnchor.CanQuery = false
	boomAnchor.CanTouch = false
	boomAnchor.CFrame = CFrame.new(pos)
	boomAnchor.Parent = MatchScene.localVfxParent()
	Debris:AddItem(boomAnchor, 5)
	if not Assets.playSound("Rocket", "Boom", boomAnchor, 1.0) then
		VFX.playSound(boomAnchor, "rbxassetid://138081500", 1.0)
	end
	-- Victim-authoritative blast — only the hit kart's client reacts.
	Traps.applyLocalAoE(ownerId, pos, CONFIG.ExplosionRadiusStuds, function(kart)
		blastKart(kart, pos)
	end)
end

-- True if `root` (or anything under it) is a renderable VFX. Tells an empty
-- RocketLaunchVfx marker from a populated one.
local function hasAnyVfx(root: Instance): boolean
	local function isVfx(d: Instance): boolean
		return d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Light")
	end
	if isVfx(root) then return true end
	for _, d in root:GetDescendants() do
		if isVfx(d) then return true end
	end
	return false
end


-- Launch direction with no target. Derived from the kart's orientation (behind by
-- default), not the muzzle attachment's facing — that's often rotated sideways for the
-- loaded-rocket look. NoTargetYawOffsetDeg tunes it.
local function noTargetDir(launcherKart: Model): Vector3
	local body = Karts.getBody(launcherKart)
	if not body then return Vector3.new(1, 0, 0) end
	-- Kart fore/aft is the X axis: front = -X, behind = +RightVector.
	local back = (Karts.getCFrame(launcherKart) or body.CFrame).RightVector
	local flat = Vector3.new(back.X, 0, back.Z)
	if flat.Magnitude < 1e-3 then flat = back end
	flat = flat.Unit
	return CFrame.Angles(0, math.rad(CONFIG.NoTargetYawOffsetDeg), 0):VectorToWorldSpace(flat)
end

-- Fire one homing missile from `startCF` at `initialTarget`. Homes and detonates on
-- proximity (or timeout / max range); re-acquires the nearest opponent if the target
-- dies mid-flight. Self-contained: its own Scope cleans the Heartbeat.
local function fireMissile(ownerId: number, launcherKart: Model, startCF: CFrame, initialTarget: Model?, spreadMul: number?, launchDirOverride: Vector3?)
	local scope = Scope.new()
	local spread = spreadMul or 1

	-- Projectile: authored Ammo model or a procedural part. Anchored + non-colliding;
	-- CFrame/PivotTo'd each frame.
	local missileInst: Instance? = Assets.get("Rocket", CONFIG.AmmoModelPath)
	local model: Model? = nil
	local proj: BasePart
	if missileInst and missileInst:IsA("Model") and missileInst.PrimaryPart then
		model = missileInst
		if CONFIG.AmmoScale ~= 1 then model:ScaleTo(CONFIG.AmmoScale) end
		for _, d in model:GetDescendants() do
			if d:IsA("BasePart") then
				d.Anchored = true
				d.CanCollide = false
				d.CanQuery = false
				d.CanTouch = false
			end
		end
		model:PivotTo(startCF)
		model.Parent = MatchScene.localVfxParent()
		proj = model.PrimaryPart :: BasePart
	else
		if missileInst then missileInst:Destroy() end
		proj = Mockups.dartMissile(MISSILE_OPTS)
		proj.CFrame = startCF
		proj.Parent = MatchScene.localVfxParent()
	end
	scope:Add(if model then (model :: any) else proj)

	-- Kick the launch VFX (RocketLaunchVfx). Enable every VFX type and burst the
	-- emitters once. Runs on the node itself in case RocketLaunchVfx is the emitter/part.
	local function kickVfx(root: Instance)
		local function enable(d: Instance)
			if d:IsA("ParticleEmitter") then
				local rate = d.Rate
				d.Enabled = true
				if rate <= 0 then d:Emit(25) else d:Emit(15) end
			elseif d:IsA("Trail") or d:IsA("Beam")
				or d:IsA("Light") or d:IsA("PointLight")
				or d:IsA("SpotLight") or d:IsA("SurfaceLight") then
				(d :: any).Enabled = true
			end
		end
		enable(root)
		for _, d in root:GetDescendants() do
			enable(d)
		end
	end
	local vfxNode = (model or proj):FindFirstChild(CONFIG.LaunchVfxAttach, true)
	if vfxNode then
		if hasAnyVfx(vfxNode) then
			kickVfx(vfxNode) -- populated RocketLaunchVfx: light it up
		else
			Mockups.exhaustVfx(vfxNode, CONFIG.ExhaustColor) -- EMPTY RocketLaunchVfx: spawn the code's exhaust
		end
	elseif model and not hasAnyVfx(model) then
		-- Authored model with no VFX anywhere — give it the procedural exhaust.
		Mockups.exhaustVfx(proj, CONFIG.ExhaustColor)
	else
		-- Procedural rocket (already has its own emitter) or VFX elsewhere.
		kickVfx(model or proj)
	end

	Assets.playSound("Rocket", "Launch", proj, 0.7)

	-- High-speed streaks (FontWind / FontRing): resolve the authored attachments once,
	-- then flip them on when the rocket ramps past the high-speed threshold. One-shot.
	local speedVfxNodes: { Instance } = {}
	if model then
		for _, name in CONFIG.HighSpeedVfxAttaches do
			local n = model:FindFirstChild(name, true)
			if n then table.insert(speedVfxNodes, n) end
		end
	end
	local highSpeedThreshold = CONFIG.MissileMaxSpeedStudsSec * CONFIG.HighSpeedVfxFrac
	local speedVfxOn = false
	local function enableSpeedVfx()
		local function on(d: Instance)
			if d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam")
				or d:IsA("Light") or d:IsA("PointLight")
				or d:IsA("SpotLight") or d:IsA("SurfaceLight") then
				(d :: any).Enabled = true
			end
		end
		for _, node in speedVfxNodes do
			on(node)
			for _, d in node:GetDescendants() do on(d) end
		end
	end

	-- Home onto the enemy that triggered the shot; re-acquire if it vanishes.
	local lockedKart: Model? = initialTarget

	local pos = startCF.Position + Vector3.new(0, CONFIG.MissileSpawnUpStuds, 0)
	-- Launch straight at the target, not along the muzzle's facing (else it U-turns via
	-- the capped homing). No target -> a clean kart-relative direction (noTargetDir).
	local dir = noTargetDir(launcherKart)
	do
		local tb = Karts.getPos(initialTarget)
		if tb then
			local toTarget = tb - pos
			if toTarget.Magnitude > 1e-3 then dir = toTarget.Unit end
		end
	end
	-- Storm rockets launch along a fanned direction; capped homing curves them back in.
	if launchDirOverride and launchDirOverride.Magnitude > 1e-3 then
		dir = launchDirOverride.Unit
	end
	-- Imperfect lock: a fixed lateral aim bias (random dir + magnitude per missile) so
	-- the missile leads off-centre and the same target can be hit or missed across a volley.
	local rng = Random.new()
	local biasAng = rng:NextNumber(0, math.pi * 2)
	local biasMag = rng:NextNumber(CONFIG.AimSpreadStuds * 0.4, CONFIG.AimSpreadStuds) * spread
	local aimBias = Vector3.new(math.cos(biasAng), 0, math.sin(biasAng)) * biasMag

	local travelled = 0
	local elapsed = 0
	-- Launch at >= the firing kart's speed so the rocket never lags it. "Speed" is the
	-- server-published signed scalar kart speed; abs() for reverse. Applied along `dir`,
	-- correct firing forward or backward.
	-- getSpeed: sim state on the server, local Speed attr on the client (Speed is no longer replicated).
	local kartSpeed = math.abs(Karts.getSpeed(launcherKart)) * CONFIG.InheritKartSpeedFactor
	local speed = math.max(CONFIG.MissileStartSpeedStudsSec, kartSpeed)
	-- Never let the cap pull the rocket BELOW its launch speed (a kart already
	-- faster than MissileMaxSpeed still keeps its pace, just doesn't accelerate).
	local speedCap = math.max(CONFIG.MissileMaxSpeedStudsSec, speed)
	local prevTargetDist = math.huge -- for closest-approach (graze) detonation
	local done = false
	-- The proximity fuse scans ALL opponents (a fresh list alloc); at missile speed 20 Hz is plenty to
	-- catch a pass-by, vs a full scan every frame per missile across a volley.
	local proxAccum = 0
	local PROX_FUSE_INTERVAL = 1 / 20

	-- Nose points along travel (CFrame.lookAt = model -Z forward). If the authored
	-- Ammo nose isn't -Z, spin it with AmmoYawOffsetDeg. Authored model only; the
	-- procedural rocket is already nose-along -Z.
	local ammoSpin = CFrame.Angles(0, math.rad(CONFIG.AmmoYawOffsetDeg), 0)
	local function place(cf: CFrame)
		if model and model.Parent then
			model:PivotTo(cf * ammoSpin)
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
		dt = math.min(dt, 1 / 30) -- clamp so a hitch doesn't tunnel through a kart
		elapsed += dt

		-- Re-pick a target if the locked one died/despawned.
		if not Karts.isAlive(lockedKart) then
			local nearest = Karts.findNearestOpponent(launcherKart, ownerId, CONFIG.LockRangeStuds)
			lockedKart = if nearest then nearest.kart else nil
		end

		-- Steer toward the biased aim point (capped turn rate so it arcs, leaving
		-- room to dodge).
		local targetPos = Karts.getPos(lockedKart)
		if targetPos then
			local want = (targetPos + aimBias - pos)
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

		-- Accelerate toward the cap each frame (faster and faster), then advance.
		speed = math.min(speedCap, speed + CONFIG.MissileAccelStudsSec2 * dt)
		-- Kick the high-speed wind streaks on once it's really moving.
		if not speedVfxOn and #speedVfxNodes > 0 and speed >= highSpeedThreshold then
			speedVfxOn = true
			enableSpeedVfx()
		end
		local step = speed * dt
		pos += dir * step
		travelled += step
		place(CFrame.lookAt(pos, pos + dir))

		-- Proximity fuse: explode near any opponent, not just the locked one. Throttled — see proxAccum.
		proxAccum += dt
		if proxAccum >= PROX_FUSE_INTERVAL then
			proxAccum = 0
			for _, opp in Karts.opponents(ownerId) do
				if (opp.pos - pos).Magnitude <= CONFIG.ProximityFuseStuds then
					finish(pos)
					return
				end
			end
		end

		-- Graze fuse: near its target, detonate at closest approach (when distance
		-- starts growing). Pops a near miss without orbiting a dodging kart forever.
		if targetPos then
			local d = (targetPos - pos).Magnitude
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

-- Keep the rig armed: each frame, once reloaded, fire at the nearest enemy in range
-- (any direction), spending one round. Ends when ammo runs out or after MaxArmedSeconds.
-- Runs on every client; each tracks its own ammo off roughly-synced positions, and the
-- blast is victim-authoritative, so clients agree.
local SESSION_ATTR = "Rocket_Session"

-- Spawn a visible rocket loaded in the muzzle so the gun reads as "armed" between
-- shots. Welded to the muzzle part; firing destroys it and reloads. Returns the instance.
local function makeLoadedRocket(rig: Model, body: BasePart): Instance?
	-- KartRPG carries its own loaded rocket inside its launcher (Rocket Launcher/Ammo) — use
	-- that instead of welding a duplicate into the muzzle.
	local builtinLauncher = rig:FindFirstChild("Rocket Launcher")
	if builtinLauncher and builtinLauncher:FindFirstChild("Ammo") then
		return nil
	end
	local att = rig:FindFirstChild(CONFIG.AmmoSpawnAttach, true)
	local placeCF: CFrame
	local weldPart: BasePart?
	if att and att:IsA("Attachment") and att.Parent and att.Parent:IsA("BasePart") then
		placeCF = att.WorldCFrame
		weldPart = att.Parent :: BasePart
	else
		placeCF = muzzleCFrame(rig, body)
		weldPart = rig.PrimaryPart
	end
	if not weldPart then return nil end

	-- Orient like the flying rocket: position at RocketAmmoSpawn, nose along barrel
	-- forward via lookAt, then ammoSpin for the authored model.
	local fwd = placeCF.LookVector
	local lookCF = if fwd.Magnitude > 1e-3
		then CFrame.lookAt(placeCF.Position, placeCF.Position + fwd)
		else placeCF
	-- Flying-rocket yaw plus a loaded-only extra, so the loaded rocket can sit
	-- differently in the muzzle without touching the flyer.
	local spin = CFrame.Angles(0, math.rad(CONFIG.AmmoYawOffsetDeg + CONFIG.LoadedAmmoExtraYawDeg), 0)
	local inst: Instance
	local ammoModel = Assets.get("Rocket", CONFIG.AmmoModelPath)
	if ammoModel and ammoModel:IsA("Model") and ammoModel.PrimaryPart then
		if CONFIG.AmmoScale ~= 1 then ammoModel:ScaleTo(CONFIG.AmmoScale) end
		ammoModel:PivotTo(lookCF * spin)
		inst = ammoModel
	else
		if ammoModel then ammoModel:Destroy() end
		local p = Mockups.dartMissile(MISSILE_OPTS)
		p.CFrame = lookCF * spin
		inst = p
	end

	-- Scrub + weld every part to the launcher so it sits still in the muzzle.
	local function bind(part: BasePart)
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		weldTo(weldPart :: BasePart, part)
	end
	if inst:IsA("BasePart") then bind(inst) end
	for _, d in inst:GetDescendants() do
		if d:IsA("BasePart") then bind(d) end
	end
	inst.Parent = rig
	return inst
end

-- A free-flying cosmetic rocket, CFrame-driven each frame. Returns its root (to
-- destroy) and a `place(cf)` mover, so the cluster carrier + orbiters reuse it.
type RocketViz = { root: Instance, place: (cf: CFrame) -> () }
local function spawnRocketVisual(cf: CFrame): RocketViz
	local spin = CFrame.Angles(0, math.rad(CONFIG.AmmoYawOffsetDeg), 0)
	local ammo = Assets.get("Rocket", CONFIG.AmmoModelPath)
	if ammo and ammo:IsA("Model") and ammo.PrimaryPart then
		if CONFIG.AmmoScale ~= 1 then ammo:ScaleTo(CONFIG.AmmoScale) end
		for _, d in ammo:GetDescendants() do
			if d:IsA("BasePart") then
				d.Anchored = true
				d.CanCollide = false
				d.CanQuery = false
				d.CanTouch = false
			end
		end
		ammo:PivotTo(cf * spin)
		ammo.Parent = MatchScene.localVfxParent()
		return { root = ammo, place = function(c) if ammo.Parent then ammo:PivotTo(c * spin) end end }
	end
	if ammo then ammo:Destroy() end
	local p = Mockups.dartMissile(MISSILE_OPTS)
	p.CFrame = cf
	p.Parent = MatchScene.localVfxParent()
	return { root = p, place = function(c) if p.Parent then p.CFrame = c end end }
end

-- Caller supplies a reused RaycastParams (built once per flight) — this runs every frame while the
-- carrier descends, so allocating params + a FindFirstChild here each call was pure waste.
local function groundBelow(pos: Vector3, dist: number, rcp: RaycastParams): Vector3?
	local hit = workspace:Raycast(pos, Vector3.new(0, -dist, 0), rcp)
	return if hit then hit.Position else nil
end

-- DRIFT COMBO: launch a carrier rocket with 3 subs spiralling around it. The carrier
-- arcs (gravity) and bursts on the ground, releasing the subs to home onto the nearest
-- players. Self-contained Scope; the subs are separate fireMissile()s that outlive it.
local function fireClusterRocket(ownerId: number, launcherKart: Model, startCF: CFrame, targetKart: Model?)
	local scope = Scope.new()

	-- Reused ground-probe params for the whole descent (see groundBelow).
	local groundRcp = RaycastParams.new()
	groundRcp.FilterType = Enum.RaycastFilterType.Exclude
	groundRcp.IgnoreWater = true
	do
		local sceneRoot = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
		groundRcp.FilterDescendantsInstances = if sceneRoot then { sceneRoot } else {}
	end

	local carrier = spawnRocketVisual(startCF)
	scope:Add(carrier.root)
	local orbiters: { RocketViz } = {}
	for i = 1, CONFIG.ClusterSubCount do
		local o = spawnRocketVisual(startCF)
		scope:Add(o.root)
		orbiters[i] = o
	end

	local pos = startCF.Position
	-- Launch toward the target if there is one, else a clean kart-relative
	-- direction (not the sideways muzzle attachment).
	local launchDir = noTargetDir(launcherKart)
	do
		local tb = Karts.getPos(targetKart)
		if tb then
			local flat = Vector3.new(tb.X - pos.X, 0, tb.Z - pos.Z)
			if flat.Magnitude > 1e-3 then launchDir = flat.Unit end
		end
	end
	local vel = launchDir * CONFIG.ClusterLaunchSpeedStudsSec
		+ Vector3.new(0, CONFIG.ClusterUpSpeedStudsSec, 0)
	local lockedTarget: Model? = targetKart -- the cruiser homes onto this if set
	local elapsed = 0
	local done = false

	local function burst(atPos: Vector3)
		if done then return end
		done = true
		detonate(ownerId, atPos) -- ground blast VFX + small AoE

		-- Release the subs to the nearest players (one each; reuse the nearest if
		-- there aren't enough). Real homing rockets from the burst.
		local opps = Karts.opponents(ownerId)
		table.sort(opps, function(a, b)
			return (a.pos - atPos).Magnitude < (b.pos - atPos).Magnitude
		end)
		local launchCF = CFrame.new(atPos + Vector3.new(0, 1, 0))
		for i = 1, CONFIG.ClusterSubCount do
			local pick = opps[i] or opps[1]
			fireMissile(ownerId, launcherKart, launchCF, if pick then pick.kart else nil)
		end
		scope:Clean() -- remove carrier + orbiter visuals
	end

	scope:Connect(RunService.Heartbeat, function(dt: number)
		if done then return end
		dt = math.min(dt, 1 / 30)
		elapsed += dt
		vel += Vector3.new(0, -CONFIG.ClusterGravityStudsSec2 * dt, 0)

		-- Cruiser homing: with a target, bend horizontal velocity toward it (gravity
		-- owns Y, so it dives on) and burst on contact. No target = a ballistic lob.
		local tb = Karts.getPos(lockedTarget)
		if Karts.isAlive(lockedTarget) and tb then
			local flat = Vector3.new(tb.X - pos.X, 0, tb.Z - pos.Z)
			if flat.Magnitude > 1e-3 then
				local desired = flat.Unit * CONFIG.ClusterLaunchSpeedStudsSec
				local curH = Vector3.new(vel.X, 0, vel.Z)
				local newH = curH:Lerp(desired, math.clamp(CONFIG.ClusterHomeRate * dt, 0, 1))
				vel = Vector3.new(newH.X, vel.Y, newH.Z)
			end
			if (tb - pos).Magnitude <= CONFIG.ClusterHitRadiusStuds then
				burst(pos)
				return
			end
		end

		pos += vel * dt
		carrier.place(CFrame.lookAt(pos, pos + vel))

		-- Spiral the subs around the carrier (a spinning flat horizontal ring).
		local baseAng = math.rad(elapsed * CONFIG.ClusterOrbitRateDeg)
		for i, o in orbiters do
			local a = baseAng + (i - 1) * (2 * math.pi / CONFIG.ClusterSubCount)
			local off = Vector3.new(math.cos(a), 0, math.sin(a)) * CONFIG.ClusterOrbitRadiusStuds
			o.place(CFrame.lookAt(pos + off, pos + off + vel))
		end

		-- Burst on the ground (only while descending, so it doesn't pop at launch).
		if vel.Y < 0 then
			local g = groundBelow(pos, CONFIG.ClusterGroundProbeStuds, groundRcp)
			if g then burst(g) return end
		end
		if elapsed >= CONFIG.ClusterMaxFlightSeconds then burst(pos) end
	end)

	scope:CleanAfter(CONFIG.ClusterMaxFlightSeconds + 2)
end

-- ───────────────────────── gunner animation + bail ─────────────────────────

local function rigAnimator(rig: Model): Animator?
	local hum = rig:FindFirstChildOfClass("Humanoid")
	if not hum then return nil end
	return hum:FindFirstChildOfClass("Animator") or (Instance.new("Animator", hum) :: Animator)
end

-- Load a clip by name from the rig's Animations folder (or the rig itself). Skips
-- unauthored clips (missing / blank AnimationId) so the feature no-ops gracefully.
local function loadClip(animator: Animator, rig: Model, clipName: string): AnimationTrack?
	local source = rig:FindFirstChild("Animations") or rig
	local anim = source:FindFirstChild(clipName)
	if not (anim and anim:IsA("Animation")) or (anim :: Animation).AnimationId == "" then
		return nil
	end
	local ok, track = pcall(function()
		return animator:LoadAnimation(anim :: Animation)
	end)
	return if ok then track else nil
end

type RigAnim = { spawn: () -> (), shoot: () -> (), shootEnd: () -> number }

-- Play the mount-up once, then loop ONLY the clip's final `tailSec` forever as the idle
-- (the idle is baked into the Spawn tail, not a separate clip). Looping the whole clip would
-- re-play the mount; freezing one frame would kill the idle motion — so we manually wrap the
-- playhead back to the tail start each cycle, resetting a hair before the end so the
-- non-looped track never auto-stops (which would drop the pose). Length streams in async,
-- so poll for it. The loop exits when the track is stopped (shootEnd → bail → ragdoll).
local function playThenLoopTail(track: AnimationTrack, fade: number, tailSec: number)
	track.Looped = false
	track:Play(fade)
	task.spawn(function()
		while track.IsPlaying and track.Length <= 0 do
			task.wait()
		end
		local len = track.Length
		if len <= 0 then return end
		local loopStart = math.max(0, len - tailSec)
		while track.IsPlaying do
			if track.TimePosition >= len - 0.08 then
				track.TimePosition = loopStart
			end
			task.wait()
		end
	end)
end

local function makeRigAnim(rig: Model): RigAnim
	local animator = rigAnimator(rig)
	local spawnT: AnimationTrack?, shootT: AnimationTrack?, endT: AnimationTrack?
	if animator then
		spawnT = loadClip(animator, rig, CONFIG.AnimSpawn)
		shootT = loadClip(animator, rig, CONFIG.AnimShoot)
		endT = loadClip(animator, rig, CONFIG.AnimShootEnd)
		-- Spawn holds the aim pose UNDER the shots (lower priority); Shoot/ShootEnd play over
		-- it and are one-shots that reveal the held aim pose again when they finish.
		if spawnT then spawnT.Priority = Enum.AnimationPriority.Idle end
		if shootT then shootT.Priority = Enum.AnimationPriority.Action; shootT.Looped = false end
		if endT then endT.Priority = Enum.AnimationPriority.Action; endT.Looped = false end
	end
	return {
		spawn = function()
			if spawnT then playThenLoopTail(spawnT, 0.1, CONFIG.SpawnIdleTailSec) end
		end,
		shoot = function()
			if shootT then
				if shootT.IsPlaying then shootT:Stop(0) end
				shootT:Play(0.05)
			end
		end,
		shootEnd = function(): number
			if not endT then return 0 end
			endT:Play(0.1)
			return endT.Length
		end,
	}
end

-- Break the rig off the kart: drop only the weld tying it to the body (Part0/Part1 that
-- reaches outside the rig), keeping the launcher-to-gunner welds so the gun rides along.
local function detachRig(rig: Model)
	for _, w in rig:GetDescendants() do
		if w:IsA("WeldConstraint") and w.Name == "_rocketRigWeld" then
			local p0, p1 = w.Part0, w.Part1
			if (p0 and not p0:IsDescendantOf(rig)) or (p1 and not p1:IsDescendantOf(rig)) then
				w:Destroy()
			end
		end
	end
end

-- Turn the rig floppy: swap every Motor6D for a BallSocketConstraint, let the limbs
-- collide, and kick the assembly along `launchVel`. Cosmetic + client-local, so plain
-- local physics — no network ownership to manage.
local function ragdollRig(rig: Model, launchVel: Vector3)
	local animator = rigAnimator(rig)
	if animator then
		for _, t in animator:GetPlayingAnimationTracks() do
			t:Stop(0.1)
		end
	end
	for _, m in rig:GetDescendants() do
		if m:IsA("Motor6D") and m.Part0 and m.Part1 then
			local a0 = Instance.new("Attachment")
			a0.CFrame = m.C0
			a0.Parent = m.Part0
			local a1 = Instance.new("Attachment")
			a1.CFrame = m.C1
			a1.Parent = m.Part1
			local socket = Instance.new("BallSocketConstraint")
			socket.Attachment0 = a0
			socket.Attachment1 = a1
			socket.LimitsEnabled = true
			socket.TwistLimitsEnabled = true
			socket.UpperAngle = 40
			socket.Parent = m.Part0
			m.Enabled = false
		end
	end
	-- Ball sockets split the rig into separate assemblies, so seed every part with the
	-- bail velocity (a root-only impulse would leave the limbs behind).
	local root: BasePart? = rig.PrimaryPart or (rig:FindFirstChild("HumanoidRootPart") :: BasePart?)
	for _, p in rig:GetDescendants() do
		if p:IsA("BasePart") then
			p.Anchored = false
			p.CanCollide = p ~= root -- root stays non-colliding so it can't snag the kart
			p.CanQuery = false
			p.CanTouch = false
			p.AssemblyLinearVelocity = launchVel
		end
	end
end

local function armLauncher(ownerId: number, launcherKart: Model, rig: Model, body: BasePart, token: number, rapid: boolean)
	local scope = Scope.new()
	scope:Add(rig) -- despawn the rig when the session ends

	local anim = makeRigAnim(rig)
	anim.spawn()

	-- Drift combo: each shot fires a cluster rocket (carrier + 3 subs) instead of a
	-- single aimed one, still costing one shot on the same cadence.
	local ammo = CONFIG.ShotCount
	local sinceShot = CONFIG.ReloadSec -- allow the first shot immediately
	local armedFor = 0
	local ended = false

	-- Launcher muzzle/backblast VFX. Resolved from the rig before the first loaded
	-- rocket is parented under it, so the lookup can't grab the Ammo's identically-named
	-- RocketLaunchVfx. Both burst once per shot; nil (skipped) on a procedural rig.
	local launcherBlast = rig:FindFirstChild(CONFIG.LaunchVfxAttach, true)
	local launcherWind = rig:FindFirstChild(CONFIG.LauncherWindAttach, true)

	-- A rocket sits visibly loaded in the muzzle; firing launches it and reloads.
	local loaded: Instance? = makeLoadedRocket(rig, body)

	local function endSession()
		if ended then return end
		ended = true
		scope:Clean()
	end

	-- Ammo spent: play ShootEnd, then partway through, bail the gunner off the kart,
	-- ragdoll it, and despawn after the linger. Guarded so it runs once.
	local bailing = false
	local function finishSpent()
		if ended or bailing then return end
		bailing = true
		local endLen = anim.shootEnd()
		local bailAt = if endLen > 0 then endLen * CONFIG.BailAtFrac else CONFIG.RigLingerSec
		-- Only jointed rigs ragdoll; a welded-rigid fallback would just burst apart, so it
		-- plays ShootEnd (if any) and despawns.
		if not rig:FindFirstChildWhichIsA("Motor6D", true) then
			task.delay((if endLen > 0 then endLen else 0) + CONFIG.RagdollLingerSec, endSession)
			return
		end
		task.delay(bailAt, function()
			if ended or not rig.Parent then return end
			detachRig(rig)
			local vel = Vector3.new(0, CONFIG.BailUpStudsSec, 0)
			-- Kart forward is -Body.RightVector, so +RightVector shoves the gunner
			-- out behind the kart.
			local back = (Karts.getCFrame(launcherKart) or body.CFrame).RightVector
			local flat = Vector3.new(back.X, 0, back.Z)
			if flat.Magnitude > 1e-3 then
				vel += flat.Unit * CONFIG.BailOutStudsSec
			end
			ragdollRig(rig, vel)
			task.delay(CONFIG.RagdollLingerSec, endSession)
		end)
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
		local targetKart: Model? = target and target.kart or nil
		if not targetKart then
			-- No target in range. Drift-combo (rapid) and solo testing fire anyway
			-- out the barrel; otherwise hold fire until an enemy comes into range.
			if not (rapid or (CONFIG.AutoFireWhenSolo and #Karts.opponents(ownerId) == 0)) then
				return
			end
		end

		sinceShot = 0
		ammo -= 1
		-- The loaded rocket becomes the flying one: clear the muzzle visual,
		-- then launch from the muzzle.
		if loaded then
			loaded:Destroy()
			loaded = nil
		end

		anim.shoot()

		-- Backblast out the rear of the launcher as the rocket leaves the tube.
		burstEmitters(launcherBlast)
		burstEmitters(launcherWind)

		local muzzleCF = muzzleCFrame(rig, body)
		if rapid then
			-- Drift combo: a cluster rocket (carrier + 3 spiralling subs). It
			-- homes onto the target if there is one, otherwise lobs to the ground.
			fireClusterRocket(ownerId, launcherKart, muzzleCF, targetKart)
		else
			fireMissile(ownerId, launcherKart, muzzleCF, targetKart)
		end

		if ammo <= 0 then
			-- Out of rockets: let the last one clear the tube, then play out ShootEnd,
			-- bail off the kart, ragdoll, and despawn.
			task.delay(CONFIG.RigLingerSec, finishSpent)
		else
			-- Reload: pop the next rocket in partway through the window so the
			-- launcher reads as re-armed before the next shot.
			task.delay(CONFIG.ReloadSec * 0.5, function()
				if not ended and ammo > 0 and not loaded and rig.Parent then
					loaded = makeLoadedRocket(rig, body)
				end
			end)
		end
	end)
end

function RocketLauncher.onActivated(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		-- Spawn the gunner at the Body's NpcMountSit seat: the kart's authored rig if
		-- present, else a procedural stand-in. Mounted to the Body.
		local mountCF = rigMountCFrame(kart, body)
			* CFrame.Angles(0, math.rad(CONFIG.RigYawOffsetDeg), 0)
		mountCF = mountCF - Vector3.new(0, CONFIG.RigDownStuds, 0) -- lower onto the seat
		local kartId = kart:GetAttribute("KartId")
		local authoredRig = loadRig(if typeof(kartId) == "string" then kartId else nil)
		local rig: Model = authoredRig or (Mockups.r6Gunner(mountCF))
		-- Character rigs often ship without PrimaryPart; fall back to the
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
		rig.Parent = MatchScene.localVfxParent()
		mountRig(rig, body)

		-- If the authored rig lacks its launcher, bolt the standalone Rocket
		-- Launcher onto its shoulder so the gunner is armed.
		if authoredRig and not authoredRig:FindFirstChild(CONFIG.AmmoSpawnAttach, true) then
			attachLauncherToShoulder(authoredRig)
		end

		-- Bump the session token so any rig still armed from a previous activation
		-- folds up instead of stacking a second launcher.
		local token = (kart:GetAttribute(SESSION_ATTR) :: number? or 0) + 1
		kart:SetAttribute(SESSION_ATTR, token)

		-- Drift combo: if the kart was drifting on fire, the launcher goes chaos-mode.
		-- "Drifting" is server-replicated, so every client agrees.
		local rapid = kart:GetAttribute("Drifting") == true

		-- Stay armed until the 3 rockets are spent (rig despawns then).
		armLauncher(ownerId, kart, rig, body, token, rapid)
	end

return RocketLauncher
