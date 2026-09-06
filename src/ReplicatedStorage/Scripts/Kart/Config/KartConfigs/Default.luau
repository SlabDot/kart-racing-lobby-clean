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

	-- Back to 138 from 155. The raise existed only to buy back pace lost when boosts became short
	-- spikes; sustained chaining now supplies that pace directly, and stacking both put a chaining
	-- driver far past where the roster was ever cornered. Anti-cheat scales off this
	-- (KartRegistry.plausibleTopSpeed = base x 2), so the guards follow whichever way it moves.
	BaseTopSpeed = 138,
	-- NOTE: BaseAccel is the MID reference for the throttle curve (Integrator
	-- ACCEL_LAUNCH_MULT/ACCEL_TOP_MULT): effective accel is ~2.4x off the line and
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
	-- Drifting is the FAST line: +6 at tier 1 rising to +12 at tier 4, on top of a sustain bonus the
	-- slide does not bleed off. Zeroing this made a slide strictly slower than holding the throttle,
	-- which reads as "the game got slower and braindead" on any map without many corners -- there was
	-- no longer a fast line to find, only a throttle to hold.
	--
	-- HELD DELIBERATELY UNDER THE RELEASE BOOSTS (16/28/40/55). When the slide carries more cap than
	-- the release pays, letting go LOWERS your ceiling and the charge bar is paying you to keep
	-- sliding, which inverts the mechanic. Re-check this whenever either ladder moves.
	DriftTopSpeedBonus = 4,
	DriftTopSpeedBonusPerTier = 2,
	-- > 1 so the kart pulls to the raised cap INSIDE the corner, not after it.
	DriftAccelMult = 1.15,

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
	DriftTier1Charge = 90,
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
	-- SUSTAINED CHAINING IS THE POINT, NOT A BUG. The low tiers pay MORE seconds than they cost to
	-- charge (at 150/s a tier-1 is 0.6s of sliding for 1.5s of boost), so a driver who keeps finding
	-- corners keeps the timer alive and stays boosted. That was originally an accident and was removed
	-- for it; it went back in on purpose, because holding a chain together is the most fun thing in the
	-- game and the thing players ask for by name. It is a SKILL FLOOR, not free speed -- drop a link and
	-- the whole ladder resets to tier 1.
	--
	-- The three dials that decide whether it stays sustainable, if it ever needs reining in: these
	-- durations against DriftChargeRate, DriftChainMinTier, and DriftBoostMaxHold.
	DriftReleaseBoost1Magnitude = 16,
	DriftReleaseBoost1Duration = 1.5,
	DriftReleaseBoost2Magnitude = 28,
	DriftReleaseBoost2Duration = 2.0,
	DriftReleaseBoost3Magnitude = 40,
	DriftReleaseBoost3Duration = 2.8,
	DriftReleaseBoost4Magnitude = 55,
	DriftReleaseBoost4Duration = 3.5,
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
	-- 1 = every clean release links, including a tier-1 flick. Set to 2 to require a real charged corner
	-- if chaining ever needs to cost more than key-tapping down a straight.
	DriftChainMinTier = 1,
	DriftChainMaxLinks = 3,
	-- HARD CEILING on ONE unbroken run of drift boost, in seconds. 999 = OFF, deliberately: a chain is
	-- meant to run as long as the driver can keep it. The machinery stays wired up because this is the
	-- one dial that bounds sustained chaining without touching how any single release feels -- if the
	-- top of the field ever ends up permanently boosted on a straight, set it to 5 and nothing else
	-- about the mechanic changes. Counted only while a drift boost is live, reset when one lapses, so
	-- it never touches nitro or panels.
	DriftBoostMaxHold = 999,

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
