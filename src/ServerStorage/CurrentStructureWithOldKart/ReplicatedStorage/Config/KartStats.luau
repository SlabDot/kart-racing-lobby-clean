--@title: kart_stats
--@author: wharkk
--@date: 04/20/26
--[[@description:
	Per kart stat tables. Each key is a kart identifier the selector UI and
	KartService spawn with. If the stat set reuses another kart's visuals,
	set Model to the kart model name; otherwise the key doubles as the
	model name.

	Only list fields that should deviate from Defaults. Everything else
	falls through automatically, so the tables stay small and readable.

	USAGE:
		KartStats.MyNewKart = {
			Model = "TestingKart",
			MaxSpeed = 100,
			Acceleration = 55,
			TurnSpeed = 2.6,
		}

	See Defaults for the full list of available fields.
]]

local KartStats = {}

KartStats.Default = {
	Model = "TestingKart",
	MaxSpeed = 85,
	Acceleration = 48,
	BrakeForce = 45,
	ReverseAcceleration = 25,
	ReverseMaxSpeed = 30,
	TurnSpeed = 1.6,
	LowSpeedTurnBias = 0.45,
	DriftSlide = 0.55,
	BodyDensity = 1.2,
	BodyFriction = 0.35,
}

KartStats.Speedy = {
	Model = "TestingKart",
	MaxSpeed = 125,
	Acceleration = 68,
	BrakeForce = 35,
	ReverseAcceleration = 22,
	ReverseMaxSpeed = 35,
	TurnSpeed = 1.5,
	LowSpeedTurnBias = 0.3,
	DriftSlide = 0.8,
	BodyDensity = 0.8,
	BodyFriction = 0.22,
	SteerResponse = 3.5,
}

KartStats.Heavy = {
	Model = "TestingKart",
	MaxSpeed = 60,
	Acceleration = 30,
	BrakeForce = 60,
	ReverseAcceleration = 35,
	ReverseMaxSpeed = 22,
	TurnSpeed = 1.3,
	LowSpeedTurnBias = 0.55,
	DriftSlide = 0.25,
	BodyDensity = 2.6,
	BodyFriction = 0.55,
}

KartStats.GoKart = {
	MaxSpeed = 95,
	Acceleration = 60,
	BrakeForce = 50,
	ReverseAcceleration = 28,
	ReverseMaxSpeed = 32,
	TurnSpeed = 1.9,
	LowSpeedTurnBias = 0.7,
	DriftSlide = 0.35,
	BodyDensity = 0.7,
	BodyFriction = 0.5,
}

return table.freeze(KartStats)
