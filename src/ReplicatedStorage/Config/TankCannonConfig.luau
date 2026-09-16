--!strict
--@title: TankCannonConfig
--[[@description:
	The Tank kart's built-in cannon: shared by TankCannonService and TankCannonController so the
	remote names and the cooldown can't drift apart.
]]

local TankCannonConfig = {
	-- Full 360 traverse: the turret is not limited to a forward arc. 180 means "anywhere", since a
	-- relayed aim is wrapped into [-180, 180] rather than clamped. NOTE this deliberately gives up
	-- the guarantee the old 40deg arc bought -- the server can no longer refuse a shot for pointing
	-- somewhere the driver couldn't have aimed, because now every direction qualifies.
	YawLimitDeg = 180,

	-- Only this kart model carries a cannon. Server-side this is the whole eligibility test, so
	-- it must be the model name the skin spawns under, not the base kart id.
	Model = "Tank",

	FireRemote = "TankCannonFire", -- C->S, no payload
	ShotRemote = "TankCannonShot", -- S->C on the layer: { driverId }

	-- A deliberate shot, not a firehose.
	Cooldown = 1.0,
	-- MUST stay below Cooldown: the server gate is (Cooldown - CooldownGrace), and a grace larger
	-- than the cooldown makes it negative, which disables the server cooldown entirely and leaves
	-- RateLimit as the only limiter.
	CooldownGrace = 0.1,
	-- Flood guard only; the cooldown above is the real gate.
	FireRate = 6,

	Key = Enum.KeyCode.F,
	-- Two separate points, and they must stay separate. RocketLauncher finds MuzzleAttach recursively
	-- and spawns the shell CENTRED on it, so it has to sit far enough out that the shell's own length
	-- doesn't put its tail inside the tank. The flash is the opposite problem: it belongs ON the gun,
	-- and firing it from the shell's spawn point leaves it hanging in mid-air ahead of the barrel.
	MuzzleAttach = "RocketAmmoSpawn", -- shell spawn, ~2.5 studs past the barrel tip
	FlashAttach = "MuzzleFlash", -- muzzle flash, at the barrel tip itself

	-- Flight/size overrides handed to RocketLauncher.fireGunnerShot. A tank round is not a rocket:
	-- it leaves the barrel already fast, flies almost flat, and barely steers -- it is AIMED, not
	-- guided, so a dodge beats it by moving rather than by out-turning it. Blast is deliberately NOT
	-- overridable; it lands the same hit as every other rocket, balanced in one place.
	Shell = {
		-- A shell, not a dart. NOTE this is coupled to where the muzzle attachment sits on the model:
		-- the Ammo model is 3.47 studs long, so at 2.3x the shell is 8 studs and extends ~4 of them
		-- BACKWARDS from the spawn point. Barrel.RocketAmmoSpawn is placed at barrel-local X -5.77 so
		-- that tail clears the barrel tip and the turret; raise this scale without moving the
		-- attachment further forward and the shell spawns inside the tank again.
		AmmoScale = 2.3,
		-- Muzzle velocity, so it does NOT wind up out of the tube like the rocket does.
		MissileStartSpeedStudsSec = 150,
		MissileMaxSpeedStudsSec = 210, -- still ~1.6x the rocket and past kart top speed, but trackable
		MissileAccelStudsSec2 = 180,
		MissileTurnRateDeg = 8, -- near-straight; 135 is the rocket's chasing turn
		AimSpreadStuds = 2, -- tight: the turret aimed this one
		WeaveAmplitudeStuds = 0, -- shells don't snake
		-- Fuse radii sized to the speed: at 210 studs/s a frame covers ~7 studs, so the rocket's
		-- 6-stud fuse could still step past a kart between samples. Not larger than it needs to be --
		-- an oversized fuse pops the shell early and reads as a near-miss killing you.
		ProximityFuseStuds = 8,
		ArmingDistanceStuds = 16,
		-- These were only ever cut to bound the 10-shots/sec firehose (every live shell is its own
		-- model + Heartbeat on every client in the layer). At a 1s cooldown a full-life shell is
		-- ~3.5s, so about 4 are live at worst -- the short range was an artefact of the spam, not a
		-- balance decision, so it goes back.
		MaxFlightSeconds = 4.0,
		MaxRangeStuds = 700,

		-- Blast. Overridable only since the tank asked for it -- the Rocket ability keeps CONFIG's
		-- numbers (radius 12, shove 15, hop 7) so the ability is untouched by this.
		ExplosionRadiusStuds = 18,
		HitShoveOutStudsSec = 40, -- 15 on a rocket: this genuinely launches you
		HitHopUpStudsSec = 16, -- the hop is what makes a shove register on a grounded kart at all
		-- A DEAD STOP, where the rocket only trims your pace. The slow channel multiplies ground
		-- velocity each tick, so 0 pins them at zero for the whole window rather than letting the
		-- integrator claw speed back between ticks. The shove above still lands: it rides the air
		-- channel, so a hit kart is thrown, then touches down stationary.
		HitSlowFactor = 0,
		-- MUST stay below Cooldown, or one tank holding F keeps a victim permanently frozen.
		HitSlowSeconds = 0.6,
		-- The shell pins instead of throttling, so it skips the rocket's speed cap — stacking a
		-- second of ceiling behind the pin would extend the hit past the stop it is meant to be.
		HitCapFactor = 1,
		ReportsHitDamage = false,
		-- The Rocket blast spins its victims; a shell does not. Being pinned AND spun reads as a
		-- physics glitch rather than as a hit, so the tank keeps the stun (input loss, which is
		-- the stop) and drops the tumble.
		HitTumbleRateDeg = 0,
		HitStunSeconds = 0.6, -- pinned: the Rocket base dropped its stun, the shell still stops you
		HighSpeedVfxFrac = 0.35, -- wind/ring VFX almost immediately, since it starts fast
		InheritKartSpeedFactor = 0, -- muzzle velocity dominates; adding kart speed is noise here
		FireRangeStuds = 190,
		-- Fire along the barrel when nobody is in range. Without this the shot falls back to
		-- noTargetDir, which points BEHIND the kart (it was written for the rear-facing gunner).
		NoTargetUseMuzzle = true,
	},

	RecoilAmount = 1.0,
	-- Hull kick, fed to ChassisTilt.jolt. A deliberate SHOVE now rather than a nudge -- one shot
	-- should rock the whole tank back.
	ChassisJolt = 0.55,
	-- ...but not ten times a second. A full-strength kick every 0.1s just saturates both springs into
	-- a permanently-raised barrel and a hull that never settles, which reads as broken rather than
	-- powerful. So the kick scales with the gap since the last shot: a considered single shot lands
	-- the full weight, sustained fire decays to a rumble underneath it.
	FullKickGapSec = 0.8,
	MinKickScale = 0.22,
	-- Muzzle flash lifetime. Short: at 10 shots/sec a long-lived burst rig stacks into a permanent
	-- fireball hanging off the barrel.
	FlashSeconds = 0.45,
	-- The source rig is Rocket's RocketExplosion -- a full detonation authored to read from across the
	-- track, and it is a PART, not a Model, so Model:ScaleTo does nothing to it. Measured: its largest
	-- particle peaks at 61.6 studs against a 14-stud tank, i.e. 442% of the whole vehicle. These
	-- numbers are picked off the barrel, not by eye: 0.06 puts the biggest particle at ~3.7 studs,
	-- a bit over 2x the barrel's 1.71 thickness, which is what a muzzle flash should look like.
	FlashScale = 0.06,
	FlashEmitScale = 0.25,
	-- The rig carries 37 emitters. That is a detonation's worth of layering; at 10 shots/sec it is
	-- also 370 emitter bursts a second per tank, per viewer. A flash needs a handful.
	FlashMaxEmitters = 8,
}

return TankCannonConfig
