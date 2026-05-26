--!strict
--@title: KartConfigs
--@author: wharkk
--@date: 05/17/26
--[[@description:
	Single source of truth for per-kart gameplay tunables. PerKart
	holds only the gameplay-relevant fields. Tuning.World and
	Tuning.Net hold the world physics and netcode constants that
	must be identical across every kart.

	resolveForModel(kartId, model) returns a frozen merged table of
	PerKart with the World and Net fields folded in PLUS the kart's
	visual-envelope half-extents and OBB center, resolved at
	spawn-time from Model:GetBoundingBox. Errors loudly when kartId
	is unknown or the model has no PrimaryPart.

	Half-extents and KartCenter describe the kart's full visual OBB:
	KartHalfLength / KartHalfHeight / KartHalfWidth are the OBB
	half-sizes; KartCenter is the offset from rootPart origin to
	OBB center, in rootPart-local space. Sweep boxes, stuck-check
	probes, and kart-kart contact projection all key off these
	values to test against the kart's actual visual envelope.

	The overlap _probe_ has its own shape (an upper band above the
	Body part) and is computed directly in KartService.spawnKart
	from the kart model's bounding box and the Body's Y size. It
	is intentionally NOT a Stats field, so per-kart probe geometry
	stays a property of the spawned instance, not the config.

	Speeds in studs/second, times in seconds, angles in radians.
]]

local Tuning = require(script.Parent.Tuning)

export type PerKart = {
	BaseTopSpeed: number,
	BaseAccel: number,
	BrakeAccel: number,
	RollingFriction: number,
	ReverseTopSpeed: number,
	ReverseAccel: number,
	OverspeedDecay: number,

	LowSpeedYawRate: number,
	HighSpeedYawRate: number,
	YawRateRampSpeed: number,
	SteerCurveExp: number,

	DriftMinSpeed: number,
	DriftYawMultiplier: number,
	DriftMaxSlipAngle: number,
	DriftReleaseTau: number,

	-- Mario-Kart drift mechanics.
	-- Vertical velocity injected on rising edge of input.drift when
	-- grounded + steered + moving. > GroundContactEpsilon so the kart
	-- visibly leaves the ground.
	DriftHopSpeed: number,
	-- Steer-blend multipliers applied to the drift yawRate magnitude.
	-- Inward = steer aligned with driftDir (tightens the arc), Neutral
	-- = no steer input (natural drift arc, kart still turns), Outward
	-- = steer opposed to driftDir (straightens / cancels arc).
	DriftSteerInwardMul: number,
	DriftSteerNeutralMul: number,
	DriftSteerOutwardMul: number,
	-- Charge accumulation rate (units/sec) when steered inward and
	-- moving above DriftMinSpeed. Neutral steer earns the same rate;
	-- outward steer earns DriftChargeOutwardScale * rate (lower, since
	-- straightening the kart shouldn't farm tiers).
	DriftChargeRate: number,
	DriftChargeOutwardScale: number,
	-- Charge thresholds for tiers 1/2/3. Crossing them latches the
	-- tier; releasing drift fires the corresponding boost.
	DriftTier1Charge: number,
	DriftTier2Charge: number,
	DriftTier3Charge: number,
	-- Release boost magnitudes (studs/sec added to BaseTopSpeed via
	-- the existing boost max-rule) and durations (seconds) per tier.
	-- Index 1/2/3 = tier 1/2/3.
	DriftReleaseBoost1Magnitude: number,
	DriftReleaseBoost1Duration: number,
	DriftReleaseBoost2Magnitude: number,
	DriftReleaseBoost2Duration: number,
	DriftReleaseBoost3Magnitude: number,
	DriftReleaseBoost3Duration: number,

	CoinTopSpeedBonusPerCoin: number,
	MaxCoins: number,

	RestingYOffset: number,

	AirYawRateMultiplier: number,
	RampLaunchVelocityScale: number,
	Mass: number,

	-- Sustain-boost: once the kart has been at or above
	-- SustainBoostSpeedThreshold * naturalTopSpeed for SustainBoostHoldTime
	-- seconds while throttling, not braking, not drifting, and not
	-- bounce-stunned, sustainBonus ramps up at SustainBoostRampUpRate
	-- toward SustainBoostMagnitude and is added to BaseTopSpeed like
	-- a panel boost. The reference top speed used for the gate excludes
	-- sustain and panel boost bonuses, so panel activation does not reset
	-- sustain progress. When the gate breaks (let off throttle, brake,
	-- drift, drop below threshold, bounce-stun) the timer resets and
	-- sustainBonus ramps back down at SustainBoostRampDownRate (which
	-- should be set larger than the ramp-up so falloff is faster than
	-- buildup). In air the block is skipped so brief hops freeze progress
	-- rather than reset it.
	SustainBoostEnabled: boolean,
	SustainBoostHoldTime: number,
	SustainBoostMagnitude: number,
	SustainBoostSpeedThreshold: number,
	SustainBoostRampUpRate: number,
	SustainBoostRampDownRate: number,
}

export type Extents = {
	KartHalfLength: number,
	KartHalfHeight: number,
	KartHalfWidth: number,
	KartCenter: Vector3,
}

export type Stats = PerKart & Tuning.World & Tuning.Net & Extents

local Default: PerKart = {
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
	-- max-rule. T1 ~ short pop, T2 ~ real boost, T3 ~ panel-equivalent.
	DriftReleaseBoost1Magnitude = 12,
	DriftReleaseBoost1Duration = 0.55,
	DriftReleaseBoost2Magnitude = 22,
	DriftReleaseBoost2Duration = 1.1,
	DriftReleaseBoost3Magnitude = 34,
	DriftReleaseBoost3Duration = 1.7,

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

local Heavy: PerKart = {
	BaseTopSpeed = 92,
	BaseAccel = 18,
	BrakeAccel = 65,
	RollingFriction = 6,
	ReverseTopSpeed = 28,
	ReverseAccel = 15,
	OverspeedDecay = 50,

	-- Scaled from Default (~0.81x), so Heavy turns ~20% lazier.
	LowSpeedYawRate = 1.05,
	-- Matched proportionally to Default's bump (0.65 -> 1.0): Heavy
	-- 0.55 -> 0.85 keeps the relative gap and gives high-speed corners
	-- real authority.
	HighSpeedYawRate = 0.85,
	YawRateRampSpeed = 18,
	SteerCurveExp = 0.7,

	DriftMinSpeed = 9,
	DriftYawMultiplier = 1.4,
	DriftMaxSlipAngle = math.rad(50),
	DriftReleaseTau = 0.25,

	-- Heavier kart: same low hop, lazier charge (longer hold to tier),
	-- bigger boost reward on release so the payoff justifies the longer
	-- commit. Steer blends match Default but slightly lazier.
	DriftHopSpeed = 12,
	DriftSteerInwardMul = 1.0,
	DriftSteerNeutralMul = 0.7,
	DriftSteerOutwardMul = 0.25,
	DriftChargeRate = 105,
	DriftChargeOutwardScale = 0.35,
	DriftTier1Charge = 100,
	DriftTier2Charge = 220,
	DriftTier3Charge = 360,
	DriftReleaseBoost1Magnitude = 14,
	DriftReleaseBoost1Duration = 0.65,
	DriftReleaseBoost2Magnitude = 26,
	DriftReleaseBoost2Duration = 1.25,
	DriftReleaseBoost3Magnitude = 40,
	DriftReleaseBoost3Duration = 1.9,

	CoinTopSpeedBonusPerCoin = 0.012,
	MaxCoins = 10,

	RestingYOffset = 2.54,

	AirYawRateMultiplier = 0.35,
	RampLaunchVelocityScale = 0.45,
	Mass = 1.5, 

	SustainBoostEnabled = true,
	SustainBoostHoldTime = 3.0,
	SustainBoostMagnitude = 18,
	SustainBoostSpeedThreshold = 0.99,
	SustainBoostRampUpRate = 7,
	SustainBoostRampDownRate = 50,
}

local PerKartConfigs: { [string]: PerKart } = {
	Default = Default,
	Heavy = Heavy,
}

local KartConfigs = {}

function KartConfigs.exists(kartId: string): boolean
	return PerKartConfigs[kartId] ~= nil
end

function KartConfigs.allKartIds(): { string }
	local ids: { string } = {}
	for id in PerKartConfigs do
		table.insert(ids, id)
	end
	table.sort(ids)
	return ids
end

function KartConfigs.massOf(kartId: string): number
	local p = PerKartConfigs[kartId]
	return if p then p.Mass else 1.0
end

function KartConfigs.resolveForModel(kartId: string, model: Model): Stats
	local perKart = PerKartConfigs[kartId]
	if not perKart then
		error(string.format("[KartConfigs] unknown kartId %q", kartId), 2)
	end
	local primary = model.PrimaryPart or (model:FindFirstChild("Body") :: BasePart?)
	if not primary then
		error(string.format("[KartConfigs] kart model %q has no PrimaryPart or Body part", kartId), 2)
	end
	local bbCFrame, bbSize = model:GetBoundingBox()
	local centerLocal = primary.CFrame:ToObjectSpace(bbCFrame).Position
	local out: { [string]: any } = {}
	for k, v in perKart :: any do out[k] = v end
	for k, v in Tuning.World :: any do out[k] = v end
	for k, v in Tuning.Net :: any do out[k] = v end
	out.KartHalfLength = bbSize.X / 2
	out.KartHalfHeight = bbSize.Y / 2
	out.KartHalfWidth = bbSize.Z / 2
	out.KartCenter = centerLocal
	return table.freeze(out) :: any
end

return KartConfigs