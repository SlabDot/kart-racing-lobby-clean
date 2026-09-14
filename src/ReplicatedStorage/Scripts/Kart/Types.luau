--!strict
--@title: Types
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Shared kart types (no runtime behavior). Input = per-tick driver input; KartState
	= authoritative per-kart state the integrator mutates; Snapshot = 60 Hz
	server->client state. velDirAngle is world-space motion direction (yaw convention);
	see field comments for the drift/charge/air fields.
]]

export type Input = {
	tick: number,
	steer: number,
	throttle: boolean,
	throttleAmount: number?, -- 0..1 share of top speed an analog stick asks for; nil = full
	keyboardSteer: boolean?, -- steering from keys: the Integrator eases it at the keyboard attack/release rates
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
	-- alignment; driftTier (0..4) reflects the crossed charge threshold. A clean
	-- release with driftTier > 0 fires a boost via the max-rule.
	driftDir: number,
	-- driftDir EASED toward its new side, and the only thing the yaw rate reads. A flip inverts
	-- driftDir in one tick, so the raw sign swung the yaw rate across its whole range in a single
	-- frame; crossing through zero instead runs the kart briefly straight, the way letting go of one
	-- slide and catching the other does. Snapped to 0 when the drift ends, so exits are unchanged.
	driftYawDir: number,
	-- The steer blend on the drift turn rate, eased so a key press swings the arc instead of snapping it. Nil off-drift.
	driftBlend: number?,
	driftCharge: number,
	driftTier: number,
	-- Last tick's input.drift, captured to detect rising/falling edge.
	prevDriftInput: boolean,
	-- Consecutive ticks the steer has been pushed past the flip threshold on the side
	-- opposite driftDir. A flip only commits once this clears DriftFlipHoldTime.
	driftFlipTicks: number,
	-- Ticks left in the post-release realign window, during which the slip angle is
	-- closed by rotating the BODY onto the travel line rather than whipping the motion
	-- onto the nose. Set on drift end, counts down in Tick.
	driftExitTicks: number,
	-- Chain: releases landing inside DriftChainWindow of each other stack a flat magnitude bonus.
	-- driftChainTimer counts the window down (Tick); driftChainLinks is how many links deep the run
	-- is, capped at DriftChainMaxLinks. Both reset when the window lapses.
	driftChainLinks: number,
	driftChainTimer: number,
	-- Seconds of UNBROKEN drift-release boost held so far, against DriftBoostMaxHold. Accumulates only
	-- while a cap-only boost is live and resets the moment one lapses, so it bounds a chain without
	-- ever touching nitro, panels or a driver who is not chaining.
	driftBoostHeld: number,
	boostTimer: number,
	boostMagnitude: number,
	-- Boost onset envelope. Effective boost is boostMagnitude * boostRamp; boostAttack is
	-- the seconds to climb to 1 and only the drift release arms it, so every other boost
	-- lands whole. Integrator drops the ramp the moment boostMagnitude stops matching
	-- boostRampMag -- that means a nitro overrode the drift's boost and must not be eased.
	boostRamp: number,
	-- A drift release raises the CAP only: GroundedStep skips the boost throttle curve while this is
	-- set, so the kart climbs to the higher top speed on its own accel instead of being shoved there.
	-- Owned by whoever last raised boostMagnitude; nitro, panels and the rev launch all clear it.
	boostCapOnly: boolean,
	-- Is the live boost actually DOING anything this tick? A boost never cancels on brake or reverse,
	-- the timer just runs out, so every cosmetic reading boostTimer kept burning through a full-brake
	-- reverse. Written by GroundedStep (it owns the brake/throttle branch), held through airtime,
	-- cleared with the rest of the boost fields. Cosmetics read THIS; the cap still reads boostTimer.
	boostActive: boolean,
	boostAttack: number,
	boostRampMag: number,
	-- Floor under the eased boost, in studs/s: the top-speed bonus the drift release HANDED OVER.
	-- Without it the ramp starts the cap below the speed the slide was already holding and the kart
	-- brakes out of its own corner exit. Cleared when the boost ends.
	boostFloor: number,
	coins: number,
	surfaceName: string?,
	lastBoostSurface: Instance?,
	-- May this kart claim a boost pad? Pads are ranked-only and arenas are SHARED, so a casual kart
	-- drives over the very instances a ranked one does; this is what keeps it from being paid for them.
	-- Mirrored from the server-set BoostPads kart attribute (BoostPadConfig.KART_ATTR).
	boostPads: boolean?,
	-- Drift withheld from this kart (the tutorial's first rounds). Mirrored from a server-set
	-- attribute like boostPads above, never decided by the client.
	driftLocked: boolean?,
	-- Set the tick a pad is claimed, cleared by whoever reads it (the own-kart audio).
	padBoostFlag: boolean?,
	wallHitFlag: boolean,
	-- Ticks remaining in the post-rebound cooldown: while > 0 a wall contact slides
	-- instead of rebounding, so a sustained/angled push can't oscillate. Counts down in
	-- Integrator; set by WallBounce.
	wallBounceCooldown: number?,
	-- Ticks since the last wall contact during which the player's steer keeps low-speed
	-- yaw authority (the wall zeroes velocity, and yaw rate scales with velocity — without
	-- this a kart pinned nose-in can't rotate to reposition). Set by GroundedStep on
	-- contact, counts down in Integrator.
	wallTouchGraceTicks: number?,
	-- True while stopped on the ground holding slow (Space): arms the engine-rev /
	-- burnout. Cosmetic only (ChassisTilt shimmy + rev sound).
	revActive: boolean,
	-- 0..1 wind-up while revActive (resets to 0 on release). Scales rear-wheel spin,
	-- sway, and rev pitch. Cosmetic.
	revCharge: number,
	pendingImpulse: Vector3,
	pendingSeparation: Vector3,
	-- A kart hit's shove (Effects Shove), carried into the next contact solve; pendingSeparation is reset each tick.
	shoveCarry: Vector3?,
	shoveStamp: number?,
	shoveApplied: number?,
	collidedThisTick: boolean,
	-- Closing speed (studs/s) of the hardest kart-vs-kart contact this tick. Drives
	-- FX loudness so a paint-trade isn't as loud as a full-speed ram.
	collisionImpactSpeed: number?,
	-- 0..1 loudness of a SOFT contact (a rub down someone's flank), separate from
	-- collisionImpactSpeed: a rub sustains for seconds and drives a held scrape, not a one-shot thud.
	rubIntensity: number?,
	-- The last kart hit's outward normal: the impact reaction's shove direction.
	collisionPushDir: Vector3?,
	-- Open contact episodes by the other kart's probe (KartContact): a hit fires once per episode.
	contactEpisodes: { [BasePart]: { lastTouch: number } }?,
	verticalVel: number,
	airHorizontalVel: Vector3?,
	-- The kart's true 3D along-surface velocity, recomputed each grounded tick (= velocity * the
	-- ramp-tilted motion dir). Its Y is the REAL vertical velocity (climb rate on a ramp, 0 on flat) --
	-- the ground attach/detach test predicts with it and the airborne arc inherits it, so leaving a ramp
	-- is emergent physics, not a launch heuristic. Its horizontal part seeds air momentum. Nil at start.
	groundVel3D: Vector3?,
	justLeftGround: boolean,
	-- os.clock() of the last grounded tick. Abilities that must only fire off the ground (Jump) read
	-- it as a coyote window, so a bump-induced micro-detach doesn't eat the cast.
	lastGroundedAt: number?,
	-- True while airborne from a real ramp LAUNCH (took off moving upward), so gravity floats the
	-- whole arc. A downhill-crest float (took off ~flat/down) leaves this false → full gravity hugs.
	jumpArc: boolean,
	-- Gravity multiplier the ramp this arc launched off pays for (ObstacleConfig.HANG_ATTR); 1 for
	-- every other takeoff. Rewritten at each launch, so it can never outlive its jump.
	jumpHangScale: number?,
	-- Last authored ramp the wheels were on, and when. The launch reads its numbers from here rather
	-- than from lastGroundInstance, which by the final grounded tick is often the road past the lip.
	rampSurface: Instance?,
	rampSurfaceTick: number?,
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
	-- Applied surface speed multiplier, rate-limited on the way down so crossing onto a
	-- slower surface bleeds the cap instead of stepping it. Rises snap.
	surfaceSpeedMult: number,
	-- Rubber-band catch-up: studs/s added to top speed, mirrored from the server-set
	-- CatchupBonus kart attribute: scaled by the gap to the leader AND by how far down the order you
	-- are. Never negative -- 0 out in front.
	catchupBonus: number,
	-- Slipstream (Sim/Step/Slipstream): pocket charge 0..1, the top speed it pays, whether we sit in one.
	draftCharge: number?,
	draftBonus: number?,
	draftPeak: number?,
	draftActive: boolean?,
	draftGrace: number?,
	draftTow: number?,
	draftSlingshotAt: number?,
	-- The kart whose pocket charged the draft (KartContactInfo.source), and whether drawing level with it cut the bonus.
	draftSource: any?,
	draftCut: boolean?,
	-- Same rubber-band, on acceleration: fraction added to BaseAccel (mirrored from CatchupAccel),
	-- so a trailing racer also RECOVERS speed faster, not just carries a higher cap. 0 out in front.
	catchupAccel: number,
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
	-- Horizontal speed the air-control window must not bleed below (BalloonBoost): an ability
	-- that lifts the kart is an escape, not a tax on momentum. Braking still slows you. nil =
	-- the plain BaseTopSpeed envelope with its idle bleed. Until auto-clears both.
	airSpeedFloor: number?,
	airSpeedFloorUntil: number?,
	-- Overspeed bleed inside that same window (BalloonBoost): while airSpeedFloor sits above
	-- airSpeedFloorTarget it walks down at airSpeedFloorRate studs/s per second, and it then CAPS the
	-- flight rather than only flooring it, so a launch above the target sheds speed instead of holding it.
	airSpeedFloorTarget: number?,
	airSpeedFloorRate: number?,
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
	-- Hint that something OVERHEAD is holding the kart (a UFO tractor beam) so the camera
	-- tilts up to put it in frame. Its own deadline rather than cameraFollowAirUntil's: that
	-- one is also set by Jump / DiveStomp / BalloonRig, and tilting up on every jump is wrong.
	cameraLookUpUntil: number?,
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
	-- Per-jump trick shape, set by a Jump SKIN_PLAY variant. nil = ChassisTilt's stock
	-- single flip at its own duration.
	jumpFlipTurns: number?,
	jumpFlipTime: number?,
	-- Extra gravity applied only while DESCENDING (Jump's Anvil): floats up, slams down.
	fallGravityScale: number?,
	-- Auto re-launch on touchdown (Jump's Pogo). Integrator consumes one bounce per landing,
	-- re-launching at jumpBounceImpulse and scaling it by jumpBounceDecay for the next.
	jumpBouncesLeft: number?,
	jumpBounceImpulse: number?,
	jumpBounceDecay: number?,
	-- Drift+Nitro spin (NitroBoost fired mid-drift): cosmetic yaw pirouette while the
	-- boost rockets you forward, scaled by drift tier. ChassisTilt spins through
	-- driftSpinTurns; the camera stays on clean yaw. Own-kart visual.
	-- Window after a reverse slide ends in which the throttle turns the kart around at
	-- ReversePivotExitAccel instead of ordinary braking.
	revPivotUntil: number?,
	driftSpinUntil: number?,
	driftSpinTurns: number?,
	driftSpinDir: number?,
	-- One-shot cosmetic animation staged by an ability's Apply (KartAnim.stage) for
	-- AbilityClient to relay to spectators. Driver-only scratch; cleared once relayed.
	pendingAnim: { name: string, duration: number, turns: number?, dir: number?, axis: string?, time: number? }?,
	-- Battering-ram window (Drift+Nitro): while os.clock() is below this the kart
	-- shrugs off all kart-vs-kart contact and plows through. The other kart is still
	-- bumped by this kart's boost speed on its own client. nil = off.
	ramUntil: number?,
	-- Refractory deadline (shared server clock) after being flung by someone else's ram, so one
	-- rammer sitting on us can't re-fling every few ticks for its whole window. See KartContact.
	ramHitUntil: number?,
	-- Start-line grace deadline on the SHARED server clock (mirrored from the kart's NoBumpUntil):
	-- kart contact separates but never bumps until it passes. nil / past = normal contact.
	noBumpUntil: number?,
	-- Last tick's input snapshot, so abilities whose Apply runs outside the tick loop
	-- (e.g. directional Jump) can read the held input. nil before the first tick.
	input: Input?,
	-- Last-tick wall response trace. Slide source (sweep/preOv/postOv) is tracked
	-- separately from push source (trans/rot/air overlap) because slide is what
	-- actually changes velocity, so it's what "what stopped me" reports.
	wallSlideSource: string?,
	wallPushSource: string?,
	wallResponseAmount: number?,
	-- Closing speed (studs/s) into the wall this tick: pre-tick velocity projected onto
	-- the contacted wall normal, 0 with no hit / a glancing scrape. Drives the
	-- speed-gated impact FX + sound (a graze stays silent). Presentational only.
	wallImpactSpeed: number?,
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
	-- Whether lastGroundNormal arrives at the render layer ALREADY smoothed (the chassis spring
	-- synthesises it) rather than as a raw per-sample plane fit. ChassisTilt picks its tilt tau off
	-- this. Distinct from simSusp on purpose: a view that never runs the sim (RemoteKartView) keeps a
	-- default-true simSusp but has nothing smoothing its normal.
	tiltPreSmoothed: boolean?,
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
	-- Per-corner suspension tilt (radians) + rates: pitch about the lateral axis (nose
	-- up/down), roll about the forward axis. Integrated by the 3-DOF spring in
	-- GroundedStep from the four independent wheel legs and encoded into lastGroundNormal
	-- (the sole tilt input). Reseed to 0 on teleport/unstuck alongside chassisY.
	chassisPitch: number,
	chassisPitchVel: number,
	chassisRoll: number,
	chassisRollVel: number,
	-- Consecutive ticks with a hanging wheel (nSup < 4), for debouncing the partial-support tilt
	-- cap: a real edge holds for many ticks, a ramp-entry/descent transition is brief, so the cap
	-- only engages once this passes a hold threshold (avoids the corner-entry jitter).
	partialTicks: number?,
	-- Per-wheel low-passed ground height (FL/FR/BL/BR) feeding the spring legs, so seam
	-- jitter goes into wheel travel and the body glides. nil-per-slot = that wheel has no
	-- ground this tick (leg exerts no force). Smoothed at Kart_SuspGroundTau.
	wheelGroundSmooth: { number },
	-- SimSusp feed-forward: the rest height (footprintGroundY+offset) from last tick and a
	-- smoothed estimate of its vertical velocity. The spring damps RELATIVE to this so a
	-- steady ramp climb/descent tracks with ~no standing lag (no dip-on-climb / pop-on-crest).
	prevRestY: number?,
	restYVelSmooth: number?,
	-- Low-passed spring TARGET: the chassis follows this, not the raw per-tick ground sample, so
	-- high-frequency bumps/collision jumps are absorbed by the wheels instead of the body+camera.
	restYSmooth: number?,
	smoothNormal: Vector3,
	-- Per-wheel last-good ground height + held-tick counts (count-stable sampling: a
	-- wheel that briefly stops hitting holds its value so a 4->3 transition doesn't
	-- step the averaged groundY). 4 entries FL/FR/BL/BR.
	wheelY: { number },
	wheelHoldTicks: { number },
	-- Consecutive ticks the sampled slope has exceeded RampRollbackMinAngle;
	-- ramp-rollback only injects once this passes RampSlopePersistTicks.
	rampSlopeTicks: number,
	-- Ticks left of the post-landing re-grip window: a momentum-preserving touchdown hands
	-- velDirAngle the FLIGHT heading, so a drift held through the jump would resume frozen at
	-- that misalignment (the ease is drift-gated). Seeded on landing, counted down in Tick.run.
	landingRegripTicks: number,
	wallRideActive: boolean,
	wallRideNormal: Vector3?,
	-- Ticks of contact-loss tolerated before a ride detaches: reset on contact,
	-- decremented otherwise. Covers the entry tick and brief seam separations.
	wallRideGrace: number,
	-- True only on the local player's OWN kart (set by OwnKartView). Sim debug prints
	-- gate on this so logs show just the player's kart, not server bots / remote karts.
	debugOwn: boolean?,
}

export type KartContactInfo = {
	position: Vector3,
	-- Where the kart is DRAWN; `position` may be led toward the present for contact (Kart_ContactLead).
	drawnPosition: Vector3?,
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
	-- Stable identity across ticks (probe on the client, bot inst on the server): what Slipstream tracks.
	source: any?,
	-- On the resolving kart's team (never in FFA): Slipstream tows at DraftAllyShare behind it.
	ally: boolean?,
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
	-- Lowest wheel hit: the true road level while wheels straddle a step/slope.
	-- Wall classification anchors its band here (the groundY average pumps up and
	-- down while straddling, which would flicker wall-vs-step).
	footprintLowY: number?,
	-- Raw per-wheel usable ground Y (FL/FR/BL/BR): the live hit or held value, nil per
	-- slot when that wheel has no ground. Feeds the per-corner suspension spring, which
	-- does its own droop limiting (so it needs the UNclamped per-wheel ground).
	wheelGroundY: { number? }?,
	-- Per-wheel LIVE contact this tick (FL/FR/BL/BR): true = a real raycast hit, false = held
	-- (last-good height reused for up to WheelHoldMaxTicks) or a true miss. Lets consumers tell a
	-- wheel that's actually on the surface from one coasting on a stale height over an edge.
	wheelLive: { boolean }?,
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
