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

local LiveAttr = require(script.Parent.Parent.Util.LiveAttr)

export type World = {
	TravelScale: number,
	TravelCameraComp: number,
	Gravity: number,
	JumpGravityScale: number,
	FallGravityScale: number,
	MinRampAngle: number,
	RampRollbackMinAngle: number,
	RampRollbackMultiplier: number,
	GroundProbeExtra: number,
	GroundContactEpsilon: number,
	DefaultOffRoadSpeedMult: number,
	DefaultOffRoadAccelMult: number,
	WallOverlapPushDistance: number,
	WallOverlapMaxIterations: number,
	ImpulseMagnitudeCap: number,
	MaxSeparationPush: number,
	KartBumpForce: boolean,
	KartBounceStunTicks: number,
	KartBumpMinClosing: number,
	KartRestitution: number,
	KartBounceYawSpinFactor: number,
	KartBumpSpeedKeep: number,
	KartBumpMaxRedirect: number,
	KartBumpMaxSpeedGain: number,
	KartPushRate: number,
	KartPushSelfBleed: number,
	KartPushMaxGainPerSec: number,
	KartPushMaxRedirect: number,
	KartRubSpeedKeep: number,
	KartSlidePushPerSec: number,
	KartRubFullClosing: number,
	KartHitboxScale: number,
	WallBounceMinSine: number,
	WallBounceMinApproach: number,
	WallBounceKeepSpeed: number,
	WallBounceStunTicks: number,
	WallScrapePerSec: number,
	WallSlideCollapseFraction: number,
	WallRideEnabled: boolean,
	WallRideMinEntrySpeed: number,
	WallRideDetachSpeed: number,
	WallRideGravityScale: number,
	WallRideMaxNormalY: number,
	WallRideEntryLift: number,
	-- ── Sim-side suspension (Kart_SimSusp) ──
	SuspFreq: number,
	-- MKW-style emergent suspension: per-wheel perpendicular springs -> heave + pitch/roll wrench.
	SuspFrequency: number,
	SuspDampRatio: number,
	SuspSag: number,
	SuspStabilize: number,
	SuspAngVelDamp: number,
	SuspAngVelClamp: number,
	SuspMaxForceMult: number,
	SuspCatchUpGain: number,
	SuspLandingKeep: number,
	SuspMaxPitchRad: number,
	SuspMaxRollRad: number,
	SuspMaxPenetration: number,
	SuspTeleportSnap: number,
	SuspGroundTau: number,
	NormalTau: number,
	NormalDeadbandRad: number,
	GroundStickBand: number,
	RoadFollowExtraReach: number,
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
	-- Ground covered per second, as a fraction of the authored speeds. The FEEL consumers (speedo,
	-- blur, camera lens, wheel spin) divide by it, so lowering this slows the kart across the map
	-- without slowing what the player sees. Gravity is NOT scaled: jumps keep their arc but land
	-- shorter, so re-check every ramp gap after moving it.
	TravelScale = 0.5,
	-- Share of TravelScale the chase lens pulls in by (0 = off, 1 = the ground rushes past as before).
	TravelCameraComp = 0.5,
	-- Studs/s². Roblox default is 196.2; 80 read as moon-floaty. Raise toward
	-- ~196 for heavier falls, lower for longer ramp jumps. At 140 the kart floated off
	-- the lip of steep downhill ramps (momentum carried it past the crest before it
	-- fell); 175 pulls it back onto the surface so it hugs the descent.
	Gravity = 175,
	-- Gravity multiplier for the WHOLE arc of a real ramp jump (state.jumpArc). 1.0 = a real,
	-- PUNCHY Mario-Kart arc (up fast, down fast); < 1 adds hang time (0.4 = floaty moon-jump).
	-- Only a launch sets jumpArc; a downhill-crest float keeps full Gravity so it snaps back and
	-- hugs the descent. Live-tunable via Kart_JumpGravityScale. Arc height ~ 1/this.
	JumpGravityScale = 1.0,
	-- Asymmetric gravity: extra weight on the DESCENT half of any non-ability arc. A symmetric arc
	-- is geometrically too shallow at race pace -- 175 studs/s^2 against ~180 studs/s of horizontal
	-- needs ~0.6s (over 100 studs of track) just to reach a 30deg path, so the kart sails past a
	-- whole downhill in a near-straight line instead of curving onto it. Weighting only the fall
	-- bends it back down without trimming the launch or the apex. 1 = symmetric (pure ballistics).
	-- Live-tunable via Kart_FallGravityScale; ability arcs (gravityScale set) are exempt.
	FallGravityScale = 1.7,
	-- Slope at which UNTAGGED terrain counts as a ramp, so any real incline launches without being
	-- authored; the pop still scales with tan(slope)*speed, so gentle inclines give gentle pops. A
	-- Ramp-TAGGED surface is a ramp at any angle and never consults this.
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
	-- WALL response (kart-vs-kart has its own knobs below). One model, two readable
	-- regimes (WallBounce.luau): shallower than WallBounceMinSine SCRAPES — speed
	-- bleeds at WallScrapePerSec x incidence, no rebound; steeper hits above
	-- WallBounceMinApproach REBOUND along the reflection at WallBounceKeepSpeed of
	-- entry speed with a WallBounceStunTicks throttle pause. Facing is never turned
	-- by the wall — yaw stays the player's through every hit.
	WallBounceMinSine = 0.5, -- sin of incidence; 0.5 = 30 deg into the face, below = scrape
	WallBounceMinApproach = 6, -- studs/s into the wall; slower presses just stop/scrape
	WallBounceKeepSpeed = 0.35, -- a rebound returns this fraction of entry speed
	WallBounceStunTicks = 16, -- ~0.27s throttle/drift pause so a crash reads as a crash
	WallScrapePerSec = 2.4, -- full-press scrape bleeds ~90% of speed per second
	ImpulseMagnitudeCap = 3000,
	MaxSeparationPush = 2.5,
	-- Kart-vs-kart contact: a momentum-conserving impulse applied straight to the
	-- velocity vector, changing only the normal component and preserving the
	-- tangential, so rubbing keeps your speed and only real rams redirect you.
	--
	-- MASTER SWITCH. false = contact resolves as pure separation: karts still can't drive
	-- through each other, but nothing below applies -- no impulse, no ram fling, no yaw
	-- twist, no stun, and no collision FX either (the thud, sparks, camera shake and
	-- chassis jolt all hang off collidedThisTick, which never sets). Every knob after this
	-- one is dead while it is false; they are kept tuned so flipping it back restores the
	-- old feel in one edit.
	KartBumpForce = false,
	-- Throttle/drift freeze ticks on a bump. 0 = control + powerslide never pause,
	-- so you drive/drift through contact. Raise to 1-2 only if hard rams need a beat.
	KartBounceStunTicks = 0,
	-- Normal-direction closing speed (studs/sec) a contact must exceed to BUMP
	-- (rebound impulse). Below it is a RUB: gentle separation with full speed + drift
	-- kept, so you can lean side-by-side. Higher = more contact is harmless rubbing.
	KartBumpMinClosing = 14,
	-- Kart-vs-kart restitution (walls have their own WallBounce* knobs above, so
	-- softening car contact never changes wall feel). How much closing speed bounces back: 0 =
	-- inelastic (rear-ends punt cleanly, no pop), 1 = springy. The main "how hard do
	-- bumps feel" lever.
	KartRestitution = 0.25,
	-- Mild yaw twist when clipped on the side (kart-only; walls never turn yaw),
	-- scaled by the impulse. Small -- a heading nudge.
	KartBounceYawSpinFactor = 0.005,
	-- A bump costs LINE, not momentum. Floor on the speed one contact may leave you
	-- with, as a fraction of the speed you arrived at: 0.92 = a bump can never take
	-- more than 8%. Getting shunted to a crawl mid-pack is unrecoverable in a race,
	-- which is a worse failure than a bump reading slightly soft.
	KartBumpSpeedKeep = 0.92,
	-- Ceiling on how far one contact may swing the MOTION heading. Past ~90deg off
	-- yaw the throttle branch reads the kart as travelling backwards and brakes it to
	-- a stop, so an unclamped side hit is a full stop dressed as a nudge.
	KartBumpMaxRedirect = math.rad(20),
	-- Ceiling on how much speed ONE contact may ADD (studs/sec). A rear-end from a
	-- faster kart legitimately punts you along, so this is not 0 -- but without a
	-- ceiling, trading paint down a bot's flank pays out like a boost pad. Sized to
	-- read as a shove: noticeable, never a lap-winning shortcut.
	KartBumpMaxSpeedGain = 12,
	-- SOFT contact (the KartBumpForce = false path). CLOSING SPEED IS THE WHOLE HIT: two karts at
	-- the same speed barely feel each other, and one arriving 40 studs/s faster moves the other
	-- 40 studs/s worth. How much of that gap the pair closes each tick -- a fraction, not an
	-- impulse, so contact converges over a few ticks instead of landing in one.
	KartPushRate = 0.3,
	-- ...and how much of its OWN share the kart that drove in takes. Well under 1: running into
	-- someone should cost you a little speed, never park you behind them. The kart in front still
	-- takes its full share, so the shove reads as a shove.
	KartPushSelfBleed = 0.25,
	-- Ceiling (studs/sec) on how fast being shoved may PAY you. A SAFETY NET, not the main lever:
	-- one encounter already self-limits, because the push shrinks to nothing as the pair reaches a
	-- shared speed (150 into 110 converges on 130 and stops there). This is here for the sustained
	-- case -- a faster kart parked on your bumper for a whole straight, which the reduced self-bleed
	-- above no longer pays for out of its own speed.
	KartPushMaxGainPerSec = 200,
	-- Ceiling on how far one tick of shove may swing the MOTION heading. Past ~90deg off yaw the
	-- throttle branch reads the kart as reversing and brakes it to a stop.
	KartPushMaxRedirect = math.rad(8),
	-- Floor on the speed contact may leave you with, as a fraction of what you arrived at. Only a
	-- near head-on meeting removes enough to reach it; without it two karts nose-to-nose in a
	-- hairpin both stop dead.
	KartRubSpeedKeep = 0.9,
	-- Ceiling on the separation push, in studs/SEC rather than per tick. MaxSeparationPush bounds
	-- one contact's penetration; this bounds what the whole tick may move you, so being squeezed
	-- between two karts leans you out instead of popping. 90 = 1.5 studs/tick at 60Hz.
	KartSlidePushPerSec = 110,
	-- Closing speed (studs/s) a rub is FULL loudness at, for the sustained scrape + haptics.
	-- Low, because a rub is by definition the gentle half of contact: the hard half is gated
	-- off at KartBumpMinClosing and never reaches this.
	KartRubFullClosing = 22,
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
	-- MKW-style emergent suspension (Kinoko: KartSuspensionPhysics + KartDynamics). Each wheel is a
	-- spring measured PERPENDICULAR to the chassis (along its down-axis); the force is applied as a
	-- wrench -- vertical part -> heave, arm x force -> pitch/roll torque. Tilt is EMERGENT (four
	-- wheels pushing unequally), not a fitted-plane spring. Perpendicular measurement makes slope
	-- compensation, edge/gap handling, and tilt all fall out of one mechanism (no slopeRideOffset,
	-- reach cutoff, or separate tilt spring). Live via Kart_SuspFrequency / Kart_SuspDampRatio /
	-- Kart_SuspSag / Kart_SuspStabilize (read identically server+client for parity).
	-- Natural frequency (Hz) of heave AND tilt (same spring drives both): k=(2*pi*f)^2. NOTE loadG =
	-- k*Sag, so this also sets the force scale: raising Sag for reach inflates loadG (slams/hops)
	-- unless freq drops to compensate. freq 4 + Sag 2 gives loadG ~1264 (sane) with 2.0 droop; freq 6
	-- + Sag 2 gave loadG 2842 and a flat-ground limit cycle. Lower = softer + less slam; keep <= ~6.
	SuspFrequency = 4.0,
	-- Damping ratio (1 = critical: fastest settle, no ring). Over-critical so a fall-catch absorbs
	-- instead of rebounding up and re-lifting the wheels (that rebound was the "hops until it settles").
	SuspDampRatio = 1.3,
	-- Suspension travel / DROOP (studs): how far a wheel may extend below rest before it loses contact
	-- and hangs (loadG = k*Sag, maxTravel = RestingYOffset + Sag; ride height, heave Hz and damping
	-- ratio are all INDEPENDENT of this, so it only sets reach + the absolute force scale). Too small
	-- and a steep ramp's downhill wheels can't reach the surface -> they shed -> support drops below 2
	-- -> the body levels and its low end digs into the ramp ("butts"). Big enough to bridge a ramp
	-- base/crest. Bigger = reaches farther over edges/transitions; smaller = sheds shallow bumps as level.
	SuspSag = 2.0,
	-- Weak upright bias (accel gain on pitch/roll toward 0), MKW's stabilization. 0 = pure emergent
	-- (fully ramp-parallel). Raise only if the tilt drifts/wobbles; the wheel damper already settles.
	SuspStabilize = 0.0,
	-- Extra per-tick decay on pitch/roll angular velocity (1 = none; wheel damper is the primary).
	SuspAngVelDamp = 1.0,
	-- Cap (gradient/s) on pitch/roll rate so a kerb/edge can't flip the body violently (MKW clamps).
	-- Kept fairly high so the tilt can build fast enough to match a ramp taken at speed; the nSup<2
	-- inert gate (not this clamp) is what tames the off-edge flip now.
	SuspAngVelClamp = 10.0,
	-- MKW maxNormalAcceleration: cap each wheel's suspension force at this many times the static load
	-- (loadG). Without it a wheel that suddenly finds ground far below (a step/ledge under a nosed-up
	-- body) computes huge travel and DETONATES the body upward -> launches it airborne at a standstill.
	-- ~3x leaves normal 1-2 wheel operation (~1.5x) untouched but kills the slam. Live: Kart_SuspMaxForceMult.
	SuspMaxForceMult = 3.0,
	-- Ramp-ENTRY catch-up: how fast the body may climb toward its rest target (studs/s per stud of
	-- sink) BEYOND the normal +HEAVE_UP_MARGIN cap, gated to when the ground is genuinely rising
	-- (groundVel>5, i.e. a ramp climb, not a flat landing -- so the anti-fling cap stays intact off
	-- ramps). Kills the ~2-stud "wheels dig into the ramp" dip at speed without a position feed-forward
	-- (which floated the body). 0 = old behavior. Live: Kart_SuspCatchUpGain.
	SuspCatchUpGain = 10.0,
	-- Fraction of the descent velocity the spring KEEPS on touchdown (the rest is absorbed by the
	-- "shock" so a jump lands soft instead of springing back = a hop). A push-only spring can't damp
	-- its own rebound, so we bleed the impact here. 0 = "if I fall, I fall" -- no rebound, the body just
	-- settles where it lands (no bounce). >0 gives some spring-back. Live: Kart_SuspLandingKeep.
	SuspLandingKeep = 0.0,
	-- Hard clamps on physical tilt (safety rails; the equilibrium normally stays well under).
	-- Pitch is generous so steep RAMPS tilt fully (a ramp is stable at its own slope, never
	-- runs to the clamp). Roll is moderate: two wheels off ONE SIDE has no opposing spring so
	-- the roll runs to this limit -- it caps the "lean into the drop" so the kart doesn't flop.
	SuspMaxPitchRad = math.rad(75),
	SuspMaxRollRad = math.rad(24),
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
	-- bump rejection (smoother ride + camera). The climb lag it used to cause (n=0 flicker) is now
	-- cancelled in GroundedStep by `gi += groundVel*groundTau`, so this is free to be generous again --
	-- 0.04 was starving the ride of seam smoothing (jittery tilt+height). Live "Kart_SuspGroundTau"; 0=off.
	SuspGroundTau = 0.10,
	-- Time constant (s) for ground-normal smoothing: the 4-ray normal is noisy on
	-- bumpy/tessellated ground; easing it here feeds clean tilt + ramp-rollback.
	NormalTau = 0.12,
	-- Skip normal re-targeting under this angular change (rad) so micro-noise doesn't
	-- perpetually nudge the smoothed normal.
	NormalDeadbandRad = math.rad(1.5),
	-- The kart stays grounded while chassisY is within this many studs above rest
	-- height. Set near the mountable-step height so a curb/step keeps you grounded.
	GroundStickBand = 2.5,
	-- Extra reach (studs) a wheel keeps ONLY toward a surface that is the same road continuing
	-- down: drivable and still angled like the one under us. Lets an abruptly-steepening road be
	-- driven instead of launched off, without gluing the kart to whatever floor sits under a
	-- ledge -- that fails either the angle test or this distance. Live "Kart_RoadFollowExtraReach".
	RoadFollowExtraReach = 6,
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

-- ONE source for the resolver and every feel consumer: two of them disagreeing is a kart whose
-- speedometer and whose lens report different speeds. Kart_TravelScale overrides it live.
local function travelScale(): number
	-- Through LiveAttr, not a raw GetAttribute: the camera and the speedo call this every frame.
	local v = LiveAttr.num("Kart_TravelScale", World.TravelScale)
	return if v > 0 then v else World.TravelScale
end

local function travelCameraMul(): number
	local comp = math.clamp(LiveAttr.num("Kart_TravelCameraComp", World.TravelCameraComp), 0, 1)
	return travelScale() ^ comp
end

return table.freeze({
	World = table.freeze(World),
	Net = table.freeze(Net),
	travelScale = travelScale,
	travelCameraMul = travelCameraMul,
})
