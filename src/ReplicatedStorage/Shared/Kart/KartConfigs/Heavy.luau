--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: KartConfigs/Heavy
--[[@description:
	Heavy kart descriptor + per-kart stats. Slower top-end, lazier
	steering, fatter drift payoff. Pure data — no functions.
]]

return {
	Id = "Heavy",
	Name = "Heavy",
	Description = "Higher mass and bigger drift payoffs. Lazier steering.",
	Icon = "🚚",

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
