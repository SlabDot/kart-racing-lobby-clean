--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: SurfaceFollow
--[[@description:
	4-wheel ground sampling: one downward raycast at each wheel (FL, FR, BL, BR,
	yaw-rotated). Returns groundY (average of the 4 hits; body center sits there +
	RestingYOffset) and groundNormal (plane through the 4 hit points, capturing
	pitch + roll). Time-domain smoothing is the render layer's job (OwnKartView).
	Fallback when some rays miss: a single hit's normal, substituting
	part.CFrame.UpVector for RoadSurface-tagged parts (smooths tessellated hulls).
]]

local CollectionService = game:GetService("CollectionService")

local Types = require(script.Parent.Parent.Types)
local KartConfigs = require(script.Parent.Parent.KartConfigs)
local SurfaceMaterials = require(script.Parent.SurfaceMaterials)
local MathUtil = require(script.Parent.Parent.MathUtil)

local ROAD_SURFACE_TAG = "RoadSurface"

-- Wheel raycast offset as a fraction of body half-extent (inset so a wheel
-- hanging off an edge still hits something).
local WHEEL_RATIO = 0.7

local SurfaceFollow = {}

local function emptySurface(): Types.SurfaceInfo
	return {
		onGround = false,
		groundY = nil,
		groundNormal = nil,
		footprintGroundY = nil,
		predictedGroundY = nil,
		partialHit = false,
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
	rcParams: RaycastParams,
	sizeScale: number?
): Types.SurfaceInfo
	-- Ray origin sits above the kart so we can probe ground ABOVE the current
	-- rootPosition.Y — important for spectators, where renderPos extrapolates
	-- forward in XZ but keeps the broadcasted Y. On an ascending ramp a low origin
	-- would start all 4 rays below the actual ground, miss, and reset chassis tilt
	-- to flat. 15 studs covers ~70° slopes at 5-stud extrapolation while staying
	-- below low overpasses / bridges.
	local START_Y = 15
	local startY = START_Y
	local probeLen = START_Y + stats.GroundProbeExtra
	local fwd = forwardFromYaw(yaw)
	local rightDir = Vector3.new(fwd.Z, 0, -fwd.X)
	local halfL = stats.KartHalfLength * WHEEL_RATIO
	local halfW = stats.KartHalfWidth * WHEEL_RATIO
	local down = Vector3.new(0, -probeLen, 0)

	-- Look-ahead: sample where the kart WILL be next tick so on continuous
	-- climbs/descents the rendered Y matches its forward position.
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

	-- Plane normal: with all 4 hits, cross the two diagonals (cancels
	-- hull-tessellation noise better than adjacent-edge cross products).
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

	-- Scale the resting height by the kart's hitbox scale (GiantMode/MiniMode), or
	-- the contact test strands a scaled kart: a giant rests at RestingYOffset*scale
	-- but an unscaled restingY puts it ~0.8*RestingYOffset above contact, past the
	-- epsilon, so onGround never fires and it can't re-ground after going airborne.
	local restingY = groundY + stats.RestingYOffset * (sizeScale or 1)
	local touching = (rootPosition.Y - restingY) <= stats.GroundContactEpsilon

	local offRoad = instance:GetAttribute("OffRoad") == true
	local speedAttr = instance:GetAttribute("SpeedMultiplier")
	local accelAttr = instance:GetAttribute("AccelMultiplier")
	local boostPowerAttr = instance:GetAttribute("BoostPower")
	local boostDurAttr = instance:GetAttribute("BoostDuration")

	-- Multiplier precedence: explicit SpeedMultiplier/AccelMultiplier attribute >
	-- named material > legacy OffRoad > SurfaceMaterials default.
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

-- Resolve a surface part's gameplay multipliers. Extracted so sampleSuspension
-- shares the exact resolution legacy sample() does. Returns defaults for nil
-- instance (e.g. all wheels in the hold window with no live hit this tick).
local function resolveMeta(instance: Instance?, hitMaterial: Enum.Material?, stats: KartConfigs.Stats)
	if not instance then
		return SurfaceMaterials.DEFAULT_SPEED, SurfaceMaterials.DEFAULT_ACCEL, SurfaceMaterials.DEFAULT_FRICTION, 0, 1
	end
	local offRoad = instance:GetAttribute("OffRoad") == true
	local speedAttr = instance:GetAttribute("SpeedMultiplier")
	local accelAttr = instance:GetAttribute("AccelMultiplier")
	local boostPowerAttr = instance:GetAttribute("BoostPower")
	local boostDurAttr = instance:GetAttribute("BoostDuration")
	local mat = SurfaceMaterials.resolve(instance, hitMaterial)
	local speedMult = if typeof(speedAttr) == "number" then speedAttr
		elseif mat then mat.speed
		elseif offRoad then stats.DefaultOffRoadSpeedMult
		else SurfaceMaterials.DEFAULT_SPEED
	local accelMult = if typeof(accelAttr) == "number" then accelAttr
		elseif mat then mat.accel
		elseif offRoad then stats.DefaultOffRoadAccelMult
		else SurfaceMaterials.DEFAULT_ACCEL
	local frictionMult = if mat then mat.friction else SurfaceMaterials.DEFAULT_FRICTION
	local boostPower = if typeof(boostPowerAttr) == "number" then boostPowerAttr else 0
	local boostDuration = if typeof(boostDurAttr) == "number" then boostDurAttr else 1
	return speedMult, accelMult, frictionMult, boostPower, boostDuration
end

-- Count-stable 4-wheel ground sample for the sim-suspension path (Kart_SimSusp).
-- Differences vs sample():
--   * Rays cast at the CURRENT XZ (no look-ahead) -> stable footprintGroundY, so
--     cresting can't flick the kart airborne.
--   * Per-wheel last-good cache (wheelY/wheelHoldTicks) holds a missing wheel's
--     height up to WheelHoldMaxTicks, so a 4->3 hit-count transition doesn't step Y.
--   * Plane normal built only from corners CURRENTLY hitting; 2 live -> partialHit
--     + nil normal so the caller holds its previous smoothNormal.
--   * onGround tested against the current footprint, not the look-ahead.
-- Caller (driver Tick.run) owns and passes the cache; stateless callers pass nil.
function SurfaceFollow.sampleSuspension(
	rootPosition: Vector3,
	yaw: number,
	velocity: number,
	velDirAngle: number,
	stats: KartConfigs.Stats,
	rcParams: RaycastParams,
	wheelY: { number }?,
	wheelHoldTicks: { number }?,
	sizeScale: number?
): Types.SurfaceInfo
	local START_Y = 15
	local probeLen = START_Y + stats.GroundProbeExtra
	local fwd = forwardFromYaw(yaw)
	local rightDir = Vector3.new(fwd.Z, 0, -fwd.X)
	local halfL = stats.KartHalfLength * WHEEL_RATIO
	local halfW = stats.KartHalfWidth * WHEEL_RATIO
	local down = Vector3.new(0, -probeLen, 0)

	-- FL, FR, BL, BR — indices match wheelY[1..4].
	local offsets = {
		fwd * halfL - rightDir * halfW,
		fwd * halfL + rightDir * halfW,
		-fwd * halfL - rightDir * halfW,
		-fwd * halfL + rightDir * halfW,
	}

	local function castAt(p: Vector3): RaycastResult?
		local o = Vector3.new(p.X, rootPosition.Y + START_Y, p.Z)
		return workspace:Raycast(o, down, rcParams)
	end

	local holdMax = stats.WheelHoldMaxTicks
	local liveHits: { RaycastResult? } = { nil, nil, nil, nil }
	local livePos: { Vector3? } = { nil, nil, nil, nil }
	local sumY, count = 0, 0
	for i = 1, 4 do
		local hit = castAt(rootPosition + offsets[i])
		local usableY: number? = nil
		if hit then
			liveHits[i] = hit
			livePos[i] = hit.Position
			usableY = hit.Position.Y
			if wheelY then wheelY[i] = hit.Position.Y end
			if wheelHoldTicks then wheelHoldTicks[i] = 0 end
		elseif wheelY and wheelHoldTicks then
			wheelHoldTicks[i] = (wheelHoldTicks[i] or 0) + 1
			if wheelHoldTicks[i] <= holdMax then
				usableY = wheelY[i]  -- hold the last-good height
			end
		end
		if usableY ~= nil then
			sumY += usableY
			count += 1
		end
	end

	if count == 0 then
		return emptySurface()
	end
	local footprintGroundY = sumY / count

	-- Predicted ground at the clamped look-ahead (slope/pitch hint only, not the
	-- contact test; clamped so a fast straight doesn't sample meters ahead).
	local motionDir = forwardFromYaw(velDirAngle)
	local lookAhead = math.min(velocity * stats.FixedDt, 6)
	local predHit = castAt(rootPosition + motionDir * lookAhead)
	local predictedGroundY: number? = if predHit then predHit.Position.Y else nil

	-- Plane normal from corners CURRENTLY hitting only.
	local liveCount = 0
	for i = 1, 4 do
		if liveHits[i] then liveCount += 1 end
	end
	local groundNormal: Vector3? = nil
	local partialHit = false
	if liveCount >= 4 then
		local d1 = (livePos[2] :: Vector3) - (livePos[3] :: Vector3) -- FR - BL
		local d2 = (livePos[1] :: Vector3) - (livePos[4] :: Vector3) -- FL - BR
		local n = d2:Cross(d1)
		if n.Y < 0 then n = -n end
		groundNormal = if n.Magnitude > 1e-3 then n.Unit else nil
	elseif liveCount == 3 then
		local pts: { Vector3 } = {}
		for i = 1, 4 do
			if livePos[i] then table.insert(pts, livePos[i] :: Vector3) end
		end
		local n = (pts[2] - pts[1]):Cross(pts[3] - pts[1])
		if n.Y < 0 then n = -n end
		groundNormal = if n.Magnitude > 1e-3 then n.Unit else nil
	elseif liveCount == 2 then
		partialHit = true -- unreliable plane; caller holds previous smoothNormal
	end

	-- Touch test against the CURRENT footprint (not look-ahead) so a crest/ledge
	-- stays grounded until the wheels actually leave it. Resting height scales with
	-- the kart's hitbox (GiantMode/MiniMode) so a scaled kart can still re-ground.
	local restingY = footprintGroundY + stats.RestingYOffset * (sizeScale or 1)
	local touching = (rootPosition.Y - restingY) <= stats.GroundContactEpsilon

	-- Surface metadata: prefer a live back-wheel hit; nil if all corners are held.
	local metaHit = (liveHits[3] or liveHits[4] or liveHits[1] or liveHits[2]) :: RaycastResult?
	local instance = if metaHit then metaHit.Instance else nil
	local speedMult, accelMult, frictionMult, boostPower, boostDuration =
		resolveMeta(instance, if metaHit then metaHit.Material else nil, stats)

	return {
		onGround = touching,
		groundY = footprintGroundY,
		footprintGroundY = footprintGroundY,
		predictedGroundY = predictedGroundY,
		partialHit = partialHit,
		groundNormal = groundNormal,
		instance = instance,
		speedMult = speedMult,
		accelMult = accelMult,
		frictionMult = frictionMult,
		surfaceName = if instance then instance.Name else nil,
		boostHit = boostPower > 0,
		boostPower = boostPower,
		boostDuration = boostDuration,
	}
end

return SurfaceFollow
