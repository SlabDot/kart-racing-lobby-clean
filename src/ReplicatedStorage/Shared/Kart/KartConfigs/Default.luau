--!strict
--@title: KartConfigs/Default
--[[@description:
	Default kart descriptor + per-kart stats. Balanced baseline tunables
	the standard kart spawns with. Pure data — no functions.
]]

return {
	Id = "Default",
	Name = "Standard",
	Description = "Balanced stats. Friendly to new players.",
	Icon = "🏎️",

	-- Punchier baseline. Was 80, felt slow even at top speed.
	BaseTopSpeed = 130,
	-- Reaches top speed in ~2.5s of held throttle.
	BaseAccel = 50,
	BrakeAccel = 80,
	-- RollingFriction stud/s². Bumped slightly so the kart still feels
	-- like it has weight at the new higher top speeds.
	RollingFriction = 25,
	ReverseTopSpeed = 40,
	ReverseAccel = 28,
	OverspeedDecay = 50,

	-- Yaw-rate tuning calibrated against MK8DX reference values:
	-- Drive_DirRotH ranges 0.0065-0.014 per frame at 60 fps, which works
	-- out to ~22-50 deg/s peak turn rate. Our LowSpeedYawRate (rad/s) of
	-- 1.3 = ~75 deg/s peaks well above MK but the speed-gate (RampSpeed)
	-- keeps it from snapping in immediately as the kart picks up speed.
	-- Tapers to ~37 deg/s at top speed, matching MK mid-handling.
	LowSpeedYawRate = 1.3,
	-- Bumped from 0.65 so the kart keeps real turning authority at top
	-- speed (~57 deg/s instead of ~37). Was a known sticking point --
	-- corners at top speed felt like the wheel went mushy. Drift inherits
	-- this via Steering.yawRateMagAt * DriftYawMultiplier, so high-speed
	-- drift also gets the lift.
	HighSpeedYawRate = 1.0,
	-- Higher ramp speed = more gradual onramp. At 18 the kart doesn't get
	-- full yaw authority until it's moving briskly, killing the spin-out-
	-- at-standstill feel.
	YawRateRampSpeed = 18,
	-- < 1 = falloff bows toward low-speed yaw rate, so mid-speed corners
	-- (~50-70% of top) keep more authority. Linear (1.0) gave a too-rapid
	-- handoff that felt like the kart "let go" of the road near top.
	SteerCurveExp = 0.7,

	-- Lower entry gate so you can drift out of slow corners and from
	-- standing-start rolls without having to accelerate first.
	DriftMinSpeed = 6,
	-- Lower yaw amp = more controllable arc. 2.0 was a tight pull; 1.6
	-- keeps drift visibly more turny than non-drift steering but doesn't
	-- yank the kart sideways.
	DriftYawMultiplier = 1.6,
	DriftMaxSlipAngle = math.rad(60),
	-- Time constant for velDirAngle easing back to yaw. Controls both
	-- drift-release feel AND post-wall-slide recovery (= how fast motion
	-- direction returns to following the player's facing after the kart
	-- slides on a wall). 0.1 = ~15%/tick = recovers in ~0.3 s.
	DriftReleaseTau = 0.1,

	-- Hop just needs to clear stick-ground (vY < 5). 14 = ~0.18s up,
	-- ~0.35s total airtime -- short enough to feel responsive and lets
	-- the player commit to the slide quickly.
	DriftHopSpeed = 14,
	DriftSteerInwardMul = 1.0,
	-- Neutral steer should still produce a strong arc -- this is the
	-- "auto-turn" feel from MK where releasing the stick still circles.
	DriftSteerNeutralMul = 0.8,
	-- Outward steer straightens the line but never reverses yaw. Old
	-- negative value (-0.15) flipped yaw direction on the wrong key
	-- press and made release feel chaotic.
	DriftSteerOutwardMul = 0.3,
	-- ~1.2s for tier 1, ~2.6s for tier 2, ~4.0s for tier 3 of held
	-- inward drift at full charge rate. Tweak the rate (not the
	-- thresholds) if you want to scale the whole curve.
	-- Faster charge + lower thresholds = tier 1 in ~0.7s of inward
	-- drift, tier 3 in ~2.6s. Old values doubled both feel like a
	-- chore on short corners.
	DriftChargeRate = 130,
	DriftChargeOutwardScale = 0.4,
	DriftTier1Charge = 90,
	DriftTier2Charge = 200,
	DriftTier3Charge = 330,
	-- Boost magnitudes stack additively with BaseTopSpeed via the boost
	-- max-rule. T1 ~ small pop, T2 ~ noticeable boost, T3 ~ strong
	-- reward for a long held drift. Was tuned higher (12/22/34) but
	-- felt too much on every drift-release — T3 used to overshadow
	-- NitroBoost (mag 30). Toned down ~35% so drifting is one tool
	-- among several, not the dominant accelerator.
	DriftReleaseBoost1Magnitude = 8,
	DriftReleaseBoost1Duration = 0.45,
	DriftReleaseBoost2Magnitude = 14,
	DriftReleaseBoost2Duration = 0.85,
	DriftReleaseBoost3Magnitude = 22,
	DriftReleaseBoost3Duration = 1.3,

	CoinTopSpeedBonusPerCoin = 0.015,
	MaxCoins = 10,

	RestingYOffset = 2.54,

	AirYawRateMultiplier = 0.4,
	RampLaunchVelocityScale = 0.4,
	Mass = 1.0,

	SustainBoostEnabled = true,
	SustainBoostHoldTime = 3.0,
	SustainBoostMagnitude = 20,
	SustainBoostSpeedThreshold = 0.99,
	SustainBoostRampUpRate = 4,
	SustainBoostRampDownRate = 25,
}
