--!strict
--@title: Types
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Shared kart types. No runtime behavior. Input is what the driver client sends
	each tick; KartState is the authoritative per-kart state the integrator mutates;
	Snapshot is what the server ships to clients at 60 Hz.

	velDirAngle is the kart's actual motion direction in world space (same convention
	as yaw); position integration uses it, yaw is for facing only. Outside drift it
	eases toward yaw with stats.DriftReleaseTau; inside drift it lags, bounded by
	DriftMaxSlipAngle. Drift, charge/tier, and the air-physics fields are documented
	at their field definitions below.
]]

export type Input = {
	tick: number,
	steer: number,
	throttle: boolean,
	brake: boolean,
	drift: boolean,
	-- Space = brake with PRIORITY over throttle: held, eases to 0 and holds (no
	-- reverse). Brake + gas at a stop is a burnout (state.revActive). Separate from
	-- `brake` (S), which brakes AND reverses. Name kept as `slow` for back-compat.
	slow: boolean,
}

export type KartState = {
	position: Vector3,
	yaw: number,
	velDirAngle: number,
	velocity: number,
	onGround: boolean,
	-- Steer eased toward the raw key (-1/0/+1) at STEER_RESPONSE_RATE and back to 0
	-- on release (auto-centering), so the yaw onset isn't an instant snap. Raw
	-- input.steer still drives drift-lock, side-FX, and the camera peek; only the
	-- grounded yaw integration reads this.
	steerSmoothed: number,
	drift: boolean,
	-- Mario-Kart drift state. driftDir: locked steer direction (+1 right / -1 left /
	-- 0 not armed). driftCharge accumulates while drifting, weighted by steer
	-- alignment; driftTier (0..3) reflects the crossed charge threshold. A clean
	-- release with driftTier > 0 fires a boost via the max-rule.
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
	-- True while stopped on the ground holding slow (Space): arms the engine-rev /
	-- burnout. Cosmetic only (ChassisTilt shimmy + rev sound).
	revActive: boolean,
	-- 0..1 wind-up while revActive (resets to 0 on release). Scales rear-wheel spin,
	-- sway, and rev pitch. Cosmetic.
	revCharge: number,
	pendingImpulse: Vector3,
	pendingSeparation: Vector3,
	collidedThisTick: boolean,
	verticalVel: number,
	airHorizontalVel: Vector3?,
	justLeftGround: boolean,
	lastGroundNormal: Vector3,
	-- Consecutive grounded ticks on a ramp-tilted normal. Ramp launch requires this
	-- >= a small N so a single-tick seam blip can't fake a launch.
	rampTickCount: number,
	-- Last grounded surface instance, used by the air-branch ramp launch to check it
	-- was a Ramp-tagged part (only those launch).
	lastGroundInstance: Instance?,
	bounceStunTicksRemaining: number,
	sustainTimer: number,
	sustainBonus: number,
	-- Rubber-band catch-up: studs/s added to top speed, mirrored from the server-set
	-- CatchupBonus kart attribute (scaled by race position). 0 for the leader.
	catchupBonus: number,
	-- Brakes disabled (CutTheBrakes). Maintained each tick from the replicated
	-- Effect_BrakesCut_Until attribute; when true the integrator ignores brake input
	-- so the kart can only coast down.
	brakesCut: boolean,
	-- Runtime size multiplier driven by abilities (e.g. Mini Mode): the integrator
	-- scales hitbox half-extents AND RestingYOffset by it so the sim matches the
	-- visual model. nil = full size. Until = os.clock() to auto-clear both fields.
	hitboxScale: number?,
	hitboxScaleUntil: number?,
	-- Runtime gravity multiplier (e.g. BalloonBoost): scales stats.Gravity in the
	-- airborne branch so floats hang longer. nil = normal. Until auto-clears both.
	gravityScale: number?,
	gravityScaleUntil: number?,
	-- Runtime air-control multiplier (e.g. BalloonBoost): the airborne branch lets
	-- throttle thrust forward and bends airHorizontalVel toward yaw so you can steer
	-- + accelerate mid-flight. nil = throttle/brake-inert air physics. 1.0 ≈ ground.
	airControl: number?,
	airControlUntil: number?,
	-- Hint that this airborne window is intentional (Jump, BalloonBoost) so the
	-- camera tracks altitude tightly instead of holding ground level.
	cameraFollowAirUntil: number?,
	-- Hint that the kart is being violently spun/flung (TNT Tumble, BlackHole Vortex)
	-- so the camera pulls way back + up and holds a lazy showcase heading instead of
	-- chasing the spin. os.clock() deadline, refreshed each tick; read by KartCamera.
	cameraSpectacleUntil: number?,
	-- Hint that the kart is GIANT (GiantMode) so the camera pulls up + back to fit
	-- the frame. os.clock() deadline set by GiantMode.Apply; read by KartCamera.
	cameraGiantUntil: number?,
	-- Cosmetic tilt window (BalloonBoost): while the deadline is future, ChassisTilt
	-- pitches the chassis nose-down (balloons "lift" the rear). Visual only.
	balloonTiltUntil: number?,
	-- Cosmetic trick-flip window (Jump): while future + airborne, ChassisTilt spins a
	-- full flip and lands upright. Visual, own-kart only.
	jumpTrickUntil: number?,
	-- Per-jump trick rotation axes (set by Jump.Apply): exactly one non-zero for a
	-- clean single-axis spin. Pitch = somersault (+ front / - back), Roll = barrel.
	jumpFlipPitchDir: number?,
	jumpFlipRollDir: number?,
	-- Drift+Nitro spin (NitroBoost fired mid-drift): cosmetic yaw pirouette while the
	-- boost rockets you forward, scaled by drift tier. ChassisTilt spins through
	-- driftSpinTurns; the camera stays on clean yaw. Own-kart visual.
	driftSpinUntil: number?,
	driftSpinTurns: number?,
	driftSpinDir: number?,
	-- One-shot cosmetic animation staged by an ability's Apply (KartAnim.stage) for
	-- AbilityClient to relay to spectators. Driver-only scratch; cleared once relayed.
	pendingAnim: { name: string, duration: number, turns: number?, dir: number?, axis: string? }?,
	-- Battering-ram window (Drift+Nitro): while os.clock() is below this the kart
	-- shrugs off all kart-vs-kart contact and plows through. The other kart is still
	-- bumped by this kart's boost speed on its own client. nil = off.
	ramUntil: number?,
	-- Last tick's input snapshot, so abilities whose Apply runs outside the tick loop
	-- (e.g. directional Jump) can read the held input. nil before the first tick.
	input: Input?,
	-- Last-tick wall response trace. Slide source (sweep/preOv/postOv) is tracked
	-- separately from push source (trans/rot/air overlap) because slide is what
	-- actually changes velocity, so it's what "what stopped me" reports.
	wallSlideSource: string?,
	wallPushSource: string?,
	wallResponseAmount: number?,
	-- A part classified as a wall this tick, so a flickering classifier can be traced.
	wallContactPart: string?,
	-- Direction of the wall normal the slide used (names which way the system thinks
	-- the surface faces if slide fires unexpectedly).
	wallContactNormal: Vector3?,
	-- Distance to the closest OBB point on the contact part; large values (>~6) mean
	-- the overlap returned a part whose collision bounds exceed visible geometry.
	wallContactDist: number?,
	-- velocityDelta = post - pre (negative = slowdown); stopReason names the dominant
	-- cause on a slow/stop (wall, brake, coast, offroad, bounce-stun, kart-hit).
	velocityDelta: number?,
	stopReason: string?,
	-- Wall-riding (WallRideEnabled + "WallRide" tag): pressing into a tagged wall at
	-- speed clings and glides instead of plummeting (gravity cut to
	-- WallRideGravityScale, along-wall momentum preserved). Sticky across ticks (set
	-- on entry, cleared on detach) because the gravity cut runs at the top of the air
	-- branch, before this tick's sweep re-confirms. wallRideNormal is the ridden
	-- wall's outward face normal (drives the inward hug + the view-side bank).
	-- Whether the sim-suspension path is active this tick (read once from
	-- workspace.Kart_SimSusp). false = legacy hard-snap.
	simSusp: boolean,
	-- Whether the v2 wall-collision response is active this tick (read once from
	-- workspace.Kart_WallV2). true = momentum-preserving reflection + never-freeze.
	wallV2: boolean,
	-- Deterministic fixed-dt vertical follow state. When Kart_SimSusp is on, chassisY
	-- (not raw groundY) is written to Body.CFrame.Y, so the authoritative pose is
	-- already smooth for spectators. smoothNormal is the temporally-eased ground
	-- normal (feeds tilt + ramp-rollback). MUST be re-seeded on teleport/unstuck/
	-- respawn (else the spring springs across the warp).
	chassisY: number,
	chassisYVel: number,
	smoothNormal: Vector3,
	-- Per-wheel last-good ground height + held-tick counts (count-stable sampling: a
	-- wheel that briefly stops hitting holds its value so a 4->3 transition doesn't
	-- step the averaged groundY). 4 entries FL/FR/BL/BR.
	wheelY: { number },
	wheelHoldTicks: { number },
	-- Consecutive ticks the sampled slope has exceeded RampRollbackMinAngle;
	-- ramp-rollback only injects once this passes RampSlopePersistTicks.
	rampSlopeTicks: number,
	wallRideActive: boolean,
	wallRideNormal: Vector3?,
	-- Ticks of contact-loss tolerated before a ride detaches: reset on contact,
	-- decremented otherwise. Covers the entry tick and brief seam separations.
	wallRideGrace: number,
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
	-- True if this (other) kart is mid battering-ram (Drift+Nitro): the kart we're
	-- resolving FOR gets flung + stunned instead of a normal bump.
	ramming: boolean?,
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
	-- Sim-suspension sampling (SurfaceFollow.sampleSuspension). footprintGroundY: avg
	-- ground under the CURRENT XZ (the spring rest target). predictedGroundY: ground
	-- at the clamped look-ahead (grounded gate + pitch bias only). partialHit: only 2
	-- wheels hit, so the plane normal is unreliable and the caller holds its previous.
	footprintGroundY: number?,
	predictedGroundY: number?,
	partialHit: boolean?,
	instance: Instance?,
	speedMult: number,
	accelMult: number,
	-- Surface grip: multiplies the kart's coast/brake deceleration. < 1 = slidier.
	frictionMult: number,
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
