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
	-- Sliding is now SLOWER than driving straight, which is what a drift should cost: only the
	-- charged tiers pay (+2/+4/+6/+8), so the slide buys the corner and the release buys the straight.
	--
	-- HELD DELIBERATELY UNDER THE RELEASE BOOSTS (16/28/40/55). When the slide carries more cap than
	-- the release pays, letting go LOWERS your ceiling and the charge bar is paying you to keep
	-- sliding, which inverts the mechanic. Re-check this whenever either ladder moves.
	DriftTopSpeedBonus = 0,
	DriftTopSpeedBonusPerTier = 2,
	-- 1.0: a drift no longer out-accelerates a straight line either.
	DriftAccelMult = 1.0,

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
	-- in seconds -- at 150/s that is tier1 0.87s, tier2 1.33s, tier3 2.8s, tier4 4.67s. Charge is steer-weighted,
	-- so outward steer takes longer. The gaps WIDEN on purpose: the first is a reflex, the second a
	-- committed corner, and the third a sweeper you plan for, so the top tier stays something you go
	-- hunting rather than collect.
	--
	-- RATE RAISED FROM 100 TO FIT THESE ROADS. The same thresholds at 100/s meant 2s and 4.2s, and a
	-- corner long enough to hold a four-second slide does not exist on this circuit -- tier 3 was
	-- unreachable by track geometry rather than by skill, which is not a difficulty, it is a lie.
	DriftChargeRate = 150,
	DriftChargeOutwardScale = 0.4,
	-- 130, not 90: 90 was 0.6s of sliding for a 1s boost, which is a positive duty cycle -- the kart
	-- could stay boosted forever on flicks alone. A tier still has to cost about what it pays.
	DriftTier1Charge = 130,
	DriftTier2Charge = 200,
	DriftTier3Charge = 420,
	DriftTier4Charge = 700,
	-- A drift release raises the CAP; the shove is only partial (DriftReleaseAccelBlend). Nitro and
	-- panels swap in the full boost throttle curve, a release blends part of it, and only while the
	-- gas is held -- so a chained drifter is never carried off the throttle, but the ceiling it just
	-- bought is one the kart can actually reach before the timer runs out.
	--
	-- Read these as "+N studs/s of top speed", because that is exactly what they are. The step widens
	-- with the tier (+16/+28/+40/+55) rather than climbing evenly: an even ladder made tier 4 barely
	-- worth the extra 280 charge it costs, and the top tier has to be the one worth chasing.
	--
	-- DURATION IS NOT THE REWARD -- MAGNITUDE IS. Long durations turned the boost into a plateau you
	-- lived on rather than an event you felt: at 150 charge/s a tier-1 costs 0.9s of sliding and paid
	-- 2s of boost, so drift-tap-drift-tap kept the timer topped up forever and the kart just sat at a
	-- higher constant speed. Read each pair as a DUTY CYCLE against DriftChargeRate -- the seconds of
	-- sliding a tier costs must stay in the neighbourhood of the seconds of boost it pays, or the
	-- mechanic is a toggle. DriftBoostMaxHold below is the hard stop behind this.
	-- A SPIKE, NOT A PLATEAU. Every duration is now SHORTER than the sliding the tier costs to charge
	-- (at 150/s: 0.9s buys 0.7s, 4.7s buys 1.8s), which is what makes a permanent boost arithmetically
	-- impossible rather than merely discouraged -- the old ladder paid more seconds than it charged,
	-- so drift-tap-drift-tap kept the timer alive forever and the boost read as a speed setting.
	-- The reward moved entirely into MAGNITUDE: a tier-4 release is a genuine slam, it is just over
	-- quickly, and the peak it touches is the peak the whole stack was reaching before.
	DriftReleaseBoost1Magnitude = 16,
	DriftReleaseBoost1Duration = 0.7,
	DriftReleaseBoost2Magnitude = 28,
	DriftReleaseBoost2Duration = 1.0,
	DriftReleaseBoost3Magnitude = 40,
	DriftReleaseBoost3Duration = 1.4,
	DriftReleaseBoost4Magnitude = 55,
	DriftReleaseBoost4Duration = 1.8,
	-- The release EASES in over this window instead of snapping the cap up. Only the drift release
	-- ramps; nitro and panels stay a kick.
	--
	-- 0.25: the durations above are short on purpose, and an ease long enough to matter against a 1s
	-- tier-1 eats the whole boost -- you never feel it arrive, which is the "it doesn't short boost
	-- any more" complaint. Short enough to still round off the yank on the exit line, no longer.
	DriftReleaseBoostAttack = 0.15,
	-- How much of the boost throttle curve a CAP-ONLY release borrows, 0..1 (nitro and panels are
	-- always 1). Applied only with the gas held, so the "a ceiling must not drive the kart by itself"
	-- rule survives: off the throttle a release still coasts exactly like no boost at all.
	--
	-- 0 was the whole complaint. Near the cap the normal curve is ACCEL_TOP_MULT (0.3 -> ~7 studs/s^2),
	-- so a tier-3 release needed longer than its own timer to be worth its number. At 0.65 the climb
	-- is ~4x that and finishes in the first second, so the rest of the duration is spent AT the cap,
	-- which is where a boost actually earns distance.
	DriftReleaseAccelBlend = 0.85,

	-- CHAIN. Corner after corner is the skill the whole mechanic exists to reward, and tier magnitude
	-- alone does not pay it: releasing a second tier-2 on top of a live tier-2 only refreshed the
	-- timer (the boost max-rule), so the fourth good corner was worth exactly the first. Each release
	-- landing inside DriftChainWindow of the last adds a flat bonus to the tier's magnitude.
	--
	-- The window is generous enough to cross a straight but not a whole sector, so a chain is a run of
	-- corners rather than "drifted at some point this lap". It is frozen while a slide is armed, so
	-- this is purely the gap between corners.
	-- SIZED AGAINST Catchup, NOT AGAINST NITRO. The catchup band is GAP-scaled (deadzone 0.01 laps,
	-- full strength at 0.20), so in a bunched pack it is nearly off -- a chaser 0.05 laps back gets
	-- about +9. A chain worth +24 therefore beat the entire rubber-band assist for anyone who was not
	-- already half a straight down, which inverts what each system is for: the band is what being
	-- behind pays, and the chain has to stay under it or the leader's own corners outrun the only
	-- mechanism that was supposed to reel them in. 3 links x 4 = +12 sits just under a modest gap's
	-- assist, and the TIER magnitude (up to +38) stays where the real skill reward lives.
	DriftChainWindow = 4.0,
	DriftChainBonusPerLink = 5,
	-- A LINK MUST BE A CORNER, NOT A TAP. Tier 1 is 0.9s of sliding, so at any lower bar a player
	-- flicking the drift key down a straight built the full chain bonus without ever taking a corner
	-- -- the chain paid for input spam instead of for a line.
	DriftChainMinTier = 2,
	DriftChainMaxLinks = 3,
	-- HARD CEILING on ONE unbroken run of drift boost, in seconds. The duty cycle above is the tuning
	-- answer to "the timer resets faster than it runs down"; this is the guarantee, because a duty
	-- cycle is only ever a ratio and a player who out-drives it still ends up living on a plateau.
	-- Releases keep raising the MAGNITUDE while a boost is live -- a chain still climbs -- but they
	-- can no longer push the timer past this, so the boost always ends and is always felt ending.
	-- Counted only while a cap-only (drift) boost is actually live, and reset the moment one lapses,
	-- so this never touches nitro or panels and never limits a driver who is not already chaining.
	DriftBoostMaxHold = 5.0,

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
