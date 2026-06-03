--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: SurfaceFollow
--[[
	4-wheel ground sampling. One downward raycast at each of the kart's
	wheel positions (FL, FR, BL, BR, yaw-rotated). Returns:

	  groundY: average Y of the 4 hits — kart's body center sits there
	    (plus RestingYOffset).
	  groundNormal: plane normal through the 4 hit points, captures both
	    pitch (front-back) and roll (left-right) as one rotation.

	No clamping, no scaling, no lift compensation. The kart's body
	tilted to this normal at this Y has its 4 wheels on the 4 sampled
	ground points by construction. If the road is too steep visually,
	the road is too steep — not a problem for the math.

	Smoothing of the resulting renderNormal / renderY is the render
	layer's job (OwnKartView). That's where time-domain smoothing
	belongs; here we just report what we sampled this tick.

	Per-hit dispatch for the fallback (some rays missed) — when we
	don't have a full 4-point plane, we use a single hit's normal,
	substituting part.CFrame.UpVector if the part is RoadSurface-tagged
	(smooths across tessellated mesh hulls).
]]

local CollectionService = game:GetService("CollectionService")

local Types = require(script.Parent.Parent.Types)
local KartConfigs = require(script.Parent.Parent.KartConfigs)
local SurfaceMaterials = require(script.Parent.SurfaceMaterials)
local MathUtil = require(script.Parent.Parent.MathUtil)

local ROAD_SURFACE_TAG = "RoadSurface"

-- Wheel raycast offset as a fraction of body half-extent. 0.7 is the
-- old wheel-inset convention so a wheel hanging off an edge still hits
-- something.
local WHEEL_RATIO = 0.7

local SurfaceFollow = {}

local function emptySurface(): Types.SurfaceInfo
	return {
		onGround = false,
		groundY = nil,
		groundNormal = nil,
		instance = nil,
		speedMult = 1,
		accelMult = 1,
		frictionMult = 1,
		surfaceName = nil,
		boostHit = false,
		boostPower = 0,
		boostDuration = 0,
	}
end

local forwardFromYaw = MathUtil.forwardFromYaw

function SurfaceFollow.sample(
	rootPosition: Vector3,
	yaw: number,
	velocity: number,
	velDirAngle: number,
	stats: KartConfigs.Stats,
	rcParams: RaycastParams
): Types.SurfaceInfo
	-- Ray origin sits above the kart so we can probe ground that may be
	-- ABOVE the current rootPosition.Y too — important for the spectator
	-- path, where renderPos extrapolates ~5 studs forward in XZ but
	-- keeps the broadcasted Y. On an ascending ramp, the ground at the
	-- extrapolated XZ is higher than the broadcasted Y; with a low ray
	-- origin, all 4 rays start *below* the actual ground there, miss,
	-- and groundNormal defaults to yAxis → spectator's chassis tilt
	-- visibly resets to flat.
	--
	-- 15 stud headroom covers ~70° slopes at 5-stud extrapolation
	-- (5 * tan(70°) = 13.7) while staying small enough that low
	-- overpasses / bridges 15+ studs above the road still work.
	local START_Y = 15
	local startY = START_Y
	local probeLen = START_Y + stats.GroundProbeExtra
	local fwd = forwardFromYaw(yaw)
	local rightDir = Vector3.new(fwd.Z, 0, -fwd.X)
	local halfL = stats.KartHalfLength * WHEEL_RATIO
	local halfW = stats.KartHalfWidth * WHEEL_RATIO
	local down = Vector3.new(0, -probeLen, 0)

	-- Forward look-ahead on ground sampling — sample the ground at
	-- where the kart WILL be next tick, not where it currently is, so
	-- on continuous climbs / descents the Y matches the kart's actual
	-- forward position when rendered.
	local LOOK_AHEAD_TICKS = 1.0
	local motionDir = forwardFromYaw(velDirAngle)
	local lookAhead = velocity * stats.FixedDt * LOOK_AHEAD_TICKS
	local lookOffset = motionDir * lookAhead

	local function castAt(p: Vector3): RaycastResult?
		local o = Vector3.new(p.X, rootPosition.Y + startY, p.Z)
		return workspace:Raycast(o, down, rcParams)
	end

	local flH = castAt(rootPosition + lookOffset + fwd * halfL - rightDir * halfW)
	local frH = castAt(rootPosition + lookOffset + fwd * halfL + rightDir * halfW)
	local blH = castAt(rootPosition + lookOffset - fwd * halfL - rightDir * halfW)
	local brH = castAt(rootPosition + lookOffset - fwd * halfL + rightDir * halfW)

	-- Average available hits for body Y. Airborne = all 4 miss.
	local sumY, count = 0, 0
	local lastHit: RaycastResult? = nil
	for _, h in { flH, frH, blH, brH } :: { RaycastResult? } do
		if h then
			sumY += h.Position.Y
			count += 1
			lastHit = h
		end
	end
	if count == 0 then return emptySurface() end
	local groundY = sumY / count

	-- Plane normal: with all 4 hits, take cross of the two diagonals.
	-- The kart's body tilted to this normal has its wheels on the 4
	-- sampled points exactly. Diagonals cancel hull-tessellation noise
	-- better than adjacent-edge cross products.
	local groundNormal: Vector3
	if flH and frH and blH and brH then
		local d1 = frH.Position - blH.Position
		local d2 = flH.Position - brH.Position
		local n = d2:Cross(d1)
		if n.Y < 0 then n = -n end
		groundNormal = if n.Magnitude > 1e-3 then n.Unit else Vector3.yAxis
	elseif lastHit then
		-- Partial sample: one hit's normal, optionally smoothed by tag.
		local part = lastHit.Instance
		local up = part and part.CFrame.UpVector
		if part and CollectionService:HasTag(part, ROAD_SURFACE_TAG)
			and up and up.Y > 0.1
		then
			groundNormal = up
		else
			groundNormal = lastHit.Normal
		end
	else
		groundNormal = Vector3.yAxis
	end

	-- Surface metadata: prefer a back-wheel hit so "what we're driving
	-- on" matches a wheel that's still planted during transitions.
	local metaHit: RaycastResult = (blH or brH or flH or frH) :: RaycastResult
	local instance = metaHit.Instance

	local restingY = groundY + stats.RestingYOffset
	local touching = (rootPosition.Y - restingY) <= stats.GroundContactEpsilon

	local offRoad = instance:GetAttribute("OffRoad") == true
	local speedAttr = instance:GetAttribute("SpeedMultiplier")
	local accelAttr = instance:GetAttribute("AccelMultiplier")
	local boostPowerAttr = instance:GetAttribute("BoostPower")
	local boostDurAttr = instance:GetAttribute("BoostDuration")

	-- Named-material multipliers (from the "Material" attribute / RoadSurface tag /
	-- terrain enum). An explicit SpeedMultiplier/AccelMultiplier number still wins
	-- as a manual override; then the material; then legacy OffRoad; then the default
	-- (DEFAULT_SPEED = 0.8, so untagged ground is a bit slow and you want the road).
	local mat = SurfaceMaterials.resolve(instance, metaHit.Material)
	local speedMult = if typeof(speedAttr) == "number"
		then speedAttr
		elseif mat then mat.speed
		elseif offRoad then stats.DefaultOffRoadSpeedMult
		else SurfaceMaterials.DEFAULT_SPEED
	local accelMult = if typeof(accelAttr) == "number"
		then accelAttr
		elseif mat then mat.accel
		elseif offRoad then stats.DefaultOffRoadAccelMult
		else SurfaceMaterials.DEFAULT_ACCEL
	local frictionMult = if mat then mat.friction else SurfaceMaterials.DEFAULT_FRICTION

	local boostPower = if typeof(boostPowerAttr) == "number" then boostPowerAttr else 0
	local boostDuration = if typeof(boostDurAttr) == "number" then boostDurAttr else 1

	return {
		onGround = touching,
		groundY = groundY,
		groundNormal = groundNormal,
		instance = instance,
		speedMult = speedMult,
		accelMult = accelMult,
		frictionMult = frictionMult,
		surfaceName = instance.Name,
		boostHit = boostPower > 0,
		boostPower = boostPower,
		boostDuration = boostDuration,
	}
end

return SurfaceFollow
