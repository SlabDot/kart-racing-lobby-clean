--!strict
--@title: GunnerConfig
--[[@description:
	The back-seat RPG rider (/gunner): shared by GunnerService, GunnerController and AdminCommands so
	the remote names and the cooldown can't drift apart.
]]

local GunnerConfig = {
	RiderAttr = "GunnerRidingFor", -- driver's userId, replicated for the client + the explorer
	DriverAttr = "GunnerRiderId",

	StateRemote = "GunnerState", -- S->C: { mounted, driverId } or { notice }
	FireRemote = "GunnerFire", -- C->S, no payload
	ShotRemote = "GunnerShot", -- S->C on the layer: { driverId, riderId }

	Cooldown = 2.5,
	-- The server's copy runs this much shorter, so a press that arrives a hair early on jitter isn't
	-- silently eaten -- which reads as a broken button.
	CooldownGrace = 0.15,

	SeatAttach = "NpcMountSit", -- the NPC gunner's own seat: pose, audit and skins all carry over
	SeatYawDeg = 90, -- the seat's LookVector is sideways; 90 faces the kart's rear
	SeatLiftStuds = 0,

	LauncherAbility = "Rocket",
	LauncherModel = "Rocket Launcher",
	MountAttach = "LauncherMount",
	HandOffset = CFrame.new(0, 0, -1.2),
	LauncherYawDeg = 90,
	WeldName = "_gunnerRideWeld",

	AnimSourceRig = "Kart1", -- Assets/Rigs/RocketGunners/<rig>/Animations
	AnimIdle = "Spawn", -- the idle is baked into this clip's tail, not a clip of its own
	AnimShoot = "Shoot",
	IdleTailSec = 1.0,
}

return GunnerConfig
