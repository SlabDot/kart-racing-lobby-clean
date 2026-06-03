--!strict
--@title: Tuning
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Shared world physics and netcode constants. Not per-kart. These
	values must be identical between server and client and across
	every kart entry in KartConfigs, because they govern the shared
	simulation clock and physics world.

	World holds the physics constants the integrator and surface
	query share regardless of which kart is rolling on top of them
	(Gravity, off-road defaults, wall-overlap loop bounds, ground
	probe geometry).

	Net holds the simulation clock constant. FixedDt differing between
	client and server would break any rollback / replay path.

	KartConfigs.resolveForModel merges these into the per-kart Stats
	table consumers take alongside model-derived half-extents, so every
	consumer sees one flat bag indexed by the same field names.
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
	WallRideEnabled: boolean,
	WallRideMinEntrySpeed: number,
	WallRideDetachSpeed: number,
	WallRideGravityScale: number,
	WallRideMaxNormalY: number,
	WallRideEntryLift: number,
}

export type Net = {
	FixedDt: number,
}

local World: World = {
	Gravity = 80,
	-- MinRampAngle is the threshold for the air-branch ramp launch
	-- (upward verticalVel when leaving ground on a sloped surface). 5° was
	-- so low that any bumpy road triggered launches and the kart felt like
	-- it was teleporting upward. Raised to 15° = real ramps still launch,
	-- bumps don't.
	MinRampAngle = math.rad(45),
	-- RampRollbackMinAngle controls when gravity-along-slope adds velocity
	-- on a coasting kart. 5° was too low (slight road grade kept the kart
	-- coasting forever). 12° = only noticeable downhills cause coast accel.
	RampRollbackMinAngle = math.rad(12),
	RampRollbackMultiplier = 1.0,
	GroundProbeExtra = 500,
	GroundContactEpsilon = 1.5,
	DefaultOffRoadSpeedMult = 0.55,
	DefaultOffRoadAccelMult = 0.6,
	-- Per-iteration push distance × max iterations = escape budget per tick.
	-- Kept gentle: the slide projection already prevents penetration during
	-- normal motion; this push is the safety net for cases where the kart
	-- still ends up overlapping (corner geometry, fast tangent contact). A
	-- big budget here (5+ studs) makes contact feel like a teleport because
	-- the kart visibly jumps along the wall normal. 0.1 × 5 = 0.5 studs
	-- max push per pass is below what the eye reads as a snap, while still
	-- clearing typical sub-stud penetration in 2-3 ticks of contact.
	WallOverlapPushDistance = 0.1,
	WallOverlapMaxIterations = 5,
	-- WALL bounce feel (kart-vs-kart has its OWN knobs below). Energy-losing
	-- reflection: the kart should FOLLOW the road with walls nudging it back
	-- on course, not ping off them. kick = (1 + Restitution) * BounceMagnitudeBoost
	-- * approach, capped at the pre-tick speed so a wall can't add energy. At
	-- R=0.5, boost=0.9 a hit returns ~1.35x approach along the normal, then the
	-- cap + yaw snap keep it from pinballing.
	Restitution = 0.5,
	ImpulseMagnitudeCap = 3000,
	MaxSeparationPush = 2.5,
	BounceStunTicks = 5,
	-- ── Kart-vs-kart contact ─────────────────────────────────────────────
	-- Rethought as a clean momentum-conserving impulse (see Integrator's kart
	-- contact block): the contact impulse is applied straight to the velocity
	-- vector, changing only the NORMAL component and preserving the TANGENTIAL,
	-- so rubbing keeps your speed and only real rams redirect you. Rear-ends
	-- punt the kart ahead. None of the old "zero velocity + kick + tangent damp
	-- + stun + drift cancel" stack -- that compounding is what made a bump feel
	-- like hitting a wall.
	--
	-- Throttle/drift freeze ticks on a bump. 0 = control + powerslide never
	-- pause, so you keep driving and drifting THROUGH contact (the competitive
	-- bumper feel). Raise to 1-2 only if hard rams need a beat to read.
	KartBounceStunTicks = 0,
	-- Normal-direction closing speed (studs/sec) a contact must exceed to be a
	-- BUMP (gets the rebound impulse). Below it the contact is a RUB: pure
	-- gentle separation with full speed + drift kept, so you can lean
	-- side-by-side and trade paint. Higher = more contact is harmless rubbing;
	-- lower = more taps register as bumps.
	KartBumpMinClosing = 14,
	-- Kart-vs-kart restitution, SEPARATE from the wall Restitution above so
	-- softening car contact never makes wall hits mushy. How much closing
	-- speed bounces back vs. is absorbed/redirected: 0 = fully inelastic
	-- (momentum merges, rear-ends punt cleanly, no pop), 1 = fully elastic
	-- (springy). 0.25 = mostly absorb with a slight readable pop. THE main
	-- "how hard do bumps feel" lever -- raise for poppier, lower for softer.
	KartRestitution = 0.25,
	-- Mild yaw twist when you get clipped on the side (kart-only; wall spin is
	-- BounceYawSpinFactor). Scaled by the impulse so a harder clip turns you
	-- more. Keep small -- a nudge to your heading, not a spin-out.
	KartBounceYawSpinFactor = 0.005,
	-- ─────────────────────────────────────────────────────────────────────
	-- Slightly under-elastic when combined with R=0.5: bounce reads
	-- clearly but the speed-cap in the integrator prevents pinball.
	BounceMagnitudeBoost = 0.9,
	-- Subtle but readable yaw spin on side hits. ≈14° on a 30
	-- stud/sec side hit — kart visibly reacts, doesn't spin out.
	BounceYawSpinFactor = 0.008,
	-- Scales the kart's collision footprint (rOwn/rRemote) without
	-- changing the underlying model bounding box. 1.0 = use the full
	-- model BB (includes spoilers / decorations / antennas — kart's
	-- hitbox often extends well past the visual chassis). 0.85 ≈
	-- "use the visible body, ignore the trim". Drop further if karts
	-- still feel like they collide from too far away.
	KartHitboxScale = 0.85,
	-- ── Wall riding ───────────────────────────────────────────────────────
	-- Opt-in: drive/jump into a part tagged "WallRide" (CollectionService) with
	-- enough speed and the kart clings and glides along it instead of stopping
	-- or plummeting. Inert until walls are tagged, so this can ship on by
	-- default. Set false to disable the whole feature regardless of tags.
	WallRideEnabled = false,
	-- Along-wall speed needed to START a ride. Below this a tagged wall behaves
	-- like any other wall (you just slide/stop normally). Keeps slow bonks from
	-- sticking you to the wall.
	WallRideMinEntrySpeed = 45,
	-- While riding, if along-wall speed decays below this you peel off and drop.
	-- Lower than entry so there's hysteresis (you don't flicker on/off near the
	-- entry threshold).
	WallRideDetachSpeed = 22,
	-- Gravity multiplier while riding. The whole point: << 1 turns a plummet
	-- into a glide. 0 = ride dead-level along the wall; 0.25 = drift gently
	-- downward as you ride (matches "forwards and maybe down").
	WallRideGravityScale = 0.25,
	-- Only walls at least this vertical can be ridden: |faceNormal.Y| must be
	-- <= this. 0.5 ≈ steeper than ~60° from horizontal. Stops ramps / banked
	-- road (which are tagged differently anyway) from ever counting as ride
	-- walls even if someone mis-tags one.
	WallRideMaxNormalY = 0.5,
	-- Upward kick (studs/sec) given when a ride STARTS from the ground, just
	-- enough to lift the kart off the floor onto the wall face so it doesn't
	-- instantly re-land — NOT a big climb (a large value rockets it up the wall
	-- and off the top). 0 = no lift (rides level/down only).
	WallRideEntryLift = 12,
}

local Net: Net = {
	FixedDt = 1 / 60,
}

return table.freeze({
	World = table.freeze(World),
	Net = table.freeze(Net),
})
