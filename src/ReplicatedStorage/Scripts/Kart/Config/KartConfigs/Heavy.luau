--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartConfigs/Heavy
--[[@description: Heavy kart: slower top-end, lazier steering, fatter drift payoff. Pure data. ]]

return {
	Id = "Heavy",
	Name = "Heavy",
	Description = "Higher mass and bigger drift payoffs. Lazier steering.",
	Icon = "🚚",
	Rarity = "Common",

	BaseTopSpeed = 92,
	BaseAccel = 18,
	BrakeAccel = 65,
	RollingFriction = 6,
	ReverseTopSpeed = 44,
	ReverseAccel = 30,
	OverspeedDecay = 50,

	-- Scaled from Default (~0.81x), so Heavy turns ~20% lazier.
	LowSpeedYawRate = 1.35,
	HighSpeedYawRate = 1.0,
	YawRateRampSpeed = 15,
	SteerCurveExp = 0.7,

	DriftMinSpeed = 9,
	DriftYawMultiplier = 1.4,
	DriftMaxSlipAngle = math.rad(56),
	DriftReleaseTau = 0.16,
	-- Fatter in-slide payoff than Default, in keeping with the preset's bigger drift rewards.
	DriftTopSpeedBonus = 14,
	DriftTopSpeedBonusPerTier = 5,
	DriftAccelMult = 1.3,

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
	DriftReleaseBoost1Duration = 1.6,
	DriftReleaseBoost2Magnitude = 26,
	DriftReleaseBoost2Duration = 2.3,
	DriftReleaseBoost3Magnitude = 40,
	DriftReleaseBoost3Duration = 3.2,

	-- Same boost punch as Default in curve terms; the lower BaseAccel keeps Heavy's
	-- shove proportionally heavier off the line.
	BoostAccelLaunchMult = 4.5,
	BoostAccelTopMult = 1.8,

	CoinTopSpeedBonusPerCoin = 0.012,
	MaxCoins = 10,

	-- Ride height is auto-derived from model geometry; set RestingYOffsetOverride to force.

	AirYawRateMultiplier = 0.35,
	RampLaunchVelocityScale = 0.75,
	Mass = 1.5,

	SustainBoostEnabled = true,
	SustainBoostHoldTime = 3.0,
	SustainBoostMagnitude = 18,
	SustainBoostSpeedThreshold = 0.99,
	SustainBoostRampUpRate = 7,
	SustainBoostRampDownRate = 50,
}
