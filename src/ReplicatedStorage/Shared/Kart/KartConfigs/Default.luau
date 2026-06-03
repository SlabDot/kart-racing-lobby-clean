--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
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

	-- Punchier baseline. Was 80, felt slow even at top speed. Nudged 130->138
	-- to WIDEN the speed gap: top speed is now a distinct, earned reward you
	-- only reach on long straights, not the speed you corner at.
	BaseTopSpeed = 138,
	-- Slower onramp so top speed is EARNED, not instant: 34->26 = ~5.3s of held
	-- throttle to top (was ~3.8s). You spend most of the lap in the controllable
	-- mid-range instead of pinned at full tilt, so the kart stops feeling darty
	-- and you stop kissing the wall out of every corner.
	-- NOTE: BaseAccel is now the MID reference for the Rocket-League throttle curve
	-- (Integrator ACCEL_LAUNCH_MULT/ACCEL_TOP_MULT): effective accel is ~1.6x this
	-- off the line and ~0.3x near top, so launches feel punchy and top is earned.
	BaseAccel = 26,
	-- Brake raised 80->120 toward RL's very strong brake (RL ~stops from max in
	-- ~1s). Snappy, deliberate stops without the kart's full RL-grade slam.
	BrakeAccel = 120,
	-- RollingFriction stud/s² = coast/engine-brake. Raised 31->45 to match RL's
	-- snappy lift-off feel (RL coasts at ~0.37x top speed/sec): let off the
	-- throttle and you noticeably shed speed, so throttle control reads clearly.
	RollingFriction = 45,
	ReverseTopSpeed = 40,
	ReverseAccel = 28,
	OverspeedDecay = 50,

	-- Yaw-rate tuning calibrated against MK8DX reference values:
	-- Drive_DirRotH ranges 0.0065-0.014 per frame at 60 fps, which works
	-- out to ~22-50 deg/s peak turn rate. Our LowSpeedYawRate (rad/s) of
	-- 1.3 = ~75 deg/s peaks well above MK but the speed-gate (RampSpeed)
	-- keeps it from snapping in immediately as the kart picks up speed.
	-- Tapers to ~37 deg/s at top speed, matching MK mid-handling.
	-- SPEED-SENSITIVE steering is how one digital A/D key takes both tight and wide
	-- curves: strong yaw when slow (tight corners), gentle yaw at speed (wide road
	-- sweepers don't over-turn). This is the WIDE end of that spread -- high turn-in
	-- authority at low speed so you can actually carve a tight corner once you've
	-- scrubbed speed (Space-slow / brake / drift). Raised 0.8->1.3.
	LowSpeedYawRate = 1.3,
	-- Bumped from 0.65 so the kart keeps real turning authority at top
	-- speed (~57 deg/s instead of ~37). Was a known sticking point --
	-- corners at top speed felt like the wheel went mushy. Drift inherits
	-- this via Steering.yawRateMagAt * DriftYawMultiplier, so high-speed
	-- drift also gets the lift.
	-- The GENTLE end of the speed-sensitive spread, but bumped 0.7->0.9 so the kart
	-- still has real turn authority at top speed (you asked for "steer more at
	-- speed"). Radius at top ~153 studs now -- carves road sweepers without needing
	-- to scrub speed, while LowSpeedYawRate still adds extra bite for tight corners.
	HighSpeedYawRate = 0.9,
	-- Higher ramp speed = more gradual onramp. At 18 the kart doesn't get
	-- full yaw authority until it's moving briskly, killing the spin-out-
	-- at-standstill feel.
	YawRateRampSpeed = 18,
	-- < 1 = falloff bows toward low-speed yaw rate, so mid-speed corners
	-- (~50-70% of top) keep more authority. Linear (1.0) gave a too-rapid
	-- handoff that felt like the kart "let go" of the road near top. Raised
	-- 0.7->0.85 so authority hands off a bit more gently with speed -- the kart
	-- is less darty in the mid-range without going mushy at top.
	SteerCurveExp = 0.85,

	-- Low entry gate so drifting is EASY to reach into -- you can break into a
	-- slide out of slow corners and standing-start rolls without building speed
	-- first. Dropped to 4 so it's available almost off the line.
	DriftMinSpeed = 4,
	-- Drift yaw amp. Lowered 1.7->1.4: at 1.7 even a neutral drift turned ~1.36x
	-- tighter than normal steering, so it over-rotated and you couldn't hold a
	-- curve. At 1.4 the steer blends below put NEUTRAL drift at roughly normal arc
	-- (follows a curve), INWARD steer tightens to ~1.4x (hairpins), and OUTWARD
	-- widens/straightens -- so the slide tracks corners instead of spinning inside.
	DriftYawMultiplier = 1.4,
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
	-- Steering INTO the drift (tighten / flip to the other side). Raised 1.0->1.5
	-- so switching drift direction and snapping the line is responsive -- it was
	-- sluggish after the arc-widening rebalance. This multiplies the speed-scaled
	-- yawRateMagAt, so the flip is naturally quicker at low speed and wider at high
	-- speed (depends on speed), just with more authority than neutral.
	DriftSteerInwardMul = 1.5,
	-- Neutral steer = ~normal-steering arc (0.65 x 1.4 ≈ 0.9x), so a hands-off
	-- drift TRACKS a curve instead of cutting inside it. Steer inward to tighten,
	-- outward to widen. Lowered 0.8->0.65 as part of the "hold a curve" rebalance.
	DriftSteerNeutralMul = 0.65,
	-- Outward steer straightens the line but never reverses yaw. Old
	-- negative value (-0.15) flipped yaw direction on the wrong key
	-- press and made release feel chaotic.
	DriftSteerOutwardMul = 0.3,
	-- Drift turbo timings (at full inward drift; charge rate = 100/s so a threshold
	-- IS its time in seconds * 100). Lowered so tiers land in REAL corner lengths --
	-- the old 3/5/8s meant you basically never earned a boost mid-race, so drifting
	-- felt pointless. Now: tier 1 at 1.1s (a normal corner), tier 2 at 2.4s (a
	-- sweeper), tier 3 at 4s (a long committed slide). Charge is steer-weighted, so
	-- outward steer still takes longer.
	DriftChargeRate = 100,
	DriftChargeOutwardScale = 0.4,
	DriftTier1Charge = 110,
	DriftTier2Charge = 240,
	DriftTier3Charge = 400,
	-- Boost magnitudes stack additively with BaseTopSpeed via the boost
	-- max-rule. T1 ~ small pop, T2 ~ noticeable boost, T3 ~ strong
	-- reward for a long held drift. Was tuned higher (12/22/34) but
	-- felt too much on every drift-release — T3 used to overshadow
	-- NitroBoost (mag 30). Toned down ~35% so drifting is one tool
	-- among several, not the dominant accelerator.
	-- Release-boost magnitudes cut ~40% (8/14/22 -> 5/8/13): the pop on
	-- drift-release was too strong, launching you past the corner. Now it's a
	-- modest reward that rises with the tier, not a slingshot.
	DriftReleaseBoost1Magnitude = 5,
	DriftReleaseBoost1Duration = 0.45,
	DriftReleaseBoost2Magnitude = 8,
	DriftReleaseBoost2Duration = 0.85,
	DriftReleaseBoost3Magnitude = 13,
	DriftReleaseBoost3Duration = 1.3,

	CoinTopSpeedBonusPerCoin = 0.015,
	MaxCoins = 10,

	RestingYOffset = 2.54,

	AirYawRateMultiplier = 0.4,
	RampLaunchVelocityScale = 0.4,
	Mass = 1.0,

	-- "Top-end surge": holding top speed should FEEL like the kart digs in and
	-- pulls harder, not just sit at a soft cap. The old values took ~8s to build
	-- (3s hold + 20/4 ramp), so reaching top felt like nothing. Now it kicks in
	-- after ~1.2s and the +28 surge builds in ~1.8s, so the kart visibly pushes
	-- past base top speed when you keep it pinned -- a strong, rewarding top end.
	SustainBoostEnabled = true,
	SustainBoostHoldTime = 1.2,
	SustainBoostMagnitude = 28,
	SustainBoostSpeedThreshold = 0.99,
	SustainBoostRampUpRate = 15,
	SustainBoostRampDownRate = 25,
}
