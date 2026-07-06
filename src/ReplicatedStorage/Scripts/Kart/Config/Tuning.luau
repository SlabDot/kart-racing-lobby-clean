--!strict
--@title: Tuning
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Shared world physics + netcode constants (not per-kart), identical between server
	and client. World = physics constants the integrator + surface query share; Net =
	FixedDt (a mismatch breaks rollback/replay). Merged into per-kart Stats by
	KartConfigs.resolveForModel.
]]

export type World = {
	Gravity: number,
	JumpGravityScale: number,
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
	SuspGroundTau: number,
	NormalTau: number,
	NormalDeadbandRad: number,
	GroundStickBand: number,
	RampSlopePersistTicks: number,
	WheelHoldMaxTicks: number,
	TwoWheelLeanRad: number,
	ObstacleClearMinHeight: number,
	WallVolumeLengthScale: number,
	WallVolumeWidthScale: number,
	WallFxMinImpactSpeed: number,
}

export type Net = {
	FixedDt: number,
}

local World: World = {
	-- Studs/s². Roblox default is 196.2; 80 read as moon-floaty. Raise toward
	-- ~196 for heavier falls, lower for longer ramp jumps. At 140 the kart floated off
	-- the lip of steep downhill ramps (momentum carried it past the crest before it
	-- fell); 175 pulls it back onto the surface so it hugs the descent.
	Gravity = 175,
	-- Gravity multiplier for the WHOLE arc of a real ramp jump (state.jumpArc): < 1 = floaty up
	-- AND down for satisfying air. Only a launch sets jumpArc; a downhill-crest float keeps full
	-- Gravity so it snaps back and hugs the descent — resolves "airtime vs. descent hug".
	-- Lower = more hang time; arc height ~ 1/this, so faster entry speeds also pull further ahead.
	JumpGravityScale = 0.4,
	-- Slope threshold for the air-branch ramp launch (upward verticalVel when leaving a
	-- sloped surface) AND for counting a surface as a ramp. Low so ANY real incline
	-- launches (tag-independent); the launch pop still scales with tan(slope)*speed, so
	-- gentle inclines give gentle pops. The rampTickCount>=3 + uphill + verticalVel>=0
	-- gates keep single-tick bumps and descents from launching.
	MinRampAngle = math.rad(20),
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
	-- Correction time constant (s) for the chassis spring's complementary-filtered TARGET. The
	-- target INTEGRATES the trend velocity (ramps/hills tracked with no lag) and only corrects
	-- toward the raw footprintGroundY at this rate, so high-frequency ground-sample jitter — uneven
	-- ground, the obstacle ride-up toggling, a collision/ramp-edge Y jump — is rejected and absorbed
	-- by the (widened) visual wheel travel instead of bobbing the body + camera. Higher = stronger
	-- bump rejection / smoother chassis (ramps stay lag-free at any value); too high softens real
	-- step-climbs. Live-tunable via workspace attribute "Kart_SuspGroundTau". 0 = off (old raw feel).
	SuspGroundTau = 0.14,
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
	-- With only two wheels supported (straddling a ledge / cresting a ridge) the
	-- 4-ray plane is underdetermined, so the sampler synthesizes this much lean
	-- toward the unsupported wheels instead of holding flat -- the chassis visibly
	-- rolls/pitches into the drop. Moderate so it reads clearly without flipping.
	TwoWheelLeanRad = math.rad(16),
	-- Ride-up over small props: a grid sample poking this many studs above the wheel
	-- plane counts as a climbable obstacle (crate/curb the kart mounts and sits on),
	-- not ground noise. Below it is tessellation/seam jitter and ignored.
	ObstacleClearMinHeight = 0.75,
	-- The wall-sweep volume (the blue debug box) defaults to the kart's full bounding
	-- box, which includes spoilers/wheels past the visible body and makes the kart
	-- bump things it looks clear of. Scale its horizontal footprint toward the real
	-- chassis. Width is trimmed more than length so the kart threads gaps / ramp
	-- mouths without the swept box snagging a side rail before it noses up.
	WallVolumeLengthScale = 0.95,
	WallVolumeWidthScale = 0.85,
	-- Wall impact FX/sound gate (studs/s of closing speed into the wall). Below it a
	-- graze/scrape is silent; a real slam thuds. The collision RESPONSE (bounce) is
	-- already speed-scaled in WallBounce -- this only gates the presentation.
	WallFxMinImpactSpeed = 22,
}

local Net: Net = {
	FixedDt = 1 / 60,
}

return table.freeze({
	World = table.freeze(World),
	Net = table.freeze(Net),
})
