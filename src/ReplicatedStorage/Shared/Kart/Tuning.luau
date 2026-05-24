--!strict
--@title: Tuning
--@author: wharkk
--@date: 05/10/26
--[[@description:
	Shared world physics and netcode constants. Not per-kart. These
	values must be identical between server and client and across
	every kart entry in KartConfigs, because they govern the
	simulation clock and the rollback/lag-offset machinery.

	World holds the physics constants the integrator and surface
	query share regardless of which kart is rolling on top of them
	(Gravity, off-road defaults, wall-overlap loop bounds, ground
	probe geometry).

	Net holds the tick / netcode infra constants. FixedDt differing
	between client and server breaks the rollback ring; the others
	break the lag-offset calibrator.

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
	SnapshotEveryNTicks: number,
	InputBufferSize: number,
	JitterBufferTicks: number,
	RttUpdateIntervalSeconds: number,
	LagOffsetMaxStepPerUpdate: number,
	LagOffsetHysteresisTicks: number,
	StallFreezeWindowTicks: number,
	LagOffsetMaxTicks: number,
	ClientTickLead: number,
}

export type Reconcile = {
	SmallPositionError: number,
	LargePositionError: number,
	SmallYawError: number,
	LargeYawError: number,
	SmallVelocityError: number,
	SmallVelocityDirError: number,
	RenderOffsetTau: number,
	RenderOffsetTauSlow: number,
}

export type Inactivity = {
	TimeoutSeconds: number,
	LowSpeed: number,
	InputEpsilon: number,
}

local World: World = {
	Gravity = 80,
	-- MinRampAngle is the threshold for the air-branch ramp launch
	-- (upward verticalVel when leaving ground on a sloped surface). 5° was
	-- so low that any bumpy road triggered launches and the kart felt like
	-- it was teleporting upward. Raised to 15° = real ramps still launch,
	-- bumps don't.
	MinRampAngle = math.rad(15),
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
	-- 0.5 × 10 = 5 studs is enough to clear typical embedded contacts
	-- (post-collision penetration, slope-seam compresses, sparse meshes) in
	-- one tick. If the kart still can't escape, the integrator now commits
	-- the partially-pushed position rather than reverting, so the kart works
	-- its way out over a few ticks instead of permanently sticking.
	WallOverlapPushDistance = 0.5,
	WallOverlapMaxIterations = 10,
	Restitution = 0.7, 
	ImpulseMagnitudeCap = 200, 
	MaxSeparationPush = 2.5, 
	BounceStunTicks = 80, 
	BounceFloorSpeed = 16, 
	SideHitTangentDamp = 0.3,
}

local Net: Net = {
	FixedDt = 1 / 60,
	SnapshotEveryNTicks = 2,
	InputBufferSize = 180,
	JitterBufferTicks = 8,
	RttUpdateIntervalSeconds = 1.0,
	LagOffsetMaxStepPerUpdate = 1,
	LagOffsetHysteresisTicks = 4,
	StallFreezeWindowTicks = 30,
	LagOffsetMaxTicks = 120,
	-- Tick lead the client starts at relative to the server's tick on spawn.
	-- Server writes raw serverTick to the kart's ServerTick attribute; client
	-- reads it once at attach and adds this lead so its first input lands far
	-- enough ahead of the server to survive normal RemoteEvent batching/jitter.
	ClientTickLead = 8,
}

local Reconcile: Reconcile = {
	SmallPositionError = 0.35,
	LargePositionError = 8,
	SmallYawError = math.rad(1.0),
	LargeYawError = math.rad(30),
	SmallVelocityError = 2.0,
	SmallVelocityDirError = math.rad(2.0),
	RenderOffsetTau = 0.035,
	RenderOffsetTauSlow = 0.09,
}

local Inactivity: Inactivity = {
	TimeoutSeconds = 5,
	LowSpeed = 1.5,
	InputEpsilon = 0.05,
}

return table.freeze({
	DEBUG_KART_NET = false,
	World = table.freeze(World),
	Net = table.freeze(Net),
	Reconcile = table.freeze(Reconcile),
	Inactivity = table.freeze(Inactivity),
})
