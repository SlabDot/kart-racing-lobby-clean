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
local PhysicsService = game:GetService("PhysicsService")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Karts = require(script.Parent:WaitForChild("Karts"))
local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local Assets = require(script.Parent:WaitForChild("Assets"))
local Threat = require(script.Parent:WaitForChild("Threat"))
local VFX = require(script.Parent:WaitForChild("VFX"))
local Traps = require(script.Parent:WaitForChild("Traps"))
local Effects = require(script.Parent:WaitForChild("Effects"))
local Scope = require(script.Parent:WaitForChild("Scope"))
local Targeting = require(script.Parent:WaitForChild("Targeting"))
local Mockups = require(script.Parent:WaitForChild("Mockups"))
local Network = require(script.Parent.Parent.Parent:WaitForChild("Network"))
local KartHealthConfig = require(ReplicatedStorage.Config.KartHealthConfig)
local KartDamage = require(script.Parent:WaitForChild("KartDamage"))

local CONFIG = {
	-- Targeting
	LockRangeStuds = 200, -- a missile won't home onto a target farther than this
	NoTargetYawOffsetDeg = 0, -- direction rockets fire when there's NO target (0 = behind the kart; 90/-90/180 to spin it)

	-- Armed launcher: ShotCount rockets, auto-fired at the nearest enemy in range then
	-- reloaded. Ends when ammo runs out (RigLingerSec after the last shot) or after
	-- MaxArmedSeconds if no enemy ever comes into range.
	ShotCount = 2, -- rockets loaded per activation
	ReloadSec = 1.3, -- minimum time between launches (normal aimed cadence)
	FireRangeStuds = 190, -- fire at any enemy within this range (any direction)
	MaxArmedSeconds = 20, -- safety: despawn the rig if it never spends its ammo
	AutoFireWhenSolo = true, -- if there are NO opponents at all (solo testing), fire anyway out the barrel
	RigLingerSec = 0.6, -- keep the rig a beat after the last shot clears the tube

	-- SALVO: casting while DRIFTING or AIRBORNE dumps the whole magazine at once instead of
	-- trickling it out on ReloadSec. Each round is fanned by SalvoFanDeg and given extra aim
	-- scatter, so three rockets converge from three angles rather than flying as one clump.
	SalvoFanDeg = 26, -- half-angle the rounds fan across at launch
	SalvoSpreadMul = 1.5, -- extra AimSpreadStuds multiplier so they don't all lead identically
	SalvoStaggerSec = 0.06, -- tiny gap between rounds; purely so the launch reads as three shots

	-- "!!" warning billboard over an inbound rocket. Rockets are simulated client-locally on
	-- every client, so this is spawned ONLY on the targeted player's own client -- no filtering
	-- or per-player replication needed, and nobody else's screen is cluttered.
	WarnText = "!!",
	WarnColor = Color3.fromRGB(255, 60, 60),
	WarnHeightStuds = 4.5, -- how high above the rocket the marker floats
	WarnSizePx = Vector2.new(70, 44),

	-- Missile flight. Homes imperfectly so a sharp dodge can shake it: capped TurnRate,
	-- a fixed random aim bias (AimSpread) leading off-centre, and detonation at closest
	-- approach within ArmingDistance (a graze pops) or harmlessly on a clean miss.
	-- Launches at >= the firing kart's speed (never lags it), then accelerates up to
	-- MissileMaxSpeed (above kart top speed ~138). Inherited speed is a scalar along the
	-- aim direction, so forward and backward fire the same.
	MissileStartSpeedStudsSec = 18, -- launch speed floor (slow out of the tube)
	InheritKartSpeedFactor = 0.35, -- how much of the kart's speed it inherits (0 = none, 1 = full)
	MissileMaxSpeedStudsSec = 130, -- top speed it ramps up to
	MissileAccelStudsSec2 = 30, -- ramp rate (studs/sec²); higher = winds up sooner
	MissileTurnRateDeg = 135, -- capped homing (deg/sec); lower = easier to dodge
	AimSpreadStuds = 14, -- max lateral aim error — how far off-centre it leads

	-- Weave: the missile snakes left/right around its flight line instead of tracking straight.
	-- Applied as an offset off the clean path (never integrated into it) so the weave can't
	-- compound into a spiral or fight the homing. Amplitude eases in over WeaveRampSeconds so
	-- the rocket leaves the tube straight and starts snaking once it's clear.
	-- OFF: a rocket that snakes reads as a bug rather than as a threat, and it made an AIMED shot
	-- (the back-seat gunner, the tank) leave visibly off the crosshair. Raise it to bring it back.
	WeaveAmplitudeStuds = 0, -- how far it swings either side of the flight line
	WeaveRateHz = 3.2, -- swings per second
	WeaveRampSeconds = 0.25, -- ease-in before the weave reaches full amplitude
	ArmingDistanceStuds = 13, -- within this of the target, detonate at closest approach
	-- ROAD LEVEL. The homing used to chase the target's full 3D position, so a rocket simply
	-- followed you up a jump. The aim point is clamped to just above the road UNDER the target
	-- instead: jump (or float on balloons) and the rocket passes beneath you.
	AimRoadLiftStuds = 4, -- how high above the road the aim point rides
	BlastRiseStuds = 10, -- a kart this far above the detonation is over the blast, not in it
	MissileSpawnUpStuds = 0, -- spawn right at the muzzle (where the loaded rocket sits)
	MaxFlightSeconds = 18, -- detonate in place if it never reaches anyone
	MaxRangeStuds = 700, -- detonate if it flies this far without a hit

	-- Proximity fuse + blast. A hit costs you SPEED, not the corner: a light shove off the
	-- blast plus a ceiling on your pace. No spin and no input loss -- being tumbled and stunned made a
	-- single rocket decide the race, and it read as a physics glitch besides.
	ProximityFuseStuds = 6, -- detonate when this close to a kart
	ExplosionRadiusStuds = 34,
	ExplosionPeakStuds = 34,
	-- TWO SEPARATE CHANNELS, and picking the wrong one is what made a hit read as a wall. `slow`
	-- MULTIPLIES ground velocity every tick, so ANY factor under 1 compounds against the
	-- integrator and settles a driving kart at a standstill however gentle the number looks --
	-- it is a pin, not a slow, which is exactly why the Tank's shell overrides it. A CAP just
	-- holds a ceiling: you keep driving, you just can't keep up. The rocket wants the cap.
	HitCapFactor = 0.58, -- hold forward speed under 58% of the victim's OWN top speed (1 = no cap)
	HitCapSeconds = 1.8,
	-- Report the blast for KartHealthConfig.RocketDamage. Gunner and Tank shots inherit CONFIG, so they set this false.
	ReportsHitDamage = true,
	-- Per-tick multiply, so how hard it bites is a CURVE, not a percentage: 0.6 is a dead stop
	-- inside a tick, 0.995 is ~26%/sec of drag the engine can partly fight back against, which is
	-- the "bleed off, don't brake" the ceiling above wants under it. 1 = off. Above 1 ACCELERATES.
	HitSlowFactor = 0.995,
	HitSlowSeconds = 1.5, -- runs with the cap so the bleed and the ceiling lift together
	-- Impact shove. Effects.knockback does nothing to a grounded kart (GroundedStep
	-- zeroes airHorizontalVel each tick), so use a fling: the hop makes the kart briefly
	-- airborne so the outward shove lands. Set both to 0 for none.
	HitShoveOutStudsSec = 16, -- outward shove
	HitHopUpStudsSec = 12, -- just enough hop for the shove to register, not a launch
	-- Spin + control loss. Both OFF: a rocket nudges and slows, it doesn't take the wheel
	-- off you. Any of the three at 0 skips that channel.
	HitTumbleRateDeg = 0,
	HitTumbleSeconds = 0,
	HitStunSeconds = 0,

	BoomColor = Color3.fromRGB(255, 140, 30),
	BoomCore = Color3.fromRGB(255, 90, 30),
	MissileColor = Color3.fromRGB(220, 220, 225),
	MissileTipColor = Color3.fromRGB(220, 50, 40),
	ExhaustColor = Color3.fromRGB(255, 170, 60),

	-- Attachment on the kart Body that marks where the R6 gunner is seated.
	-- Authored in Studio; its WorldCFrame is the rig spawn pose.
	NpcMountAttach = "NpcMountSit",
	-- Spin the gunner if it faces wrong on the seat (it faces NpcMountSit's LookVector).
	-- 90/-90 for sideways, 180 for backwards. 90 = face the kart's REAR (the gunner fires backward).
	RigYawOffsetDeg = 90,
	-- Drop the rig down a bit if it sits too high on the seat (studs lowered). 0 = sit exactly ON
	-- NpcMountSit — the KartRPG rig is authored to seat there directly; the old drop was for the
	-- procedural R6 stand-in.
	RigDownStuds = 0,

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

	-- After the last rocket the gunner plays ShootEnd, then bails off the kart, ragdolls, and despawns.
	-- ABSOLUTE seconds into ShootEnd before the ragdoll takes over (clamped to the clip length). A
	-- fraction made a long get-out clip play out and FREEZE on its last frame before ragdolling; a
	-- fixed ~1s cuts to the fling while the clip is still moving, on short and long clips alike.
	BailAfterSec = 1.0,
	BailUpStudsSec = 38, -- upward hop as it bails
	BailOutStudsSec = 20, -- outward shove off the seat (behind the kart)
	RagdollLingerSec = 2.5, -- ragdoll flops this long before despawn

	-- Authored assets (see header). RigName lives under Shared/Rigs; the rest
	-- under AbilityAssets/Rocket. Procedural fallbacks cover any that are absent.
	RigName = "RocketRig", -- ReplicatedStorage/Shared/Rigs/RocketRig
	AmmoModelPath = "Models/Ammo", -- the projectile model
	AmmoScale = 1.0, -- rocket size multiplier (1 = authored size); matches the KartRPG rig's loaded round
	PreviewAmmoScale = 0.55, -- garage preview rockets fly AT the lens, so shrink them for the tight framing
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

	-- 22 + the ~3s charged for a launcher spent at its normal cadence = the 25s wait this is tuned for.
	-- A cast that never finds a target and times out pays more, which is the point of charging it.
	Cooldown = 22.0,
}

local RocketLauncher = {}
RocketLauncher.CONFIG = CONFIG

-- Longest a launcher can stay on the kart: armed to the safety timeout, then the last round clearing
-- the tube, the gunner's get-out and its ragdoll. The cooldown is booked from here and pulled forward
-- to the real ending by reportFinished, so a normal cast (rockets spent in a few seconds) doesn't pay
-- for the timeout it never hit.
function RocketLauncher.activeSeconds(): number
	return CONFIG.MaxArmedSeconds + CONFIG.RigLingerSec + CONFIG.BailAfterSec + CONFIG.RagdollLingerSec
end

-- Values the reusable Mockups.dartMissile fallback needs (was CONFIG-coupled).
local MISSILE_OPTS = {
	scale = CONFIG.AmmoScale,
	color = CONFIG.MissileColor,
	tipColor = CONFIG.MissileTipColor,
	exhaustColor = CONFIG.ExhaustColor,
}

-- The unified KartRPG body carries ONE animation set (Kart5's). The per-kart Spawn/Shoot/ShootEnd
-- clips are authored on Assets/Rigs/<GunnersFolder>/<KartId> (bodies with no launcher). Same R15
-- skeleton, so we copy the RIGHT set onto the KartRPG rig -> the integrated-launcher rig animates per
-- kart.
--
-- Which kart WEARS which authored set is a remap, not identity: the clips suit different karts than
-- the rig they were authored on. `[target] = source rig`; anything unlisted uses DEFAULT (so Karts
-- 2/3/4/6, which have no rig of their own, still get a real set).
local GUNNER_ANIM_SOURCE: { [string]: string } = {
	Kart1 = "Kart7",
	Kart5 = "Kart1",
	Kart7 = "Kart5",
}
local DEFAULT_GUNNER_ANIM_SOURCE = "Kart1"

local function applyKartAnimIds(rig: Model, kartId: string?)
	local sourceName = (kartId and GUNNER_ANIM_SOURCE[kartId]) or DEFAULT_GUNNER_ANIM_SOURCE
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local gunners = assets and assets:FindFirstChild("Rigs") and (assets :: any).Rigs:FindFirstChild(CONFIG.GunnersFolder)
	local srcAnims = gunners and gunners:FindFirstChild(sourceName) and (gunners :: any)[sourceName]:FindFirstChild("Animations")
	local dstAnims = rig:FindFirstChild("Animations")
	if not srcAnims or not dstAnims then return end
	for _, name in { CONFIG.AnimSpawn, CONFIG.AnimShoot, CONFIG.AnimShootEnd } do
		local s = srcAnims:FindFirstChild(name)
		local d = dstAnims:FindFirstChild(name)
		if s and s:IsA("Animation") and (s :: Animation).AnimationId ~= "" and d and d:IsA("Animation") then
			(d :: Animation).AnimationId = (s :: Animation).AnimationId
		end
	end
end

-- Clone the gunner rig for this kart: Assets/Rigs/<GunnersFolder>/<KartId>, then the
-- <DefaultRigName> fallback, then the legacy Assets/Rigs/<RigName>. Returns nil if none
-- are authored yet (caller falls back to the procedural rig).
local function loadRig(kartId: string?): Model?
	-- Preferred: the unified KartRPG gunner (carries its own launcher + loaded ammo). Used for
	-- every kart; Assets.get already returns a clone. Its clips are then swapped to the kart's own.
	local unified = Assets.get("Rocket", CONFIG.GunnerModelPath)
	if unified and unified:IsA("Model") then
		applyKartAnimIds(unified :: Model, kartId)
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

	-- Both joint systems count: KartRPG uses Motor6D, but modern avatar rigs (the Wingman friend, from
	-- CreateHumanoidModelFromDescription) use AnimationConstraint since AvatarJointUpgrade. Miss the
	-- latter and we'd weld every limb rigid -> the animation can't move anything.
	local hasJoints = container:FindFirstChildWhichIsA("Motor6D", true) ~= nil
		or container:FindFirstChildWhichIsA("AnimationConstraint", true) ~= nil
	local root = container.PrimaryPart
		or (container:FindFirstChild("HumanoidRootPart") :: BasePart?)
		or container:FindFirstChildWhichIsA("BasePart")

	if hasJoints and root then
		weldTo(body, root) -- the rig's own joints carry the rest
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
local function blastKart(kart: Model, detonationPos: Vector3, C: { [string]: any })
	local body = Karts.getBody(kart)
	if not body then return end
	-- Airborne over the boom: the blast is 34 studs wide, so without this the rocket you jumped
	-- clean over still caught you on the way past.
	local pos = Karts.getPos(kart) or body.Position
	if (pos.Y - detonationPos.Y) > C.BlastRiseStuds then return end
	-- Direct Effects calls skip Runtime.applyEffect, so the victim's Toughness is applied here.
	local toughness = kart:GetAttribute("Toughness")
	local keep = if typeof(toughness) == "number" and toughness > 0 then 1 - math.clamp(toughness, 0, 0.9) else 1
	if C.ReportsHitDamage then
		if RunService:IsServer() then
			KartDamage.hit(kart, KartHealthConfig.RocketDamage * keep)
		else
			local remote = Network.findEvent(KartHealthConfig.RocketHitRemote)
			if remote then
				remote:FireServer()
			end
		end
	end
	if (C.HitCapFactor or 1) < 1 then
		Effects.speedCap(kart, 1 - (1 - C.HitCapFactor) * keep, (C.HitCapSeconds or 1.5) * keep)
	end
	if (C.HitSlowFactor or 1) < 1 then
		Effects.slow(kart, 1 - (1 - C.HitSlowFactor) * keep, C.HitSlowSeconds * keep)
	end
	if C.HitShoveOutStudsSec > 0 or C.HitHopUpStudsSec > 0 then
		local away = (Karts.getPos(kart) or body.Position) - detonationPos
		local flat = Vector3.new(away.X, 0, away.Z)
		if flat.Magnitude < 1e-3 then
			flat = -(Karts.getCFrame(kart) or body.CFrame).RightVector
		end
		Effects.fling(kart, flat, C.HitShoveOutStudsSec * keep, C.HitHopUpStudsSec * keep)
	end
	if C.HitTumbleRateDeg > 0 and C.HitTumbleSeconds > 0 then
		Effects.tumble(kart, math.rad(C.HitTumbleRateDeg), C.HitTumbleSeconds * keep)
	end
	if C.HitStunSeconds > 0 then
		Effects.stun(kart, C.HitStunSeconds * keep)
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

local function detonate(ownerId: number, pos: Vector3, C: { [string]: any })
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
	Traps.applyLocalAoE(ownerId, pos, C.ExplosionRadiusStuds, function(kart)
		blastKart(kart, pos, C)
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

-- Where the missile aims: the target's XZ, but never higher than AimRoadLiftStuds over the road
-- beneath it. See the CONFIG note — this is what makes a jump a real dodge instead of the homing
-- politely following the kart into the air.
local function roadLevelAim(kart: Model?, C: { [string]: any }): Vector3?
	local pos = Karts.getPos(kart)
	if not pos then return nil end
	local road = Karts.roadY(kart)
	if not road then return pos end
	return Vector3.new(pos.X, math.min(pos.Y, road + C.AimRoadLiftStuds), pos.Z)
end

-- Is this kart the local viewer's own? Rockets run client-locally on every client, so this is
-- all the filtering the "!!" warning needs: only the targeted player's client builds one.
local function isLocalKart(kart: Model?): boolean
	if not kart then return false end
	local lp = Players.LocalPlayer
	if not lp then return false end
	return kart:GetAttribute("OwnerUserId") == lp.UserId
end

-- Floating "!!" over an inbound rocket, parented to the projectile so it rides along (the
-- missile is CFrame-driven, same as TNTDrop's fuse label). Pulses so it reads as urgent.
local function attachWarning(proj: BasePart, ownerId: number?): TextLabel
	-- The same moment, for the off-screen readout: this is where the game already knows a missile is
	-- aimed at THIS player, and the "!!" can only be read once the rocket is in shot.
	Threat.mark(proj, ownerId)

	local gui = Instance.new("BillboardGui")
	gui.Name = "RocketWarning"
	gui.Size = UDim2.fromOffset(CONFIG.WarnSizePx.X, CONFIG.WarnSizePx.Y)
	gui.StudsOffset = Vector3.new(0, CONFIG.WarnHeightStuds, 0)
	gui.AlwaysOnTop = true
	gui.LightInfluence = 0
	gui.Parent = proj

	local label = Instance.new("TextLabel")
	label.Name = "WarnLabel"
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.GothamBlack
	label.Text = CONFIG.WarnText
	label.TextColor3 = CONFIG.WarnColor
	label.TextScaled = true
	label.TextStrokeTransparency = 0.2
	label.TextStrokeColor3 = Color3.new(0, 0, 0)
	label.Parent = gui
	return label
end

-- Fire one homing missile from `startCF` at `initialTarget`. Homes and detonates on
-- proximity (or timeout / max range); re-acquires the nearest opponent if the target
-- dies mid-flight. Self-contained: its own Scope cleans the Heartbeat.
-- Per-shot flight tuning: a sparse table of CONFIG keys, so ONE projectile can fly differently
-- (the Tank's cannon fires a big, fast, straight shell) without a second copy of the integrator.
-- FLIGHT and SIZE only -- the blast deliberately stays shared, so every rocket in the game lands
-- the same hit and there is one place to balance it.
local function tuned(overrides: { [string]: any }?): { [string]: any }
	if not overrides then
		return CONFIG :: any
	end
	local t = table.clone(CONFIG :: any)
	for k, v in overrides do
		t[k] = v
	end
	return t
end

type MissileHooks = {
	move: ((cf: CFrame, speed: number) -> ())?,
	relock: ((kart: Model?) -> ())?,
	finish: (at: Vector3) -> (),
}

-- The flight and both fuses, shared by the drawn rocket and the server's bot-only copy (flyForBots).
local function flyMissile(ownerId: number, launcherKart: Model, startPos: Vector3, initialTarget: Model?, spreadMul: number?, launchDirOverride: Vector3?, C: { [string]: any }, hooks: MissileHooks)
	local scope = Scope.new()
	local spread = spreadMul or 1
	-- Home onto the enemy that triggered the shot; re-acquire if it vanishes.
	local lockedKart: Model? = initialTarget

	local pos = startPos + Vector3.new(0, C.MissileSpawnUpStuds, 0)
	-- Launch straight at the target, not along the muzzle's facing (else it U-turns via
	-- the capped homing). No target -> a clean kart-relative direction (noTargetDir).
	local dir = noTargetDir(launcherKart)
	do
		local tb = roadLevelAim(initialTarget, C)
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
	local biasMag = rng:NextNumber(C.AimSpreadStuds * 0.4, C.AimSpreadStuds) * spread
	local aimBias = Vector3.new(math.cos(biasAng), 0, math.sin(biasAng)) * biasMag

	local travelled = 0
	local elapsed = 0
	-- Launch at >= the firing kart's speed so the rocket never lags it. "Speed" is the
	-- server-published signed scalar kart speed; abs() for reverse. Applied along `dir`,
	-- correct firing forward or backward.
	-- getSpeed: sim state on the server, local Speed attr on the client (Speed is no longer replicated).
	local kartSpeed = math.abs(Karts.getSpeed(launcherKart)) * C.InheritKartSpeedFactor
	local speed = math.max(C.MissileStartSpeedStudsSec, kartSpeed)
	-- Never let the cap pull the rocket BELOW its launch speed (a kart already
	-- faster than MissileMaxSpeed still keeps its pace, just doesn't accelerate).
	local speedCap = math.max(C.MissileMaxSpeedStudsSec, speed)
	local prevTargetDist = math.huge -- for closest-approach (graze) detonation
	local done = false
	-- The proximity fuse scans ALL opponents (a fresh list alloc); at missile speed 20 Hz is plenty to
	-- catch a pass-by, vs a full scan every frame per missile across a volley.
	local proxAccum = 0
	local PROX_FUSE_INTERVAL = 1 / 20

	local function finish(detonateAt: Vector3)
		if done then return end
		done = true
		hooks.finish(detonateAt)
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
			if hooks.relock then hooks.relock(lockedKart) end
		end

		-- Steer toward the biased aim point (capped turn rate so it arcs, leaving
		-- room to dodge).
		local targetPos = roadLevelAim(lockedKart, C)
		if targetPos then
			local want = (targetPos + aimBias - pos)
			if want.Magnitude > 1e-3 then
				want = want.Unit
				local maxTurn = math.rad(C.MissileTurnRateDeg) * dt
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
		speed = math.min(speedCap, speed + C.MissileAccelStudsSec2 * dt)
		local step = speed * dt
		pos += dir * step
		travelled += step

		-- Snake left/right AROUND the flight line. `pos` stays the clean homing path and the
		-- weave is a pure offset off it -- integrating the swing into pos instead would compound
		-- into a widening spiral and fight the steering. Everything downstream (render + both
		-- fuses) uses wovenPos, so the weave really can make a rocket miss rather than being
		-- a lie the hit detection ignores.
		local wovenPos = pos
		local right = dir:Cross(Vector3.yAxis)
		if C.WeaveAmplitudeStuds > 0 and right.Magnitude > 1e-3 then
			local ramp = math.clamp(elapsed / math.max(C.WeaveRampSeconds, 1e-3), 0, 1)
			local phase = elapsed * C.WeaveRateHz * 2 * math.pi
			wovenPos = pos + right.Unit * (math.sin(phase) * C.WeaveAmplitudeStuds * ramp)
		end
		if hooks.move then hooks.move(CFrame.lookAt(wovenPos, wovenPos + dir), speed) end

		-- Proximity fuse: explode near any opponent, not just the locked one. Throttled — see proxAccum.
		proxAccum += dt
		if proxAccum >= PROX_FUSE_INTERVAL then
			proxAccum = 0
			for _, opp in Karts.opponents(ownerId) do
				if (opp.pos - wovenPos).Magnitude <= C.ProximityFuseStuds then
					finish(wovenPos)
					return
				end
			end
		end

		-- Graze fuse: near its target, detonate at closest approach (when distance
		-- starts growing). Pops a near miss without orbiting a dodging kart forever.
		if targetPos then
			local d = (targetPos - wovenPos).Magnitude
			if d <= C.ArmingDistanceStuds and d > prevTargetDist then
				finish(wovenPos)
				return
			end
			prevTargetDist = d
		else
			prevTargetDist = math.huge
		end

		if elapsed >= C.MaxFlightSeconds or travelled >= C.MaxRangeStuds then
			finish(wovenPos)
		end
	end)

	-- Safety net: never let a missile linger if its kart is destroyed mid-flight.
	scope:CleanAfter(C.MaxFlightSeconds + 1)
end

-- SERVER, bots only: every human is already blasted by their own client off the rocket it draws.
local function flyForBots(ownerId: number, launcherKart: Model, startPos: Vector3, target: Model?, spreadMul: number?, dir: Vector3?, C: { [string]: any })
	flyMissile(ownerId, launcherKart, startPos, target, spreadMul, dir, C, {
		finish = function(at: Vector3)
			for _, opp in Karts.opponentsInRadius(at, ownerId, C.ExplosionRadiusStuds) do
				if Karts.isBot(opp.ownerId) then
					blastKart(opp.kart, at, C)
				end
			end
		end,
	})
end

local function fireMissile(ownerId: number, launcherKart: Model, startCF: CFrame, initialTarget: Model?, spreadMul: number?, launchDirOverride: Vector3?, overrides: { [string]: any }?)
	local visuals = Scope.new()
	local C = tuned(overrides)

	-- Projectile: authored Ammo model or a procedural part. Anchored + non-colliding;
	-- CFrame/PivotTo'd each frame.
	local missileInst: Instance? = Assets.get("Rocket", CONFIG.AmmoModelPath)
	local model: Model? = nil
	local proj: BasePart
	if missileInst and missileInst:IsA("Model") and missileInst.PrimaryPart then
		model = missileInst
		if C.AmmoScale ~= 1 then model:ScaleTo(C.AmmoScale) end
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
	visuals:Add(if model then (model :: any) else proj)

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
	local highSpeedThreshold = C.MissileMaxSpeedStudsSec * C.HighSpeedVfxFrac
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

	-- Warn the racer being shot at, and only them. Re-checked on re-acquire, so a missile that
	-- switches onto you mid-flight still announces itself.
	local warned = isLocalKart(initialTarget)
	if warned then attachWarning(proj, ownerId) end

	-- Nose points along travel (CFrame.lookAt = model -Z forward). If the authored
	-- Ammo nose isn't -Z, spin it with AmmoYawOffsetDeg. Authored model only; the
	-- procedural rocket is already nose-along -Z.
	local ammoSpin = CFrame.Angles(0, math.rad(CONFIG.AmmoYawOffsetDeg), 0)
	flyMissile(ownerId, launcherKart, startCF.Position, initialTarget, spreadMul, launchDirOverride, C, {
		move = function(cf: CFrame, speed: number)
			-- Kick the high-speed wind streaks on once it's really moving.
			if not speedVfxOn and #speedVfxNodes > 0 and speed >= highSpeedThreshold then
				speedVfxOn = true
				enableSpeedVfx()
			end
			if model and model.Parent then
				model:PivotTo(cf * ammoSpin)
			elseif proj.Parent then
				proj.CFrame = cf
			end
		end,
		relock = function(kart: Model?)
			if not warned and isLocalKart(kart) then
				warned = true
				attachWarning(proj, ownerId)
			end
		end,
		finish = function(at: Vector3)
			detonate(ownerId, at, C)
			visuals:Clean()
		end,
	})
	visuals:CleanAfter(C.MaxFlightSeconds + 1)
end

-- Keep the rig armed: each frame, once reloaded, fire at the nearest enemy in range
-- (any direction), spending one round. Ends when ammo runs out or after MaxArmedSeconds.
-- Runs on every client; each tracks its own ammo off roughly-synced positions, and the
-- blast is victim-authoritative, so clients agree.
local SESSION_ATTR = "Rocket_Session"

-- Placement CFrame for the loaded rocket: sat AT the muzzle, but pointing the way the gun AIMS (the
-- gunner's forward, flattened horizontal) — NOT out the rest-pose muzzle, whose barrel hangs straight
-- down, which made the round read as falling out the bottom. The Ammo model's nose is its -X end, so
-- RightVector (+X) is set to the OPPOSITE of the aim direction.
local function loadedRocketCFrame(rig: Model, body: BasePart): CFrame
	local att = rig:FindFirstChild(CONFIG.AmmoSpawnAttach, true)
	local muzzlePos = if att and att:IsA("Attachment")
		then (att :: Attachment).WorldCFrame.Position
		else muzzleCFrame(rig, body).Position
	local root = rig.PrimaryPart or rig:FindFirstChild("HumanoidRootPart")
	local fwd = if root and root:IsA("BasePart") then (root :: BasePart).CFrame.LookVector else Vector3.new(0, 0, -1)
	local flat = Vector3.new(fwd.X, 0, fwd.Z)
	local dir = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(0, 0, -1)
	-- nose is the model's -X end, so RightVector = dir aims the nose along -dir (out AHEAD of the gun;
	-- +dir pointed it back at the gunner, which read as facing behind).
	return CFrame.fromMatrix(muzzlePos, dir, Vector3.new(0, 1, 0))
end

-- Spawn a rocket loaded in the muzzle so the gun reads "armed" both at rest (garage/idle) and between
-- shots. The KartRPG rig SHIPS a loaded Ammo model, but its parts aren't welded to the gun, so the
-- moment mountRig unanchors the rig it drops off in the live physics sim. We bin that loose copy and
-- spawn our own ANCHORED round; whoever owns the rig (arm loop for the cast, a Heartbeat in
-- buildPreviewGunner for the preview) re-pins it to the muzzle + aim every frame via pinLoadedRocket,
-- so it can't fall AND holds "ahead" regardless of how the launcher animates. Welding instead locked
-- it to the launcher and the Spawn/idle clip swung it up.
local function makeLoadedRocket(rig: Model, _body: BasePart): Instance?
	-- Loaded rocket DISABLED per request — the gun stays empty. We still bin the rig's loose built-in
	-- Ammo so it doesn't drop off in the physics sim and roll around. Returning nil makes every
	-- caller's consume/reload/pin a no-op.
	local builtinLauncher = rig:FindFirstChild("Rocket Launcher")
	local builtinAmmo = builtinLauncher and builtinLauncher:FindFirstChild("Ammo")
	if builtinAmmo then
		builtinAmmo:Destroy()
	end
	return nil
end

-- Glue an anchored loaded rocket to the current muzzle + aim (called each frame by the rig's owner).
local function pinLoadedRocket(loaded: Instance, rig: Model, body: BasePart)
	local cf = loadedRocketCFrame(rig, body)
	if loaded:IsA("Model") then
		if loaded.PrimaryPart then loaded:PivotTo(cf) end
	elseif loaded:IsA("BasePart") then
		(loaded :: BasePart).CFrame = cf
	end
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
			-- Play it CLEAN: a lingering last Shoot is the same Action priority, so the two would blend
			-- and the get-out reads as mush; the Spawn idle underneath drags on it too. Stop both, then
			-- start ShootEnd from frame 0.
			if shootT and shootT.IsPlaying then shootT:Stop(0) end
			if spawnT and spawnT.IsPlaying then spawnT:Stop(0.1) end
			endT.TimePosition = 0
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

-- Either joint system can go floppy, so both count. Guards the bail paths: a welded-rigid
-- fallback rig would just burst apart, so it skips the ragdoll entirely.
local function isJointed(rig: Model): boolean
	return rig:FindFirstChildWhichIsA("Motor6D", true) ~= nil
		or rig:FindFirstChildWhichIsA("AnimationConstraint", true) ~= nil
end

-- The kart-passthrough group (KartCollisionGroups.Groups.BounceBall): collides with the world so the
-- body flops on the road, invisible to every kart group so a driver can't be stopped dead by it.
local RAGDOLL_COLLISION_GROUP = "BounceBall"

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
		elseif m:IsA("AnimationConstraint") and m.Parent then
			-- AvatarJointUpgrade rigs (the Wingman friend) have no Motor6D — limbs hang off
			-- AnimationConstraints, and Roblox already ships a tuned BallSocketConstraint next to
			-- each one that stays inactive while the animation joint drives. Switching the
			-- AnimationConstraint off hands the limb straight to that socket. `Root` has no such
			-- sibling; leaving it on keeps the HumanoidRootPart with the torso instead of stranded.
			if m.Parent:FindFirstChild(m.Name .. "BallSocket") then
				m.Enabled = false
			end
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
			if PhysicsService:IsCollisionGroupRegistered(RAGDOLL_COLLISION_GROUP) then
				p.CollisionGroup = RAGDOLL_COLLISION_GROUP
			end
			p.AssemblyLinearVelocity = launchVel
		end
	end
end

-- The kart this rig must shoot at, when the cast named one (forced cast). Falls back to the normal
-- nearest-enemy scan the moment it dies/despawns, so a forced shot can never leave the rig frozen.
local function pickTarget(launcherKart: Model, forcedTarget: Model?): Model?
	if forcedTarget and Karts.isAlive(forcedTarget) then
		return forcedTarget
	end
	local target = Targeting.find(launcherKart, {
		maxStuds = CONFIG.FireRangeStuds,
		allyFilter = "enemy",
	})
	return target and target.kart or nil
end

-- `forcedTarget`: a victim named by the cast (AbilityService.forceActivate's ctx.forcedVictimId).
-- Every rocket locks onto it and the range gate is skipped, so a scripted shot chases its victim
-- instead of whoever happens to be nearest the gunner.
-- The launcher's recharge starts when the gunner is GONE, not when the button was pressed, and only
-- this machine knows when that is (the rig is simulated per-client). The caster tells the server;
-- every other client's copy stays quiet. See AbilityService.reportFinished — a report can only bring
-- the recharge forward from the worst case already booked at cast.
local function reportFinished(ownerId: number)
	local me = Players.LocalPlayer
	if not (RunService:IsClient() and me and me.UserId == ownerId) then return end
	task.spawn(function()
		Network:FireServer("AbilityFinished", "Rocket")
	end)
end

local function armLauncher(ownerId: number, launcherKart: Model, rig: Model, body: BasePart, token: number, salvo: boolean, forcedTarget: Model?)
	local scope = Scope.new()
	scope:Add(rig) -- despawn the rig when the session ends

	local anim = makeRigAnim(rig)
	anim.spawn()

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
		reportFinished(ownerId)
	end

	-- Ammo spent: play ShootEnd, then partway through, bail the gunner off the kart,
	-- ragdoll it, and despawn after the linger. Guarded so it runs once.
	local bailing = false
	local function finishSpent()
		if ended or bailing then return end
		bailing = true
		local endLen = anim.shootEnd()
		local bailAt = if endLen > 0 then math.min(CONFIG.BailAfterSec, endLen) else CONFIG.RigLingerSec
		-- Only jointed rigs ragdoll; a welded-rigid fallback plays ShootEnd (if any) and despawns.
		if not isJointed(rig) then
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

	-- Drift / airborne cast: dump the whole magazine at once instead of trickling it out on
	-- ReloadSec. Rounds fan across SalvoFanDeg and carry extra aim scatter, so they converge
	-- from three angles rather than flying as one clump; capped homing curves them back in.
	if salvo then
		local targetKart: Model? = pickTarget(launcherKart, forcedTarget)

		local baseDir = noTargetDir(launcherKart)
		local targetPos = Karts.getPos(targetKart)
		if targetPos then
			local toTarget = targetPos - muzzleCFrame(rig, body).Position
			if toTarget.Magnitude > 1e-3 then baseDir = toTarget.Unit end
		end

		local half = math.rad(CONFIG.SalvoFanDeg)
		for i = 1, CONFIG.ShotCount do
			-- -1 .. +1 across the fan (0 = dead centre when there's only one round).
			local frac = if CONFIG.ShotCount > 1 then ((i - 1) / (CONFIG.ShotCount - 1)) * 2 - 1 else 0
			task.delay((i - 1) * CONFIG.SalvoStaggerSec, function()
				if ended or not rig.Parent then return end
				if loaded then
					loaded:Destroy()
					loaded = nil
				end
				anim.shoot()
				burstEmitters(launcherBlast)
				burstEmitters(launcherWind)
				local fanDir = CFrame.Angles(0, half * frac, 0):VectorToWorldSpace(baseDir)
				fireMissile(ownerId, launcherKart, muzzleCFrame(rig, body), targetKart, CONFIG.SalvoSpreadMul, fanDir)
			end)
		end
		task.delay(CONFIG.ShotCount * CONFIG.SalvoStaggerSec + CONFIG.RigLingerSec, finishSpent)
		return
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
		-- Keep the loaded rocket pinned to the muzzle + aim so it can't fall or swing with the animation.
		if loaded then
			pinLoadedRocket(loaded, rig, body)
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
		local targetKart: Model? = pickTarget(launcherKart, forcedTarget)
		if not targetKart then
			-- No target in range. Solo testing fires anyway out the barrel; otherwise hold
			-- fire until an enemy comes into range.
			if not (CONFIG.AutoFireWhenSolo and #Karts.opponents(ownerId) == 0) then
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

		fireMissile(ownerId, launcherKart, muzzleCFrame(rig, body), targetKart)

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

-- "Wingman" skin: the gunner IS one of the caster's own friends, and a DIFFERENT one on every cast —
-- the roster is cycled by activation count, so a race rotates through the buddy list. The KartRPG rig
-- has fixed placeholder body meshes, so ApplyDescription can't reskin it (it only dresses/accessorises).
-- The reliable route is Players:CreateHumanoidModelFromDescription -> use that REAL avatar as the gunner
-- body, with the launcher + Animations transplanted onto it (buildFriendGunner). The roster is fetched +
-- built async per caster, so spawns before a slot is ready fall back to the default gunner.
local WINGMAN_SKIN = "Rocket_Wingman"
local WINGMAN_ROSTER_MAX = 4 -- friends cycled through; each is a built avatar held in memory per caster

type WingmanRoster = {
	ids: { number }?, -- nil until the friends fetch lands
	gunners: { [number]: Model }, -- friendUserId -> ready gunner template (Parent = nil)
}
local wingmanRosters: { [number]: WingmanRoster } = {}

-- Up to WINGMAN_ROSTER_MAX of the caster's friends, sampled evenly across their first friends page so
-- the roster isn't just their oldest accounts. Sorted first: every client must derive the SAME roster in
-- the SAME order or the per-cast rotation would show a different buddy on each screen. Falls back to the
-- caster themselves (no friends).
local function resolveFriendIds(casterUserId: number): { number }
	local ids: { number } = {}
	local ok, pages = pcall(function()
		return Players:GetFriendsAsync(casterUserId)
	end)
	if ok and pages then
		local okPage, page = pcall(function()
			return pages:GetCurrentPage()
		end)
		if okPage and page then
			for _, f in page do
				if type(f.Id) == "number" then
					table.insert(ids, f.Id)
				end
			end
		end
	end
	if #ids == 0 then
		return { casterUserId }
	end
	table.sort(ids)
	if #ids <= WINGMAN_ROSTER_MAX then
		return ids
	end
	local picked: { number } = {}
	local step = #ids / WINGMAN_ROSTER_MAX
	for i = 0, WINGMAN_ROSTER_MAX - 1 do
		table.insert(picked, ids[math.floor(i * step) + 1])
	end
	return picked
end

-- A gunner whose BODY is the friend's real avatar (forced R15 so the clips play), holding the launcher.
-- The launcher + its LeftHand weld offset + the Animations folder are transplanted from the KartRPG
-- template. Named "KartRPG" so all downstream mount/anim/muzzle code treats it identically.
local function buildFriendGunner(desc: HumanoidDescription): Model?
	local okA, avatar = pcall(function()
		return Players:CreateHumanoidModelFromDescription(desc, Enum.HumanoidRigType.R15)
	end)
	if not okA or not (avatar and avatar:IsA("Model")) then
		return nil
	end
	avatar.Name = "KartRPG"
	local hrp = avatar:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") then
		avatar.PrimaryPart = hrp
	end
	local hum = avatar:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None -- no name/health bar over the gunner
	end

	local template = Assets.get("Rocket", CONFIG.GunnerModelPath)
	if template and template:IsA("Model") then
		local launcher = template:FindFirstChild("Rocket Launcher")
		local lh = avatar:FindFirstChild("LeftHand")
		if launcher and lh and lh:IsA("BasePart") then
			-- reuse the template's launcher->LeftHand weld offset so it sits in the friend's hand
			local c0, c1 = CFrame.identity, CFrame.identity
			for _, d in template:GetDescendants() do
				if d:IsA("Weld") and d.Name == "Handle" then
					c0, c1 = d.C0, d.C1
					break
				end
			end
			launcher.Parent = avatar
			local handle = launcher:FindFirstChild("Handle")
			if handle and handle:IsA("BasePart") then
				local w = Instance.new("Weld")
				w.Name = "Handle"
				w.Part0 = lh :: BasePart
				w.Part1 = handle :: BasePart
				w.C0 = c0
				w.C1 = c1
				w.Parent = handle
			end
		end
		local anims = template:FindFirstChild("Animations")
		if anims then
			anims:Clone().Parent = avatar
		end
		template:Destroy()
	end
	return avatar
end

-- Fetch `casterUserId`'s roster once, then build its avatars one at a time: each
-- CreateHumanoidModelFromDescription yields and is heavy, so serialising them keeps a cast from hitching.
local function ensureWingmanRoster(casterUserId: number)
	if wingmanRosters[casterUserId] then
		return
	end
	local state: WingmanRoster = { gunners = {} }
	wingmanRosters[casterUserId] = state
	task.spawn(function()
		local ids = resolveFriendIds(casterUserId)
		state.ids = ids
		for _, friendId in ids do
			if wingmanRosters[casterUserId] ~= state then
				return -- caster left mid-build
			end
			local okDesc, desc = pcall(function()
				return Players:GetHumanoidDescriptionFromUserId(friendId)
			end)
			local gunner = if okDesc and desc then buildFriendGunner(desc) else nil
			if gunner then
				if wingmanRosters[casterUserId] == state then
					state.gunners[friendId] = gunner
				else
					gunner:Destroy()
				end
			end
		end
	end)
end

Players.PlayerRemoving:Connect(function(plr)
	local state = wingmanRosters[plr.UserId]
	if state then
		wingmanRosters[plr.UserId] = nil
		for _, gunner in state.gunners do
			gunner:Destroy()
		end
	end
end)

-- The friend riding shotgun at `castIndex` (a 0-based counter that rises once per cast). Rotation is by
-- count alone, so once the roster is built every client on a cast lands on the same buddy.
--
-- While the roster is still building, the slot's own avatar may not exist yet — take the nearest LATER
-- one that does rather than returning nil, or the warm-up shows the generic gunner even though a real
-- friend is already loaded. Clients can briefly disagree on WHICH buddy during that window; a wrong
-- friend beats no friend, and it converges the moment the builds land.
local function wingmanGunner(casterUserId: number, castIndex: number): Model?
	ensureWingmanRoster(casterUserId)
	local state = wingmanRosters[casterUserId]
	local ids = state and state.ids
	if not state or not ids or #ids == 0 then
		return nil
	end
	for step = 0, #ids - 1 do
		local template = state.gunners[ids[(castIndex + step) % #ids + 1]]
		if template then
			return template:Clone()
		end
	end
	return nil
end

-- ONE rocket, for a real player riding the back seat (GunnerService) instead of the NPC gunner: no
-- ammo counter, no rig, no bail-out, since the rider stays aboard. Runs on every client off the
-- server's broadcast like OnActivated, and the muzzle is resolved from the rider's own character here
-- rather than sent, so nothing about the shot is client-supplied.
-- `overrides` is a sparse table of CONFIG flight/size keys (see `tuned`): the Tank's cannon passes
-- one so the same shot leaves as a big straight shell instead of a small homing rocket.
-- `dirOverride` launches along an explicit world direction instead of straight at the lock. A
-- camera-aimed turret needs it: the relayed aim reaches a remote viewer before that viewer's turret
-- joint has swung, so reading the muzzle's ORIENTATION there would fire along last frame's angle.
-- Position still comes from the muzzle; only the heading is computed.
function RocketLauncher.fireGunnerShot(driverOwnerId: number, driverKart: Model?, rider: Model?, overrides: { [string]: any }?, dirOverride: Vector3?)
	local kart, body = Karts.onActivatedSetup(driverOwnerId, driverKart)
	if not kart or not body then
		return
	end

	local muzzle = rider and rider:FindFirstChild(CONFIG.AmmoSpawnAttach, true)
	local startCF = if muzzle and muzzle:IsA("Attachment")
		then (muzzle :: Attachment).WorldCFrame
		else rigMountCFrame(kart, body)

	local target = Targeting.find(kart, {
		maxStuds = (overrides and overrides.FireRangeStuds) or CONFIG.FireRangeStuds,
		allyFilter = "enemy",
	})
	local targetKart: Model? = target and target.kart or nil
	-- An AIMED shot only locks what it is actually pointing at. Without this the homing quietly
	-- overrules the crosshair: the rocket leaves along the aim and then curves at whichever enemy
	-- Targeting picked, so pointing somewhere hits somewhere else.
	local cone = overrides and overrides.AimConeDeg
	if targetKart and cone and dirOverride and dirOverride.Magnitude > 1e-3 then
		local toTarget = (Karts.getPos(targetKart) or startCF.Position) - startCF.Position
		if toTarget.Magnitude < 1e-3
			or math.deg(math.acos(math.clamp(toTarget.Unit:Dot(dirOverride.Unit), -1, 1))) > cone
		then
			targetKart = nil
		end
	end
	-- noTargetDir is +RightVector -- BEHIND the kart -- because the back-seat gunner faces the rear.
	-- A turret fires where it is pointing, so a muzzle-mounted shot takes the muzzle's own facing
	-- instead; otherwise a tank with nobody in range shoots out of its own back.
	local dir
	if dirOverride and dirOverride.Magnitude > 1e-3 then
		dir = dirOverride.Unit
	elseif targetKart then
		dir = nil
	elseif overrides and overrides.NoTargetUseMuzzle and muzzle and muzzle:IsA("Attachment") then
		dir = startCF.LookVector
	else
		dir = noTargetDir(kart)
	end
	fireMissile(driverOwnerId, kart, startCF, targetKart, nil, dir, overrides)
end

-- Start `userId`'s roster loading before anything needs it. The fetch + avatar builds take seconds, and
-- the first thing that asks for a gunner gets the generic one if they haven't landed — so the garage
-- kicks this on open rather than on the first PREVIEW press. Idempotent.
function RocketLauncher.prewarmWingman(userId: number?)
	if userId and userId > 0 then
		ensureWingmanRoster(userId)
	end
end

-- The gunner rig to spawn: this cast's friend avatar for the Wingman skin once its async build is ready,
-- else the normal KartRPG / per-kart rig. Threads the per-kart animation remap onto whichever it returns.
local function resolveGunner(kartId: string?, casterUserId: number?, skinId: string?, castIndex: number?): Model?
	if skinId == WINGMAN_SKIN and casterUserId and casterUserId > 0 then
		local friend = wingmanGunner(casterUserId, castIndex or 0)
		if friend then
			applyKartAnimIds(friend, kartId)
			return friend
		end
	end
	return loadRig(kartId)
end

-- Garage previews are local-only, so they just walk the Wingman roster on their own counter — every
-- showpiece mount and every replay brings out the next friend. Starts at slot 1, which is also the
-- first one built, so the earliest possible preview still gets a real friend.
local previewGunnerCount = 0

-- Garage preview: spawn the SAME animated gunner the cast uses (KartRPG), mounted on the seat and
-- welded to the Body so it rides the turntable. Returns the rig, its Spawn/Shoot/ShootEnd controller,
-- a live muzzle resolver so the preview launches from the real barrel, and `bail()` which detaches +
-- ragdolls the gunner off the kart exactly like the cast does after the last shot -- no procedural
-- stand-in, no second copy of the mount/aim/bail math. The caller owns cleanup (hands the rig to the
-- garage's tag-wipe). nil if the kart has no Body or no rig.
function RocketLauncher.buildPreviewGunner(kart: Model): { rig: Model, anim: RigAnim, muzzle: () -> CFrame, bail: () -> (), consumeLoaded: () -> (), reloadLoaded: () -> () }?
	local body = Karts.getBody(kart)
	if not body then return nil end
	local mountCF = rigMountCFrame(kart, body)
		* CFrame.Angles(0, math.rad(CONFIG.RigYawOffsetDeg), 0)
	mountCF = mountCF - Vector3.new(0, CONFIG.RigDownStuds, 0)
	local kartId = kart:GetAttribute("KartId")
	local lp = Players.LocalPlayer
	local rig = resolveGunner(if typeof(kartId) == "string" then kartId else nil, lp and lp.UserId, Karts.getSkin(kart, "Rocket"), previewGunnerCount)
	previewGunnerCount += 1
	if not rig then return nil end
	local hrp = rig:FindFirstChild("HumanoidRootPart")
	if not rig.PrimaryPart and hrp and hrp:IsA("BasePart") then
		rig.PrimaryPart = hrp
	end
	if rig.PrimaryPart then
		rig:PivotTo(mountCF)
	else
		rig:MoveTo(mountCF.Position)
	end
	rig.Parent = kart
	mountRig(rig, body)
	if not rig:FindFirstChild(CONFIG.AmmoSpawnAttach, true) then
		attachLauncherToShoulder(rig)
	end
	-- Strip the rig's loose built-in Ammo so it doesn't drop off; no loaded rocket is shown.
	makeLoadedRocket(rig, body)
	return {
		rig = rig,
		anim = makeRigAnim(rig),
		muzzle = function(): CFrame
			return muzzleCFrame(rig, body)
		end,
		-- Loaded rocket is disabled; kept as no-ops so the preview's shot loop needn't branch.
		consumeLoaded = function() end,
		reloadLoaded = function() end,
		-- Detach from the kart + ragdoll off the back, same velocity the cast bails with. No-op on a
		-- rigid (jointless) fallback rig, which would just burst apart.
		bail = function()
			if not rig.Parent or not isJointed(rig) then return end
			detachRig(rig) -- drop the weld tying the rig to the kart body
			-- The preview rig is parented UNDER the kart so it rides the turntable while mounted; once
			-- ragdolling, the garage's per-frame PivotTo on the kart would drag the loose limbs and spin
			-- them with the kart. Reparent to the workspace so physics — not the turntable — owns it.
			local back = (Karts.getCFrame(kart) or body.CFrame).RightVector -- +RightVector = behind the kart
			rig.Parent = workspace
			local vel = Vector3.new(0, CONFIG.BailUpStudsSec, 0)
			local flat = Vector3.new(back.X, 0, back.Z)
			if flat.Magnitude > 1e-3 then
				vel += flat.Unit * CONFIG.BailOutStudsSec
			end
			ragdollRig(rig, vel)
		end,
	}
end

-- The server never builds the rig, so its rockets leave from over the seat on the sim pose.
local SERVER_MUZZLE_UP = 3
local serverSession: { [number]: number } = {}

local function serverMuzzle(kart: Model): Vector3?
	local pos = Karts.getPos(kart)
	return if pos then pos + Vector3.new(0, SERVER_MUZZLE_UP, 0) else nil
end

-- SERVER copy of armLauncher with no rig: same cadence and targeting, landing only on bots (flyForBots).
function RocketLauncher.onServerActivated(ownerId: number, ctx: any)
	local launcher = Karts.findByOwner(ownerId)
	if not launcher then return end
	local kart = launcher :: Model
	local token = (serverSession[ownerId] or 0) + 1
	serverSession[ownerId] = token
	local forcedTarget: Model? = if type(ctx) == "table" and typeof(ctx.forcedVictimId) == "number"
		then Karts.findByOwner(ctx.forcedVictimId)
		else nil
	-- A player's Drifting/OnGround attributes are client-local, so their press snapshot stands in here.
	local act = if type(ctx) == "table" and type(ctx.act) == "table" then ctx.act else {}
	local salvo = act.drift == true or act.airborne == true
		or kart:GetAttribute("Drifting") == true or kart:GetAttribute("OnGround") == false

	if salvo then
		local target = pickTarget(kart, forcedTarget)
		local from, to = serverMuzzle(kart), Karts.getPos(target)
		local baseDir = noTargetDir(kart)
		if from and to and (to - from).Magnitude > 1e-3 then
			baseDir = (to - from).Unit
		end
		local half = math.rad(CONFIG.SalvoFanDeg)
		for i = 1, CONFIG.ShotCount do
			local frac = if CONFIG.ShotCount > 1 then ((i - 1) / (CONFIG.ShotCount - 1)) * 2 - 1 else 0
			task.delay((i - 1) * CONFIG.SalvoStaggerSec, function()
				local at = serverMuzzle(kart)
				if at and serverSession[ownerId] == token then
					local fanDir = CFrame.Angles(0, half * frac, 0):VectorToWorldSpace(baseDir)
					flyForBots(ownerId, kart, at, target, CONFIG.SalvoSpreadMul, fanDir, CONFIG :: any)
				end
			end)
		end
		return
	end

	local ammo, sinceShot, armedFor = CONFIG.ShotCount, CONFIG.ReloadSec, 0
	local conn: RBXScriptConnection
	conn = RunService.Heartbeat:Connect(function(dt: number)
		armedFor += dt
		if ammo <= 0 or armedFor >= CONFIG.MaxArmedSeconds or serverSession[ownerId] ~= token
			or not Karts.isAlive(kart) then
			conn:Disconnect()
			return
		end
		sinceShot += dt
		if sinceShot < CONFIG.ReloadSec then return end
		local target = pickTarget(kart, forcedTarget)
		if not target and not (CONFIG.AutoFireWhenSolo and #Karts.opponents(ownerId) == 0) then
			return
		end
		local at = serverMuzzle(kart)
		if not at then return end
		sinceShot = 0
		ammo -= 1
		flyForBots(ownerId, kart, at, target, nil, nil, CONFIG :: any)
	end)
end

-- SERVER, bots only: gunner and tank shots are drawn per client off a broadcast, so nothing else lands them on a bot.
function RocketLauncher.fireBotShot(driverOwnerId: number, dir: Vector3, overrides: { [string]: any }?)
	local kart = Karts.findByOwner(driverOwnerId)
	local startPos = if kart then serverMuzzle(kart) else nil
	if not (kart and startPos) then return end
	local C = tuned(overrides)
	local target = Targeting.find(kart, { maxStuds = C.FireRangeStuds, allyFilter = "enemy" })
	local targetKart: Model? = target and target.kart or nil
	-- Same aim cone as fireGunnerShot, so the server copy locks what the drawn shot locks.
	local cone = overrides and overrides.AimConeDeg
	if targetKart and cone and dir.Magnitude > 1e-3 then
		local toTarget = (Karts.getPos(targetKart) or startPos) - startPos
		if toTarget.Magnitude < 1e-3
			or math.deg(math.acos(math.clamp(toTarget.Unit:Dot(dir.Unit), -1, 1))) > cone
		then
			targetKart = nil
		end
	end
	flyForBots(driverOwnerId, kart, startPos, targetKart, nil, dir, C)
end

function RocketLauncher.onActivated(ownerId: number, _abilityId: string, kartModel: Model?, ctx: { forcedVictimId: number? }?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		-- Every client gets the same forcedVictimId off the activation broadcast, so they all lock the
		-- same kart without replicating a per-missile target.
		local forcedTarget: Model? = if ctx and typeof(ctx.forcedVictimId) == "number"
			then Karts.findByOwner(ctx.forcedVictimId :: number)
			else nil

		-- Spawn the gunner at the Body's NpcMountSit seat: the kart's authored rig if
		-- present, else a procedural stand-in. Mounted to the Body.
		local mountCF = rigMountCFrame(kart, body)
			* CFrame.Angles(0, math.rad(CONFIG.RigYawOffsetDeg), 0)
		mountCF = mountCF - Vector3.new(0, CONFIG.RigDownStuds, 0) -- lower onto the seat
		local kartId = kart:GetAttribute("KartId")
		-- Bump the session token so any rig still armed from a previous activation folds up instead of
		-- stacking a second launcher. Doubles as the Wingman rotation index: every client counts this
		-- kart's activations itself, so they all land on the same friend without replicating a pick.
		local casts = (kart:GetAttribute(SESSION_ATTR) :: number? or 0) -- 0-based Wingman rotation index
		local token = casts + 1
		kart:SetAttribute(SESSION_ATTR, token)
		local authoredRig = resolveGunner(if typeof(kartId) == "string" then kartId else nil, ownerId, Karts.getSkin(kart, "Rocket"), casts)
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

		-- Salvo combo: drifting OR airborne on cast dumps all 3 rockets at once. Both flags are
		-- replicated attributes rather than the client-authored `act` snapshot, so every client
		-- independently reaches the same verdict and renders the same burst.
		local salvo = kart:GetAttribute("Drifting") == true
			or kart:GetAttribute("OnGround") == false

		-- Stay armed until the 3 rockets are spent (rig despawns then).
		armLauncher(ownerId, kart, rig, body, token, salvo, forcedTarget)
	end

return RocketLauncher
