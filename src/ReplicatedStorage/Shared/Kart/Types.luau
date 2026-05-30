--!strict
--@title: Types
--@author: wharkk
--@date: 04/30/26
--[[@description:
	Shared kart types. No runtime behavior.

	Input is what the driver client sends each tick. KartState is the
	authoritative per-kart state mutated by the integrator. Snapshot
	is what the server ships to clients at 60 Hz.

	Drift is a Mario-Kart-style powerslide. The driver TAPS the drift
	key to hop while holding a steer direction; the hop locks the
	drift direction in state.driftDir (+1 right / -1 left). While
	drift is held and driftDir != 0 and the kart is grounded above
	DriftMinSpeed, state.drift = true and yaw integrates at an
	amplified rate (rate sign is driftDir, not input.steer). The
	player's live steer modulates rate magnitude:
	  - steer aligned with driftDir -> tight arc
	  - neutral                     -> natural arc (auto-turn)
	  - steer opposed to driftDir   -> straightens / cancels arc
	velDirAngle stays put while drift is true; slip = yaw - velDirAngle
	is bounded by stats.DriftMaxSlipAngle.

	While drifting, state.driftCharge accumulates each tick weighted
	by steer alignment and the kart's speed. Crossing the per-tier
	thresholds (DriftTier1Charge, DriftTier2Charge, DriftTier3Charge)
	bumps state.driftTier (0..3). When drift is released or canceled
	with driftTier > 0, the integrator applies a release boost via
	the existing boostMagnitude / boostTimer max-rule, sized by
	stats.DriftReleaseBoostMagnitude[tier] and
	stats.DriftReleaseBoostDuration[tier].

	Kart impacts cancel drift (driftDir, charge, tier all reset, no
	boost) for the bounce-stun window. When drift is false, velDirAngle
	exponentially eases toward yaw with tau stats.DriftReleaseTau so
	motion direction realigns with facing as grip returns.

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
	-- Mario-Kart drift state. driftDir is the locked steer direction
	-- (+1 right / -1 left / 0 not armed); set on rising edge of
	-- input.drift while grounded + steered, cleared on release / stun.
	-- driftCharge accumulates while drift is true, weighted by steer
	-- alignment; driftTier (0..3) reflects which charge threshold has
	-- been crossed. On falling edge of input.drift with driftTier > 0,
	-- a release boost is fired via the boost system (max-rule).
	driftDir: number,
	driftCharge: number,
	driftTier: number,
	-- Last tick's input.drift, captured to detect rising/falling edge.
	prevDriftInput: boolean,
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
	-- Consecutive grounded ticks the kart has been on a ramp-tilted normal.
	-- Ramp launch on takeoff requires this to be >= a small N so a single-
	-- tick normal blip from a part-to-part seam can't fake a launch.
	rampTickCount: number,
	-- Last grounded surface instance. Used by the air-branch ramp launch
	-- to check whether that surface was a Ramp-tagged part -- only those
	-- launch the kart.
	lastGroundInstance: Instance?,
	bounceStunTicksRemaining: number,
	sustainTimer: number,
	sustainBonus: number,
	-- Runtime size multiplier driven by abilities (e.g. Mini Mode). When
	-- present, the integrator multiplies the kart's hitbox half-extents
	-- AND its RestingYOffset by this value, so the simulated kart matches
	-- the visually-scaled model. nil = full size. The Until timestamp is
	-- the os.clock() value at which the integrator auto-clears both
	-- fields and the kart returns to full size.
	hitboxScale: number?,
	hitboxScaleUntil: number?,
	-- Runtime gravity multiplier driven by abilities (e.g. BalloonBoost).
	-- When present, the integrator multiplies stats.Gravity by this value
	-- in the airborne branch so floats hang longer / falls feel lighter.
	-- nil = normal gravity. Until is the os.clock() at which both fields
	-- auto-clear, matching the hitboxScale pattern above.
	gravityScale: number?,
	gravityScaleUntil: number?,
	-- Runtime air-control multiplier driven by abilities (e.g.
	-- BalloonBoost). When present, the airborne branch lets throttle
	-- apply forward thrust and bends airHorizontalVel toward the kart's
	-- yaw, so the player can steer + accelerate mid-flight. nil = the
	-- original "throttle/brake inert" air physics. 1.0 ≈ ground-feel.
	airControl: number?,
	airControlUntil: number?,
	-- Ability-driven hint to the camera that this airborne window is
	-- intentional (Jump, BalloonBoost) and the camera should track the
	-- kart's altitude tightly instead of holding ground level. Without
	-- this, the default airborne Y-hold (designed for short ramp hops)
	-- leaves the camera grounded while the kart floats overhead.
	cameraFollowAirUntil: number?,
	-- Ability-driven cosmetic tilt window (BalloonBoost). While the
	-- os.clock() deadline is in the future, ChassisTilt pitches the
	-- chassis nose-down — the rear-mounted balloons "lift" the back of
	-- the kart. Purely visual, never replicated or read by the
	-- integrator; nil = no balloon tilt.
	balloonTiltUntil: number?,
	-- Last-tick wall response trace. Slide source (sweep/preOv/postOv) is
	-- tracked separately from push source (trans/rot/air overlap) because a
	-- single tick can fire both, and slide is the one that actually changes
	-- velocity (so it's what "what stopped me" should report).
	wallSlideSource: string?,
	wallPushSource: string?,
	wallResponseAmount: number?,
	-- Name of one of the parts classified as a wall this tick. Captured by
	-- rot-overlap so when the loop flickers on/off the user can identify
	-- the exact geometry the classifier is borderline on.
	wallContactPart: string?,
	-- Direction of the wall normal the slide pipeline used this tick. If
	-- slide fires "for no reason", this names the direction the system
	-- thinks the surface faces.
	wallContactNormal: Vector3?,
	-- Distance from kart to the closest OBB point on the contact part.
	-- Suspiciously large values (>~6 studs) mean the overlap returned a
	-- part whose collision bounds extend past visible geometry.
	wallContactDist: number?,
	-- Last-tick velocity-change diagnostics. velocityDelta = post - pre, so
	-- negative = slowdown. stopReason names the dominant cause when the
	-- kart slows or stops (wall, brake, coast, offroad, bounce-stun, kart-hit).
	velocityDelta: number?,
	stopReason: string?,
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
	driftTier: number,
	boostRemaining: number,
	coins: number,
	surfaceName: string?,
	onGround: boolean,
	verticalVel: number,
	airHorizontalVel: Vector3?,
	steer: number,
	lastGroundNormal: Vector3,
	collidedThisTick: boolean,
	sustainTimer: number,
	sustainBonus: number,
}

export type SurfaceInfo = {
	onGround: boolean,
	groundY: number?,
	groundNormal: Vector3?,
	instance: Instance?,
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
