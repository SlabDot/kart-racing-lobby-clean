--!strict
--@title: Tuning
--@author: wharkk
--@date: 05/10/26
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
	BounceFloorSpeed: number,
	SideHitTangentDamp: number,
	KartHitboxScale: number,
	BounceMagnitudeBoost: number,
	BounceYawSpinFactor: number,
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
	-- Kart-vs-kart bounce feel. Speed-proportional rebound: the kick
	-- magnitude is the elastic impulse / mass, with BounceFloorSpeed
	-- as a minimum guarantee (see Integrator's bounce velocity block).
	--
	-- The applied velocity change at a contact = max(BFS, j/Mass)
	--   where j = -(1 + Restitution) * vRelN * (Mass * otherMass / (Mass+otherMass))
	-- For equal-mass karts this simplifies to:
	--   kick ≈ (1 + Restitution) * closingSpeed / 2
	-- so at Restitution = 0.85, a 80-stud/sec head-on returns
	-- ~74 studs/sec of bounce velocity — a real kick.
	-- Subtle bounce — the kart should feel like it FOLLOWS the road,
	-- with walls nudging it back on course, not pinging off them.
	-- Energy-losing reflection: (1 + R) * boost = 1.3 * 0.5 = 0.65,
	-- so a wall hit returns 65% of the approach speed as outward
	-- push, then preserves tangent for forward motion. Net effect:
	-- glancing hits scrape, head-on hits get a soft rebound, no
	-- pinball.
	-- Middle ground: bounce is felt, but speed cap and yaw snap keep
	-- it from snowballing. (1 + R) * boost = 1.5 * 0.9 = 1.35 — a 50
	-- stud/sec hit returns ~67 of outward push, then preTickVel cap
	-- prevents the kart ever leaving with more speed than it came in.
	Restitution = 0.5,
	ImpulseMagnitudeCap = 3000,
	MaxSeparationPush = 2.5,
	BounceStunTicks = 5,
	BounceFloorSpeed = 7,
	-- Mild tangent friction on the bounce. Below 0.1 = barely
	-- noticeable, just enough to bleed off corner-clipping speed.
	SideHitTangentDamp = 0.08,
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
}

local Net: Net = {
	FixedDt = 1 / 60,
}

return table.freeze({
	World = table.freeze(World),
	Net = table.freeze(Net),
})
