--!strict
--@title: GunnerConfig
--[[@description:
	The back-seat RPG rider (/gunner): shared by GunnerService, GunnerController and AdminCommands so
	the remote names and the cooldown can't drift apart.
]]

local GunnerConfig = {
	-- The one switch for every ride: /gunner, /duo and DuoMode all reach GunnerService.mount, so
	-- nothing can start a ride while this is false. It was off while the aim streamed as two REPLICATED
	-- player attributes at AimSendHz -- reliable, and sent to every client in the server whether or not
	-- they could see the kart (docs/attribute-audit.md). It now rides AimRemoteRelay: unreliable, and
	-- addressed to the match layer that can actually see the ride.
	Enabled = true,

	RiderAttr = "GunnerRidingFor", -- driver's userId, replicated for the client + the explorer
	DriverAttr = "GunnerRiderId",

	StateRemote = "GunnerState", -- S->C: { mounted, driverId } or { notice }
	FireRemote = "GunnerFire", -- C->S: aimYaw, aimPitch (radians)
	ShotRemote = "GunnerShot", -- S->C on the layer: { driverId, riderId, aimYaw, aimPitch }
	AimRemote = "GunnerAim", -- C->S: aimYaw, aimPitch, throttled to AimSendHz
	AimRelayRemote = "GunnerAimRelay", -- S->C on the layer, UNRELIABLE: { riderId, aimYaw, aimPitch }

	-- Aim is relayed KART-LOCAL, as the tank turret's is: yaw 0 points straight out the back (the
	-- authored seat pose) and grows counter-clockwise, so a pose sampled at AimSendHz still lands on
	-- the right heading after the kart has turned under it. Pitch is world, measured off the horizon.
	AimSendHz = 12,
	AimRate = 24, -- flood guard on the aim remote; AimSendHz is what the client actually sends at
	MinPitchDeg = -35,
	MaxPitchDeg = 55,
	-- The rider is welded rigid, so elevation has to come out of the whole body. Full pitch folds them
	-- over the boot; a fraction reads as leaning into the shot, and the rocket still flies on the true
	-- angle -- the shot carries an explicit direction rather than taking the muzzle's facing.
	BodyLeanFrac = 0.35,
	-- Aim decides the lock: an enemy further off the crosshair than this isn't the one being shot at,
	-- so the rocket flies straight down the sights instead of curving at whoever happens to be near.
	Shot = { AimConeDeg = 25, ReportsHitDamage = false },

	-- Over-the-shoulder rig, built in the aim frame (see GunnerAim): +Z is behind the gunner.
	CamDist = 9.5,
	CamHeight = 2.6,
	CamShoulder = 2.4,
	CamFov = 74,
	CamOccludeSkin = 1.0,
	CamOccludeMin = 2.5,
	AimTau = 0.05, -- aim smoothing; short enough that the crosshair still feels directly driven
	MouseSensitivity = 0.0032,
	TouchSensitivity = 0.006,
	PadSensitivity = 2.4, -- radians/sec at full stick
	PadDeadzone = 0.16,
	UnlockKey = Enum.KeyCode.LeftAlt, -- held: hand the cursor back so the rider can reach other UI
	UnlockToggleKey = Enum.KeyCode.LeftControl, -- the same, latched: a panel needs both hands

	Cooldown = 2.5,
	-- The server's copy runs this much shorter, so a press that arrives a hair early on jitter isn't
	-- silently eaten -- which reads as a broken button.
	CooldownGrace = 0.15,

	SeatAttach = "NpcMountSit", -- the NPC gunner's own seat: pose, audit and skins all carry over
	-- NpcMountSit is authored facing the kart's SIDE; +90 turns the rider to face the kart's FRONT,
	-- the same pose the NPC gunner rig takes. They shoot back over their shoulder -- GunnerAim's
	-- poseRider turns the BODY round from the aim, it does not follow it.
	SeatYawDeg = 90,
	SeatLiftStuds = 0,

	LauncherAbility = "Rocket",
	LauncherModel = "Rocket Launcher",
	MountAttach = "LauncherMount",
	HandOffset = CFrame.new(0, 0, -1.2),
	-- Degrees about the launcher's own X/Y/Z, applied to the hand mount pose.
	LauncherRotDeg = Vector3.new(0, 90, 0),
	WeldName = "_gunnerRideWeld",

	AnimSourceRig = "Kart1", -- Assets/Rigs/RocketGunners/<rig>/Animations
	AnimIdle = "Spawn", -- the idle is baked into this clip's tail, not a clip of its own
	AnimShoot = "Shoot",
	IdleTailSec = 1.0,
}

return GunnerConfig
