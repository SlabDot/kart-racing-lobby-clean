--@title: defaults
--@author: wharkk
--@date: 04/20/26
--[[@description:
	Base stats every kart inherits. KartStats entries are merged on top at
	spawn time, so these are the fallback values when a kart omits a field.

	Fields:
		Model: name of the kart model in KartModels (defaults to the stats key)
		MaxSpeed: top forward speed in studs/s
		Acceleration: studs/s^2 added at full throttle
		BrakeForce: studs/s^2 removed when throttle direction opposes current motion (decelerating from forward, or decelerating from reverse). Lower = slower brake, more Mario Kart drift-into-stop feel
		ReverseAcceleration: studs/s^2 added when ramping up backwards (negative throttle, kart already at or below 0). Falls back to BrakeForce if omitted. Set lower than BrakeForce for a gentle reverse build-up
		ReverseMaxSpeed: cap on reverse speed
		CoastDecel: studs/s^2 bled off when the driver releases throttle
		SustainBonusTime: seconds the driver must hold positive throttle at MaxSpeed before the bonus kicks in
		SustainBonusSpeed: studs/s added on top of MaxSpeed once the bonus is earned (cleared as soon as the driver lets off the throttle or actually slows below MaxSpeed)
		TurnSpeed: yaw rate in rad/s at full steer and top speed
		LowSpeedTurnBias: 0..1, how much turn authority survives at crawl speed
		DriftSteerThreshold: |steer| above this engages drift state
		DriftSpeedThreshold: fraction of MaxSpeed needed for drift
		DriftSlipThreshold: fraction of MaxSpeed of sideways velocity that also engages drift
		DriftSlide: 0..1, how much sideways velocity the kart retains while drifting (0 = planted, 1 = free slide)
		MaxSteerAngle: visual front wheel pivot in degrees at full steer (body yaw is driven separately)
		SteerResponse: how fast the steer value eases toward the driver's input (units/second, higher is snappier)
		GroundRayLength: how far below the Body to raycast for ground contact
		BodyDensity: mass per stud^3 on the Body collider
		BodyFriction: 0..1, traction between Body and ground
		BodyElasticity: 0..1, bounce
		WallBounce: 0..1, how much of the "into wall" velocity is reflected back when the kart collides with a non-kart part (0 = just stop dead, 1 = full reflect, Mario Kart feel is ~0.3). Tangential velocity along the wall is preserved so glancing hits skim rather than bounce
		CameraDistance: follow camera distance behind the kart (studs)
		CameraHeight: follow camera height above the kart (studs)
		CameraTilt: roll applied on steer at top speed (radians)
		CameraLerpAlpha: camera smoothing factor per frame (higher is snappier)
]]

return {
	MaxSpeed = 60,
	Acceleration = 35,
	BrakeForce = 35,
	ReverseAcceleration = 22,
	ReverseMaxSpeed = 25,
	CoastDecel = 10,
	SustainBonusTime = 2.5,
	SustainBonusSpeed = 10,
	TurnSpeed = 1.4,
	LowSpeedTurnBias = 0.4,
	DriftSteerThreshold = 0.6,
	DriftSpeedThreshold = 0.3,
	DriftSlipThreshold = 0.15,
	DriftSlide = 0.55,
	MaxSteerAngle = 30,
	SteerResponse = 2.5,
	GroundRayLength = 3.5,
	BodyDensity = 1.2,
	BodyFriction = 0.35,
	BodyElasticity = 0,
	WallBounce = 1.0,
	CameraDistance = 20,
	CameraHeight = 12,
	CameraTilt = 0.08,
	CameraLerpAlpha = 0.12,
}
