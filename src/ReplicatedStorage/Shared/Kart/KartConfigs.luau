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
	BaseTopSpeed = 80,
	BaseAccel = 25,
	BrakeAccel = 60,
	-- RollingFriction is the stud/s² deceleration when no input is held on
	-- flat ground. 8 was very low (~10 s to coast from 80 to 0). 20 = ~4 s
	-- coast, kart still has momentum but stops without continuous input.
	RollingFriction = 20,
	ReverseTopSpeed = 30,
	ReverseAccel = 18,
	OverspeedDecay = 50,

	-- Yaw-rate tuning calibrated against MK8DX reference values:
	-- Drive_DirRotH ranges 0.0065-0.014 per frame at 60 fps, which works
	-- out to ~22-50 deg/s peak turn rate. Our LowSpeedYawRate (rad/s) of
	-- 1.3 = ~75 deg/s peaks well above MK but the speed-gate (RampSpeed)
	-- keeps it from snapping in immediately as the kart picks up speed.
	-- Tapers to ~37 deg/s at top speed, matching MK mid-handling.
	LowSpeedYawRate = 1.3,
	HighSpeedYawRate = 0.65,
	-- Higher ramp speed = more gradual onramp. At 18 the kart doesn't get
	-- full yaw authority until it's moving briskly, killing the spin-out-
	-- at-standstill feel.
	YawRateRampSpeed = 18,
	SteerCurveExp = 1.0,

	DriftMinSpeed = 10,
	DriftYawMultiplier = 2.0,
	DriftMaxSlipAngle = math.rad(60),
	-- Time constant for velDirAngle easing back to yaw. Controls both
	-- drift-release feel AND post-wall-slide recovery (= how fast motion
	-- direction returns to following the player's facing after the kart
	-- slides on a wall). 0.1 = ~15%/tick = recovers in ~0.3 s.
	DriftReleaseTau = 0.1,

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
	HighSpeedYawRate = 0.55,
	YawRateRampSpeed = 18,
	SteerCurveExp = 1.0,

	DriftMinSpeed = 14,
	DriftYawMultiplier = 1.7,
	DriftMaxSlipAngle = math.rad(50),
	DriftReleaseTau = 0.25,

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