--!strict
--@title: SurfaceQuery
--@author: wharkk
--@date: 04/29/26
--[[@description:
	Downward ground sampling under the kart. Two-point + look-ahead sampling
	for smooth ground following:
	  * front ray at (kart center) + yaw-forward × halfLength × 0.7
	  * back ray  at (kart center) - yaw-forward × halfLength × 0.7
	  * front ray origin is also shifted forward by velocity × dt × 0.5 so
	    the kart anticipates upcoming surface changes by half a tick — gives
	    a smoother feel on ramps and seams without a noticeable lead.
	The returned groundY / groundNormal are weighted blends of the two
	results. Surface metadata (boost / off-road attributes) reads from
	whichever instance the back ray hit, since the back of the kart is what
	defines "what the kart is currently driving on" for boost purposes.
]]

local Types = require(script.Parent.Types)
local KartConfigs = require(script.Parent.KartConfigs)

local LOOK_AHEAD_TICKS = 0.5  -- portion of one fixedDt to lead the front ray
local FRONT_BACK_RATIO = 0.7  -- where along the body each ray fires
                              --   1.0 = at body edges; 0.7 = inside the edges
                              --   so wheels-off-edge doesn't lose ground hit

local SurfaceQuery = {}

local function emptySurface(): Types.SurfaceInfo
	return {
		onGround = false,
		groundY = nil,
		groundNormal = nil,
		instance = nil,
		isOffRoad = false,
		speedMult = 1,
		accelMult = 1,
		surfaceName = nil,
		boostHit = false,
		boostPower = 0,
		boostDuration = 0,
	}
end

local function forwardFromYaw(yaw: number): Vector3
	return Vector3.new(-math.cos(yaw), 0, math.sin(yaw))
end

-- Single downward raycast. Returns the hit (Vector3 position, Vector3 normal,
-- Instance) or nil for each component.
local function probe(origin: Vector3, probeLen: number, rcParams: RaycastParams)
	return workspace:Raycast(origin, Vector3.new(0, -probeLen, 0), rcParams)
end

function SurfaceQuery.sample(
	rootPosition: Vector3,
	yaw: number,
	velocity: number,
	velDirAngle: number,
	stats: KartConfigs.Stats,
	rcParams: RaycastParams
): Types.SurfaceInfo
	local halfLength = stats.KartHalfLength * FRONT_BACK_RATIO
	local fwd = forwardFromYaw(yaw)
	local motionDir = forwardFromYaw(velDirAngle)
	-- Front position with half-tick look-ahead so the kart anticipates
	-- terrain changes slightly before reaching them (smoother ramps).
	local lookAhead = velocity * stats.FixedDt * LOOK_AHEAD_TICKS
	local frontPos = rootPosition + fwd * halfLength + motionDir * lookAhead
	local backPos = rootPosition - fwd * halfLength

	local startY = stats.KartHalfHeight
	local probeLen = stats.KartHalfHeight * 2 + stats.GroundProbeExtra

	local frontHit = probe(frontPos + Vector3.new(0, startY, 0), probeLen, rcParams)
	local backHit = probe(backPos + Vector3.new(0, startY, 0), probeLen, rcParams)

	-- Both miss → fully airborne, no ground info.
	if not frontHit and not backHit then
		return emptySurface()
	end

	-- One hits, one misses (kart partially over an edge). Use the hit one.
	local groundY: number
	local groundNormal: Vector3
	local instance: BasePart
	if frontHit and not backHit then
		groundY = frontHit.Position.Y
		groundNormal = frontHit.Normal
		instance = frontHit.Instance
	elseif backHit and not frontHit then
		groundY = backHit.Position.Y
		groundNormal = backHit.Normal
		instance = backHit.Instance
	else
		-- Both hit: average. This is the main smoothness gain — a bump
		-- under one ray gets averaged with the floor under the other, so
		-- the kart's Y doesn't spike on every nub. The averaged normal
		-- gives a usable slope even across mesh seams.
		assert(frontHit and backHit, "unreachable")
		groundY = (frontHit.Position.Y + backHit.Position.Y) * 0.5
		groundNormal = (frontHit.Normal + backHit.Normal).Unit
		-- Back instance defines "what we're on" for boost / off-road
		-- attribute purposes; the back of the kart is where the wheels are
		-- visually grounded by the time we're querying.
		instance = backHit.Instance
	end

	local restingY = groundY + stats.RestingYOffset
	local touching = (rootPosition.Y - restingY) <= stats.GroundContactEpsilon

	local offRoad = instance:GetAttribute("OffRoad") == true
	local speedAttr = instance:GetAttribute("SpeedMultiplier")
	local accelAttr = instance:GetAttribute("AccelMultiplier")
	local boostPowerAttr = instance:GetAttribute("BoostPower")
	local boostDurAttr = instance:GetAttribute("BoostDuration")

	local speedMult = if typeof(speedAttr) == "number"
		then speedAttr
		elseif offRoad then stats.DefaultOffRoadSpeedMult
		else 1
	local accelMult = if typeof(accelAttr) == "number"
		then accelAttr
		elseif offRoad then stats.DefaultOffRoadAccelMult
		else 1

	local boostPower = if typeof(boostPowerAttr) == "number" then boostPowerAttr else 0
	local boostDuration = if typeof(boostDurAttr) == "number" then boostDurAttr else 1

	return {
		onGround = touching,
		groundY = groundY,
		groundNormal = groundNormal,
		instance = instance,
		isOffRoad = offRoad,
		speedMult = speedMult,
		accelMult = accelMult,
		surfaceName = instance.Name,
		boostHit = boostPower > 0,
		boostPower = boostPower,
		boostDuration = boostDuration,
	}
end

return SurfaceQuery
