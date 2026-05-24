--!strict
--@title: Types
--@author: wharkk
--@date: 04/30/26
--[[@description:
	Shared kart types. No runtime behavior.

	Input is what the driver client sends each tick. KartState is the
	authoritative per-kart state mutated by the integrator. Snapshot
	is what the server ships to clients at 60 Hz.

	Drift is a Rocket-League-style powerslide: a continuous boolean.
	When drift is true, yaw integrates at an amplified rate (set by
	stats.DriftYawMultiplier) while velDirAngle stays put. The slip
	angle (yaw - velDirAngle) emerges naturally from the rate gap and
	is bounded by stats.DriftMaxSlipAngle. Kart impacts cancel drift for
	the bounce-stun window so the collision impulse can settle. When drift is false,
	velDirAngle exponentially eases toward yaw with tau
	stats.DriftReleaseTau so motion direction realigns with facing
	as grip returns. No hop, no charge tier, no boost reward.

	velDirAngle is the angle of the kart's actual motion direction in
	world space, same convention as yaw. Outside drift, velDirAngle
	eases toward yaw with tau stats.DriftReleaseTau; inside drift,
	it lags. Position integration uses velDirAngle for the motion
	direction; yaw is for facing only.

	Air physics fields:
		airHorizontalVel  -- nil while grounded; on takeoff captures
		                     forward * velocity at that moment.
		                     Position update in air uses this directly,
		                     decoupled from yaw, so yaw rotation
		                     doesn't rotate the trajectory.
		justLeftGround    -- transient flag, set by integrator when
		                     prev grounded & not now. Consumed by the
		                     air branch to compute ramp launch.
		lastGroundNormal  -- updated each grounded tick from surface
		                     normal. Used at takeoff to compute ramp
		                     launch velocity.

	WallHit carries distance (studs traveled in motionVec direction
	before contact) so the caller can split the move into pre-hit
	translation + slide remainder. planeNormal is the surface normal
	at the contact point.

	World plumbs a shared RaycastParams (used by SurfaceQuery and
	Wallcast.sweep) and an OverlapParams (used by Wallcast.overlap
	for rotation-clip detection). Both filter the kart model and the
	driver character.
]]

export type Input = {
	tick: number,
	steer: number,
	throttle: boolean,
	brake: boolean,
	drift: boolean,
}

export type KartState = {
	position: Vector3,
	yaw: number,
	velDirAngle: number,
	velocity: number,
	onGround: boolean,
	drift: boolean,
	boostTimer: number,
	boostMagnitude: number,
	coins: number,
	surfaceName: string?,
	lastBoostSurface: Instance?,
	wallHitFlag: boolean,
	pendingImpulse: Vector3,
	pendingSeparation: Vector3,
	collidedThisTick: boolean,
	verticalVel: number,
	airHorizontalVel: Vector3?,
	justLeftGround: boolean,
	lastGroundNormal: Vector3,
	groundYBias: number,
	bounceStunTicksRemaining: number,
	sustainTimer: number,
	sustainBonus: number,
}

export type KartContactInfo = {
	position: Vector3,
	yaw: number,
	velocity: Vector3,
	mass: number,
	grounded: boolean,
	halfLength: number,
	halfWidth: number,
	centerLocal: Vector3,
}

export type Snapshot = {
	tick: number,
	kartId: string,
	position: Vector3,
	yaw: number,
	velDirAngle: number,
	velocity: number,
	drift: boolean,
	boostRemaining: number,
	coins: number,
	surfaceName: string?,
	onGround: boolean,
	verticalVel: number,
	airHorizontalVel: Vector3?,
	steer: number,
	lastGroundNormal: Vector3,
	appliedClientTick: number,
	stalled: boolean,
	stallCount: number,
	clientLagOffset: number,
	collidedThisTick: boolean,
	sustainTimer: number,
	sustainBonus: number,
}

export type SnapshotBatch = {
	serverTick: number,
	snapshots: { [string]: Snapshot },
}

export type SurfaceInfo = {
	onGround: boolean,
	groundY: number?,
	groundNormal: Vector3?,
	instance: Instance?,
	isOffRoad: boolean,
	speedMult: number,
	accelMult: number,
	surfaceName: string?,
	boostHit: boolean,
	boostPower: number,
	boostDuration: number,
}

export type WallHit = {
	hit: boolean,
	distance: number,
	planeNormal: Vector3,
	instance: BasePart?,
}

export type World = {
	rcParams: RaycastParams,
	overlapParams: OverlapParams,
	isClient: boolean,
	getKartContact: ((probe: BasePart) -> KartContactInfo?)?,
	preTickContacts: { BasePart }?,
}

return {}
