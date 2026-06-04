--!strict
--@title: Tuning
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Shared world physics + netcode constants (not per-kart). Must be identical
	between server and client and across every KartConfigs entry, since they govern
	the shared simulation clock and physics world. World holds physics constants the
	integrator + surface query share; Net holds FixedDt (a client/server mismatch
	breaks rollback/replay). KartConfigs.resolveForModel merges these into the
	per-kart Stats table.
]]

export type World = {
	Gravity: number,
	MinRampAngle: number,
	RampRollbackMinAngle: number,
	RampRollbackMultiplier: number,
	GroundProbeExtra: number,
	GroundContactEpsilon: number,
	DefaultOffRoadSpeedMult: number,
	DefaultOffRoadAccelMult: number,
	WallOverlapPushDistance: number,
	WallOverlapMaxIterations: number,
	Restitution: number,
	ImpulseMagnitudeCap: number,
	MaxSeparationPush: number,
	BounceStunTicks: number,
	KartBounceStunTicks: number,
	KartBumpMinClosing: number,
	KartRestitution: number,
	KartBounceYawSpinFactor: number,
	KartHitboxScale: number,
	BounceMagnitudeBoost: number,
	BounceYawSpinFactor: number,
	WallSlideCollapseFraction: number,
	WallRideEnabled: boolean,
	WallRideMinEntrySpeed: number,
	WallRideDetachSpeed: number,
	WallRideGravityScale: number,
	WallRideMaxNormalY: number,
	WallRideEntryLift: number,
	-- ── Sim-side suspension (Kart_SimSusp) ──
	SuspFreq: number,
	SuspMaxPenetration: number,
	SuspTeleportSnap: number,
	NormalTau: number,
	NormalDeadbandRad: number,
	GroundStickBand: number,
	RampSlopePersistTicks: number,
	WheelHoldMaxTicks: number,
}

export type Net = {
	FixedDt: number,
}

local World: World = {
	Gravity = 80,
	-- Slope threshold for the air-branch ramp launch (upward verticalVel when
	-- leaving a sloped surface): high enough that bumpy road doesn't launch.
	MinRampAngle = math.rad(45),
	-- Slope threshold above which gravity-along-slope adds velocity to a coasting
	-- kart, so only noticeable downhills cause coast accel.
	RampRollbackMinAngle = math.rad(12),
	RampRollbackMultiplier = 1.0,
	GroundProbeExtra = 500,
	GroundContactEpsilon = 1.5,
	DefaultOffRoadSpeedMult = 0.55,
	DefaultOffRoadAccelMult = 0.6,
	-- Per-iteration push distance × max iterations = escape budget per tick. Kept
	-- gentle (slide projection already prevents penetration in normal motion; this
	-- is the safety net for corner/fast-tangent overlap). A big budget reads as a
	-- teleport along the wall normal; 0.1 × 5 = 0.5 studs/pass is below a visible
	-- snap while still clearing sub-stud penetration in 2-3 ticks.
	WallOverlapPushDistance = 0.1,
	WallOverlapMaxIterations = 5,
	-- WALL bounce feel (kart-vs-kart has its own knobs below). Energy-losing
	-- reflection so the kart follows the road with walls nudging it back on course:
	-- kick = (1 + Restitution) * BounceMagnitudeBoost * approach, capped at the
	-- pre-tick speed so a wall can't add energy.
	Restitution = 0.5,
	ImpulseMagnitudeCap = 3000,
	MaxSeparationPush = 2.5,
	BounceStunTicks = 5,
	-- Kart-vs-kart contact: a momentum-conserving impulse applied straight to the
	-- velocity vector, changing only the normal component and preserving the
	-- tangential, so rubbing keeps your speed and only real rams redirect you.
	--
	-- Throttle/drift freeze ticks on a bump. 0 = control + powerslide never pause,
	-- so you drive/drift through contact. Raise to 1-2 only if hard rams need a beat.
	KartBounceStunTicks = 0,
	-- Normal-direction closing speed (studs/sec) a contact must exceed to BUMP
	-- (rebound impulse). Below it is a RUB: gentle separation with full speed + drift
	-- kept, so you can lean side-by-side. Higher = more contact is harmless rubbing.
	KartBumpMinClosing = 14,
	-- Kart-vs-kart restitution, separate from the wall Restitution so softening car
	-- contact never makes wall hits mushy. How much closing speed bounces back: 0 =
	-- inelastic (rear-ends punt cleanly, no pop), 1 = springy. The main "how hard do
	-- bumps feel" lever.
	KartRestitution = 0.25,
	-- Mild yaw twist when clipped on the side (kart-only; wall spin is
	-- BounceYawSpinFactor), scaled by the impulse. Small -- a heading nudge.
	KartBounceYawSpinFactor = 0.005,
	-- Slightly under-elastic with R=0.5: bounce reads clearly but the integrator's
	-- speed-cap prevents pinball.
	BounceMagnitudeBoost = 0.9,
	-- Subtle but readable yaw spin on side hits (≈14° on a 30 stud/sec side hit).
	BounceYawSpinFactor = 0.008,
	-- Head-on collapse: when a wall slide retains less than this fraction of the
	-- pre-slide motion, drop the leftover so the kart doesn't crumb perpendicular to
	-- the wall. Lower = keeps sliding on more head-on hits (only a near-perpendicular
	-- slam stops dead); 0.25 ~ scrapes through up to ~75deg-into-the-wall hits.
	WallSlideCollapseFraction = 0.25,
	-- Scales the kart's collision footprint without changing the model bbox. 1.0 =
	-- full BB (spoilers/decorations included, often past the visual chassis); 0.85 ≈
	-- the visible body. Drop further if karts collide from too far away.
	KartHitboxScale = 0.85,
	-- ── Wall riding ──
	-- Opt-in: drive/jump into a "WallRide"-tagged part with enough speed and the kart
	-- clings and glides instead of stopping/plummeting. Inert until walls are tagged.
	-- false disables the whole feature regardless of tags.
	WallRideEnabled = false,
	-- Along-wall speed needed to START a ride; below it a tagged wall behaves
	-- normally. Keeps slow bonks from sticking you to the wall.
	WallRideMinEntrySpeed = 45,
	-- Along-wall speed below which you peel off and drop. Lower than entry for
	-- hysteresis (no flicker near the entry threshold).
	WallRideDetachSpeed = 22,
	-- Gravity multiplier while riding (<< 1 turns a plummet into a glide). 0 = ride
	-- dead-level; 0.25 = drift gently downward.
	WallRideGravityScale = 0.25,
	-- Only walls with |faceNormal.Y| <= this can be ridden (0.5 ≈ steeper than ~60°
	-- from horizontal), so a mis-tagged ramp/banked road never counts.
	WallRideMaxNormalY = 0.5,
	-- Upward kick (studs/sec) on a ground-started ride, just enough to lift the kart
	-- onto the face so it doesn't instantly re-land (a large value rockets it off the
	-- top). 0 = no lift.
	WallRideEntryLift = 12,

	-- ── Sim-side suspension (Kart_SimSusp) ──
	-- Deterministic critically-damped vertical follow that REPLACES the per-tick hard
	-- Y-snap when workspace.Kart_SimSusp is true, run in the 60Hz fixed step so the
	-- authoritative Body.CFrame.Y is already smooth and spectators inherit it.
	-- Chassis spring natural frequency (Hz); k=(2*pi*f)^2, c=2*sqrt(k) (zeta=1,
	-- critically damped: fastest settle, no overshoot/chatter). Lower = floatier.
	SuspFreq = 6,
	-- Max studs the chassis may dip below its rest height before a hard clamp, so a
	-- fast drop into rising ground can't sink the body through the road for a frame.
	SuspMaxPenetration = 0.5,
	-- Delta (studs) between rest height and chassisY past which the spring snaps
	-- instantly instead of easing — preserves the teleport/unstuck/respawn escape.
	SuspTeleportSnap = 6,
	-- Time constant (s) for ground-normal smoothing: the 4-ray normal is noisy on
	-- bumpy/tessellated ground; easing it here feeds clean tilt + ramp-rollback.
	NormalTau = 0.12,
	-- Skip normal re-targeting under this angular change (rad) so micro-noise doesn't
	-- perpetually nudge the smoothed normal.
	NormalDeadbandRad = math.rad(1.5),
	-- The kart stays grounded while chassisY is within this many studs above rest
	-- height. Set near the mountable-step height so a curb/step keeps you grounded.
	GroundStickBand = 2.5,
	-- A slope must persist this many consecutive ticks before ramp-rollback injects
	-- velocity, so a single-tick normal spike on a seam adds nothing.
	RampSlopePersistTicks = 2,
	-- Bound (ticks) on the per-wheel last-good ground cache: a wheel that stops
	-- hitting holds its height this long so a 4->3 hit-count transition doesn't step
	-- the averaged groundY; past it, it's a true miss.
	WheelHoldMaxTicks = 6,
}

local Net: Net = {
	FixedDt = 1 / 60,
}

return table.freeze({
	World = table.freeze(World),
	Net = table.freeze(Net),
})
