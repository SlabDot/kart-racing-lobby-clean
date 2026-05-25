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
	Restitution = 0.7, 
	ImpulseMagnitudeCap = 200, 
	MaxSeparationPush = 2.5, 
	BounceStunTicks = 80, 
	BounceFloorSpeed = 16, 
	SideHitTangentDamp = 0.3,
}

local Net: Net = {
	FixedDt = 1 / 60,
}

return table.freeze({
	World = table.freeze(World),
	Net = table.freeze(Net),
})
