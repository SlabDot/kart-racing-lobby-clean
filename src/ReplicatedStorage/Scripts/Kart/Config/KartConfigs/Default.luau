--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/Default
--[[@description: Default kart descriptor + balanced baseline stats. Pure data. ]]

return {
	Id = "Default",
	Name = "Standard",
	Description = "Default car",
	Icon = "🏎️",
	Rarity = "Common",

	-- Baseline engine voice. Names resolve from SoundLibrary/Karts/Default; each ships
	-- pointing at the shared engine default, so an unauthored kart never goes silent.
	Sounds = {
		EngineIdle = "Default EngineIdle",
		EngineDrive = "Default EngineDrive",
		EngineReverse = "Default EngineReverse",
		BoostPop = "Default BoostPop",
	},

	BaseTopSpeed = 138,
	-- NOTE: BaseAccel is the MID reference for the throttle curve (Integrator
	-- ACCEL_LAUNCH_MULT/ACCEL_TOP_MULT): effective accel is ~1.6x off the line and
	-- ~0.3x near top, so launches feel punchy and top is earned.
	BaseAccel = 23,
	BrakeAccel = 120,
	RollingFriction = 45,
	ReverseTopSpeed = 100,
	ReverseAccel = 50,
	ReversePivotExitAccel = 400,
	ReversePivotExitTime = 0.8,
	OverspeedDecay = 50,

	-- Speed-sensitive steering lets one A/D key take both tight and wide curves:
	-- strong yaw when slow (tight corners), gentle yaw at speed (sweepers don't
	-- over-turn). LowSpeedYawRate is the WIDE end -- high turn-in authority once
	-- you've scrubbed speed.
	LowSpeedYawRate = 1.65,
	-- GENTLE end of the spread; still keeps real turn authority at top speed. Drift
	-- inherits this via Steering.yawRateMagAt * DriftYawMultiplier.
	HighSpeedYawRate = 1.2,
	-- Higher ramp speed = more gradual onramp; kart doesn't get full yaw authority
	-- until moving briskly, killing the spin-out-at-standstill feel.
	YawRateRampSpeed = 14,
	-- < 1 = falloff bows toward low-speed yaw rate, so mid-speed corners keep more
	-- authority.
	SteerCurveExp = 0.85,

	-- Low entry gate so drifting is reachable almost off the line.
	DriftMinSpeed = 4,
	-- Drift yaw amp. With the steer blends below, NEUTRAL drift tracks roughly a
	-- normal arc, INWARD tightens to ~1.4x (hairpins), OUTWARD widens/straightens.
	-- Higher = rotates harder into the slide, so it reaches the slip cap faster.
	DriftYawMultiplier = 1.85,
	-- Hard cap on the slide angle (facing vs travel). This is the "how sideways" lever
	-- and the whole reason a drift reads as a drift -- do NOT tune the icy feel out of
	-- here, that lives in DriftReleaseTau (how fast motion re-follows facing).
	-- 60, not 74: at 74 the kart is most of the way to perpendicular and a slide spans far more
	-- track than these roads have to give, so the drift itself was what put you in the wall.
	DriftMaxSlipAngle = math.rad(60),
	-- velDirAngle easing back to yaw. Controls drift-release feel AND post-wall-slide
	-- recovery (how fast motion direction returns to facing). Also the NORMAL steering
	-- lag, so it doubles as the grip knob: lower = the kart goes where it points.
	DriftReleaseTau = 0.07,
	-- Drift EXIT is its own re-follow, slower than DriftReleaseTau so the last of the slip
	-- unwinds as an arc rather than a 70ms snap. Bias splits the correction: 0 swings the
	-- MOTION onto the nose (predictable, but the trajectory jerks), 1 swings the BODY onto
	-- the slide line (smooth, but you leave the corner away from where the camera points --
	-- at 0.75 that got reported as the boost firing off at random). Players override it
	-- per-taste on the Drift Exit slider; this is only the starting point.
	DriftExitTau = 0.12,
	DriftExitAlignBias = 0.5,
	DriftExitAlignTime = 0.2,
	-- Mid-drift flip commitment. A keyboard steer is only ever -1/0/+1, but a touch stick
	-- and a gamepad sweep THROUGH zero on the way out of a turn -- a bare sign test flipped
	-- the locked slide on a thumb wobble and threw the kart across the corner. A flip must
	-- be a deliberate push, held.
	DriftFlipSteerThreshold = 0.55,
	DriftFlipHoldTime = 0.1,
	-- Drifting pays WHILE you slide, not only on release: +6 at tier 0 rising to +12 at tier 3, on
	-- top of a sustain bonus the slide no longer bleeds off.
	--
	-- HELD DELIBERATELY UNDER THE RELEASE BOOSTS (10/18/28). At +12/+4 the slide carried 16/20/24
	-- against release boosts of 10/18/28, so letting go of a tier-1 or tier-2 drift LOWERED the cap
	-- and the release was a net loss -- the charge bar paid you to keep sliding. The release is the
	-- payoff; sliding is the setup, and it has to stay the smaller of the two at every tier.
	DriftTopSpeedBonus = 6,
	DriftTopSpeedBonusPerTier = 2,
	DriftAccelMult = 1.25,

	-- Just needs to clear stick-ground (vY < 5); short airtime so the player can
	-- commit to the slide quickly.
	DriftHopSpeed = 14,
	-- Steering INTO the drift (tighten / flip to the other side). Multiplies the
	-- speed-scaled yawRateMagAt, so the flip is quicker at low speed, wider at high.
	DriftSteerInwardMul = 1.5,
	-- Neutral steer ≈ normal-steering arc so a hands-off drift TRACKS a curve instead
	-- of cutting inside it. Steer inward to tighten, outward to widen.
	DriftSteerNeutralMul = 0.65,
	-- Outward steer straightens the line but never reverses yaw (negative would flip
	-- yaw direction on the wrong key press). At 0.3 (x1.85 yaw = 0.56x normal) a slide aimed at a
	-- wall still turned INTO it with the escape key held; 0.5 lands near 1x, so steering out of a
	-- drift actually saves it. It is the panic lever, and on a tight road it has to work.
	DriftSteerOutwardMul = 0.5,
	-- Drift turbo timings at full inward drift; a threshold divided by the charge rate IS its time
	-- in seconds -- at 150/s that is tier1 0.6s, tier2 1.33s, tier3 2.8s. Charge is steer-weighted,
	-- so outward steer takes longer. The gaps WIDEN on purpose: the first is a reflex, the second a
	-- committed corner, and the third a sweeper you plan for, so the top tier stays something you go
	-- hunting rather than collect.
	--
	-- RATE RAISED FROM 100 TO FIT THESE ROADS. The same thresholds at 100/s meant 2s and 4.2s, and a
	-- corner long enough to hold a four-second slide does not exist on this circuit -- tier 3 was
	-- unreachable by track geometry rather than by skill, which is not a difficulty, it is a lie.
	DriftChargeRate = 150,
	DriftChargeOutwardScale = 0.4,
	DriftTier1Charge = 90,
	DriftTier2Charge = 200,
	DriftTier3Charge = 420,
	-- Release boosts stack additively with BaseTopSpeed via the boost max-rule. Magnitude
	-- stays below NitroBoost (mag 30) -- the tier reward is in how LONG it runs, since the
	-- boost accel curve means every extra second is ground actually gained.
	DriftReleaseBoost1Magnitude = 10,
	DriftReleaseBoost1Duration = 1.2,
	DriftReleaseBoost2Magnitude = 18,
	DriftReleaseBoost2Duration = 1.9,
	DriftReleaseBoost3Magnitude = 28,
	DriftReleaseBoost3Duration = 2.8,
	-- The release EASES in over this window instead of snapping the cap up: at tier 3 the
	-- instant +28 is a yank that fights the exit line. Only the drift release ramps; nitro
	-- and panels stay a kick.
	DriftReleaseBoostAttack = 0.45,

	-- Throttle curve while a boost is live, replacing ACCEL_LAUNCH_MULT/ACCEL_TOP_MULT.
	-- ~2.8x the normal launch shove so nitro from a standstill is a kick, and it stays
	-- above the normal launch rate all the way to the boosted cap.
	BoostAccelLaunchMult = 4.5,
	BoostAccelTopMult = 1.8,

	CoinTopSpeedBonusPerCoin = 0.015,
	MaxCoins = 10,

	-- Ride height is auto-derived from model geometry (KartConfigs.resolveForModel);
	-- set RestingYOffsetOverride here only to force a value.

	AirYawRateMultiplier = 0.4,
	-- Juice multiplier on the PHYSICAL upward launch (= the real climb-rate = speed*sin(slope),
	-- preserved as the kart leaves the ramp). 1.0 = pure physics (natural arc, speed conserved);
	-- < 1 trims the pop, > 1 exaggerates it. Air time itself is the gravity float (JumpGravityScale),
	-- not this. The old value was tuned against a fake speed*tan(slope) pop that also injected energy.
	RampLaunchVelocityScale = 1.0,
	Mass = 1.0,
	-- No resistance to hostile abilities. Only the special karts raise it (see KartConfigs/Tank).
	Toughness = 0,

	-- Top-end surge: holding top speed digs in and pulls harder instead of sitting
	-- at a soft cap. Kicks in after ~1.2s, the +28 surge builds in ~1.8s.
	SustainBoostEnabled = true,
	SustainBoostHoldTime = 1.2,
	SustainBoostMagnitude = 28,
	SustainBoostSpeedThreshold = 0.99,
	SustainBoostRampUpRate = 15,
	SustainBoostRampDownRate = 25,
}
