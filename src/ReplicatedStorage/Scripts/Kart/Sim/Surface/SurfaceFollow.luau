--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: SurfaceFollow
--[[@description:
	4-wheel ground sampling: a downward raycast at each yaw-rotated wheel. Returns
	groundY (average of the hits; body center sits there + RestingYOffset) and
	groundNormal (plane through the 4 hit points). When some rays miss, falls back to
	a single hit's normal (UpVector for RoadSurface-tagged parts).
]]

local Types = require(script.Parent.Parent.Parent.Types)
local KartConfigs = require(script.Parent.Parent.Parent.Config.KartConfigs)
local SurfaceMaterials = require(script.Parent.SurfaceMaterials)
local MathUtil = require(script.Parent.Parent.Parent.Util.MathUtil)
local WallClassify = require(script.Parent.Parent.Wall.WallClassify)
local SimViz = require(script.Parent.Parent.Wall.SimViz)

-- Wheel raycast offset as a fraction of body half-extent (inset so a wheel
-- hanging off an edge still hits something).
local WHEEL_RATIO = 0.7

-- Obstacle ride-up runs only on roughly-flat ground (normal.Y above this ≈ slope
-- under ~32°). It's a flat-track feature (crates on the road); on a steep ramp the
-- plane fit divides by a tiny normal.Y, amplifying surface noise into a phantom
-- "obstacle" and popping the kart. Ramps are already a known slope -- skip it there.
local OBSTACLE_MIN_GROUND_NY = 0.85
-- An obstacle sample only counts if the surface it hit has a near-flat TOP (a crate/curb/step you
-- mount and rest on). A tilted-but-walkable normal is the ramp itself continuing ahead -- drivable
-- ground, not a prop -- so it's ignored (else the forward sample false-fires at a ramp base/entry,
-- reddening the dots and popping the footprint up onto "nothing").
local OBSTACLE_FLAT_TOP_NY = 0.98
-- Reach-reference bootstrap: the 4 rays are treated as ONE continuous surface only if the plane
-- fitted through them is drivable and every hit's own normal sits within ~20 deg of that fit.
local SURFACE_CONSENSUS_DOT = math.cos(math.rad(20))
local SURFACE_CONSENSUS_MIN_NY = 0.2
-- Static labels for the obstacle samples (Center/Front/Back/Left/Right) so the debug log can name a
-- red dot without allocating a per-tick table of {name, offset} pairs.
local OBSTACLE_NAMES = { "C", "F", "B", "L", "R" }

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

-- A down-ray hit landing this far above the chassis center is suspect: normal
-- driving keeps ground below center, only steep ramps put a wheel above it.
local SUSPECT_HIT_ABOVE = 0.5

-- How closely a surface past the reach floor must match the one we're on to count as the SAME
-- road continuing downward (see the continuity branch). ~40 deg: a road that steepens hard still
-- reads as road, a wall face or an unrelated floor below a ledge does not.
local ROAD_CONTINUITY_DOT = math.cos(math.rad(40))

-- Occlusion ray height for the LOW ramp-side case: cast this far above the chassis's
-- GROUND level (not its center) so a short side wall sitting entirely below center is
-- still intersected. Low enough to catch ~1-stud sides, above ground-seam noise.
local OCCLUSION_LOW_RAY_HEIGHT = 1.0

-- One wheel down-cast with ceiling validation. The ray origin sits startY studs
-- above the kart, so under an overpass/barrier the origin can end up ABOVE the
-- overhead part and the ray hits its TOP — the kart then snaps up onto it. When
-- a hit lands above the chassis, an up-cast from chassis height checks for solid
-- geometry in between; if found, re-cast from just below it to sample the real
-- floor. Steep ramps keep their hit (the up-cast starts inside the ramp, which
-- raycasts don't report, so nothing registers in between).
local function castGroundRay(
	x: number,
	z: number,
	rootPosition: Vector3,
	startY: number,
	probeLen: number,
	stepCeilY: number,
	rcParams: RaycastParams
): RaycastResult?
	local rootY = rootPosition.Y
	local ray = WallClassify.rayPastKarts
	local hit = ray(Vector3.new(x, rootY + startY, z), Vector3.new(0, -probeLen, 0), rcParams)
	if hit and hit.Position.Y > rootY + SUSPECT_HIT_ABOVE then
		local upHit = ray(Vector3.new(x, rootY, z), Vector3.new(0, startY, 0), rcParams)
		if upHit and upHit.Position.Y < hit.Position.Y then
			local newOriginY = upHit.Position.Y - 0.05
			local bottomY = rootY + startY - probeLen
			hit = ray(Vector3.new(x, newOriginY, z), Vector3.new(0, bottomY - newOriginY, 0), rcParams)
		end
	end
	-- Wall-top rejection: a wheel that found ground above the chassis must be reachable
	-- without crossing a wall face. A horizontal ray from the chassis toward the wheel
	-- column that hits a wall-angle surface first means the "ground" is the TOP of
	-- something the kart is nosing into, not a floor to snap onto. Two cases:
	--   * TALL (hit > stepCeilY): a barrier/overpass TOP -- reject any wall (probe at
	--     chassis center to catch elevated faces). Blending such hits pumps groundY and
	--     tilts the plane hard side-to-side (the flip/pogo-on-barriers bug).
	--   * LOW (hit only just above chassis): mounting a RAMP from its SIDE, where the
	--     side wall is under STEP_CLIMB_HEIGHT so the wall sweep never saw it. Reject
	--     only a ramp's own wall face (side/back) -- probe near the chassis GROUND so a
	--     short side wall isn't skimmed over. A NON-ramp low curb is left climbable (the
	--     climb band's whole job), and a ramp's FRONT is a slope (not a wall normal) so
	--     head-on entry always survives.
	if hit then
		local aboveStep = hit.Position.Y > stepCeilY
		local suspectLow = (not aboveStep) and hit.Position.Y > rootY + SUSPECT_HIT_ABOVE
		if aboveStep or suspectLow then
			local dx, dz = x - rootPosition.X, z - rootPosition.Z
			if dx * dx + dz * dz > 1e-6 then
				local occlY = if aboveStep
					then rootY
					else (stepCeilY - WallClassify.stepClimbHeight() - 0.1) + OCCLUSION_LOW_RAY_HEIGHT
				local occl = ray(Vector3.new(rootPosition.X, occlY, rootPosition.Z), Vector3.new(dx, 0, dz), rcParams)
				-- Reachability: reject the snap if a WALL face lies between chassis and wheel.
				-- Tag-free -- a ramp FRONT is a slope (classify "drive") so head-on entry passes;
				-- a ramp SIDE / a barrier is a wall so a sideways or over-the-top mount is refused.
				if occl and WallClassify.isWall(occl.Normal, occl.Instance) then
					return nil
				end
			end
		end
	end
	return hit
end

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
	-- to flat. 15 studs covers ~70° slopes at 5-stud extrapolation; overhead parts
	-- inside that band are handled by castGroundRay's ceiling validation.
	local START_Y = 15
	local startY = START_Y
	local probeLen = START_Y + stats.GroundProbeExtra
	local fwd = forwardFromYaw(yaw)
	local rightDir = Vector3.new(fwd.Z, 0, -fwd.X)
	local halfL = stats.KartHalfLength * WHEEL_RATIO
	local halfW = stats.KartHalfWidth * WHEEL_RATIO

	-- Look-ahead: sample where the kart WILL be next tick so on continuous
	-- climbs/descents the rendered Y matches its forward position.
	local LOOK_AHEAD_TICKS = 1.0
	local motionDir = forwardFromYaw(velDirAngle)
	local lookAhead = velocity * stats.FixedDt * LOOK_AHEAD_TICKS
	local lookOffset = motionDir * lookAhead

	local stepCeilY = rootPosition.Y - stats.RestingYOffset * (sizeScale or 1)
		+ WallClassify.stepClimbHeight() + 0.1
	local function castAt(p: Vector3): RaycastResult?
		return castGroundRay(p.X, p.Z, rootPosition, startY, probeLen, stepCeilY, rcParams)
	end

	local flH = castAt(rootPosition + lookOffset + fwd * halfL - rightDir * halfW)
	local frH = castAt(rootPosition + lookOffset + fwd * halfL + rightDir * halfW)
	local blH = castAt(rootPosition + lookOffset - fwd * halfL - rightDir * halfW)
	local brH = castAt(rootPosition + lookOffset - fwd * halfL + rightDir * halfW)

	-- Average available hits for body Y. Airborne = all 4 miss.
	local sumY, count = 0, 0
	local minY = math.huge
	local lastHit: RaycastResult? = nil
	for _, h in { flH, frH, blH, brH } :: { RaycastResult? } do
		if h then
			sumY += h.Position.Y
			count += 1
			lastHit = h
			if h.Position.Y < minY then minY = h.Position.Y end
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
		-- Partial sample: use the single hit's normal.
		groundNormal = lastHit.Normal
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
	local restingY = groundY + MathUtil.slopeRideOffset(stats.RestingYOffset * (sizeScale or 1), groundNormal.Y)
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
		footprintLowY = minY,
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
	sizeScale: number?,
	upNormal: Vector3?,
	rideUpObstacles: boolean?,
	-- How much of the hold budget THIS call spends, in sim ticks. The sim runs at a fixed FixedDt and
	-- passes nothing (1 call = 1 tick). A caller sampling on a render frame or a wall-clock throttle
	-- must pass elapsed/FixedDt, or WheelHoldMaxTicks silently becomes a number of FRAMES: the hold is
	-- what bridges a wheel dropping off a ramp lip, so a framerate-dependent one wobbles the body on
	-- exactly the geometry it exists for.
	holdStep: number?,
	-- How far above the body a hit may sit before it is rejected as a step/wall rather than ground.
	-- Defaults to WallClassify.stepClimbHeight() -- the SIM's rule for what a kart is allowed to drive
	-- up. A VIEW has no business enforcing that: it is not deciding whether the kart MAY climb the
	-- surface, only where the surface it is already on actually is. Applying the rule there makes the
	-- probe refuse to see a ramp and fall through to whatever is underneath it.
	stepCeilExtra: number?
): Types.SurfaceInfo
	local START_Y = 15
	local probeLen = START_Y + stats.GroundProbeExtra
	local fwd = forwardFromYaw(yaw)
	local rightDir = Vector3.new(fwd.Z, 0, -fwd.X)
	local halfL = stats.KartHalfLength * WHEEL_RATIO
	local halfW = stats.KartHalfWidth * WHEEL_RATIO

	-- FL, FR, BL, BR — indices match wheelY[1..4].
	local offsets = {
		fwd * halfL - rightDir * halfW,
		fwd * halfL + rightDir * halfW,
		-fwd * halfL - rightDir * halfW,
		-fwd * halfL + rightDir * halfW,
	}

	local stepCeilY = rootPosition.Y - stats.RestingYOffset * (sizeScale or 1)
		+ (stepCeilExtra or WallClassify.stepClimbHeight()) + 0.1
	local function castAt(p: Vector3): RaycastResult?
		return castGroundRay(p.X, p.Z, rootPosition, START_Y, probeLen, stepCeilY, rcParams)
	end

	local holdMax = stats.WheelHoldMaxTicks
	-- Clamped to one full budget: a caller returning after a long gap expires the hold exactly once
	-- rather than driving the counter arbitrarily far past it.
	local holdInc = math.clamp(holdStep or 1, 0, holdMax + 1)
	local liveHits: { RaycastResult? } = { nil, nil, nil, nil }
	local livePos: { Vector3? } = { nil, nil, nil, nil }
	-- Raw usable ground Y per wheel (live hit or held), nil on a true miss. Captured before
	-- the droop-clamp below (which edits livePos) so the per-corner spring gets the real ground.
	local wheelGroundY: { number? } = { nil, nil, nil, nil }
	local sumY, count = 0, 0
	local minY = math.huge
	-- A wheel whose ground sits more than detectReach (= Sag + GroundStickBand, see below) below its
	-- MOUNT is beyond reach, so it's read as a MISS -- exactly like a gap. This is the SINGLE edge
	-- decision; every consumer (footprint height, ground normal, onGround, the emergent suspension in
	-- GroundedStep, the Integrator stick-band) then sees ONE consistent set of on-surface wheels, so a
	-- wheel over an edge can't drag the body down or tip it. Detection reaches one stick-band PAST the
	-- spring's own maxTravel (= RestingYOffset + Sag): the extra band's wheels give ~0 spring force but
	-- keep the kart grounded through a bounce instead of pogoing airborne (see detectReach note).
	-- The mount is a corner of the TILTED body (upNormal = last tick's chassis normal), NOT the flat
	-- center: on a ramp the downhill corner sits lower, so its wheel stays in reach at ANY slope and
	-- the kart keeps tilting; over an edge the body is level so the hanging wheel still drops out.
	-- upNormal is last tick's committed pose, so there's no per-tick feedback.
	local maxDroop = stats.SuspSag
	local droopOv = workspace:GetAttribute("Kart_SuspSag")
	if typeof(droopOv) == "number" then
		maxDroop = droopOv
	end
	-- DETECTION reach is the spring droop PLUS the stick band. The spring's force range is Sag, but if
	-- detection also stopped at Sag then any bounce past Sag makes all four wheels miss at once ->
	-- footprintGroundY goes nil -> the Integrator stick-band has nothing to measure -> the kart drops
	-- airborne (vY=0) and the spring rebounds it right back = a pogo. Extending detection by the band
	-- keeps the wheels registering through a bounce so it stays GROUNDED and the spring damps it out.
	-- Wheels in the extra band give ~0 spring force (travel <= 0), so this only affects staying grounded.
	local detectReach = maxDroop + stats.GroundStickBand
	local roadFollowExtra = stats.RoadFollowExtraReach
	local roadFollowOv = workspace:GetAttribute("Kart_RoadFollowExtraReach")
	if typeof(roadFollowOv) == "number" then
		roadFollowExtra = roadFollowOv
	end
	local restOff = stats.RestingYOffset * (sizeScale or 1)
	local upN = if upNormal and upNormal.Y > 0.1 then upNormal else Vector3.yAxis

	local rawHits: { RaycastResult? } = { nil, nil, nil, nil }
	local rawCount = 0
	for i = 1, 4 do
		local h = castAt(rootPosition + offsets[i])
		rawHits[i] = h
		if h then rawCount += 1 end
	end

	-- Bootstrap the reach reference off the SURFACE when all four rays agree they are on one
	-- continuous plane. The mount heights below are measured against upN = last tick's chassis pose,
	-- which takeoff hard-resets to yAxis (AirborneStep) -- so a kart landing on a steep ramp measures
	-- corner reach against a FLAT body, its downhill corners read as out-of-reach ledges, and the
	-- 2-live path hands back a fabricated fixed lean instead of the ramp. The body then can't tilt,
	-- upN stays flat next tick, and it rides the whole slope near-level. Ramp and ledge separate
	-- cleanly here: on one continuous surface each hit's OWN normal matches the plane fitted through
	-- the four hits; over an edge the hanging wheel found unrelated floor whose normal disagrees.
	-- Only adopted when MORE tilted than the current pose, so this can never flatten a live reference.
	if rawCount == 4 and workspace:GetAttribute("Kart_SurfaceReachBootstrap") ~= false then
		local p1 = (rawHits[1] :: RaycastResult).Position
		local p2 = (rawHits[2] :: RaycastResult).Position
		local p3 = (rawHits[3] :: RaycastResult).Position
		local p4 = (rawHits[4] :: RaycastResult).Position
		local n = (p1 - p4):Cross(p2 - p3)
		if n.Y < 0 then n = -n end
		if n.Magnitude > 1e-3 then
			n = n.Unit
			local agree = n.Y > SURFACE_CONSENSUS_MIN_NY and n.Y < upN.Y
			for i = 1, 4 do
				if (rawHits[i] :: RaycastResult).Normal:Dot(n) < SURFACE_CONSENSUS_DOT then
					agree = false
					break
				end
			end
			if agree then upN = n end
		end
	end

	for i = 1, 4 do
		local off = offsets[i]
		-- Mount corner height on the tilted body plane, then how low its wheel may reach.
		local mountY = rootPosition.Y - (upN.X * off.X + upN.Z * off.Z) / upN.Y
		local reachFloor = mountY - restOff - detectReach
		local hit = rawHits[i]
		local certainDrop = false
		if hit and hit.Position.Y < reachFloor then
			-- Past the spring's reach -- but a road that STEEPENS abruptly (the underwater wave
			-- track) drops the surface past it within a tick or two at speed, every wheel reads a
			-- miss, and the kart launches off tarmac it should still be driving on. Keep the contact
			-- while the surface below is CONTINUOUS ROAD: drivable, still angled like the one we're
			-- on, and within a bounded extra reach. A cliff fails the distance bound; a wall or a
			-- floor at an unrelated angle fails the slope test. Those still drop out and fall.
			local withinReach = hit.Position.Y >= reachFloor - roadFollowExtra
			local continuous = withinReach
				and hit.Normal:Dot(upN) >= ROAD_CONTINUITY_DOT
				and WallClassify.isWalkable(hit.Normal, hit.Instance)
			if not continuous then
				-- Out of reach AND too far to be a stale-pose misread on a ramp = a drop we can be
				-- sure of. Shares roadFollowExtra so live-tuning Kart_RoadFollowExtraReach can't open
				-- a band that is neither continuous road nor a certain drop.
				certainDrop = not withinReach
				hit = nil
			end
		end
		local usableY: number? = nil
		if hit then
			liveHits[i] = hit
			livePos[i] = hit.Position
			usableY = hit.Position.Y
			if wheelY then wheelY[i] = hit.Position.Y end
			if wheelHoldTicks then wheelHoldTicks[i] = 0 end
		elseif certainDrop then
			-- The hold cache covers a one-tick seam miss, never a known drop: holding here railed the
			-- body to ground it had already left (GroundedStep's nSup>=2 branch).
			if wheelHoldTicks then wheelHoldTicks[i] = holdMax + 1 end
		elseif wheelY and wheelHoldTicks then
			wheelHoldTicks[i] = (wheelHoldTicks[i] or 0) + holdInc
			if wheelHoldTicks[i] <= holdMax then
				usableY = wheelY[i]  -- hold the last-good height
			end
		end
		wheelGroundY[i] = usableY
		if usableY ~= nil then
			sumY += usableY
			count += 1
			if usableY < minY then minY = usableY end
		end
	end

	-- (Edge/ledge handling is the max-droop reach cutoff above: an out-of-reach wheel is already a
	-- miss, so footprintGroundY here is the average of the on-surface wheels only. The old
	-- plane-relative droop CLAMP was removed -- it edited the footprint but not wheelGroundY, which
	-- re-split the two references; one mechanism keeps every consumer consistent.)

	if count == 0 then
		return emptySurface()
	end
	local footprintGroundY = sumY / count

	-- Plane normal from corners CURRENTLY hitting only.
	local liveCount = 0
	for i = 1, 4 do
		if liveHits[i] then liveCount += 1 end
	end
	-- Where the normal came from. Consumers that must not act on a fabricated value (collision
	-- volume tilt, ramp detection) can tell it from a measured plane fit; "none" means we have
	-- NO attitude information at all, which the caller must not read as "flat".
	--   plane4 | plane3 = measured    synth2 = fabricated    hold = keep previous    none = unknown
	local normalSource: string = "none"
	local groundNormal: Vector3? = nil
	local partialHit = false
	if liveCount >= 4 then
		local d1 = (livePos[2] :: Vector3) - (livePos[3] :: Vector3) -- FR - BL
		local d2 = (livePos[1] :: Vector3) - (livePos[4] :: Vector3) -- FL - BR
		local n = d2:Cross(d1)
		if n.Y < 0 then n = -n end
		groundNormal = if n.Magnitude > 1e-3 then n.Unit else nil
		normalSource = if groundNormal then "plane4" else "none"
	elseif liveCount == 3 then
		local pts: { Vector3 } = {}
		for i = 1, 4 do
			if livePos[i] then table.insert(pts, livePos[i] :: Vector3) end
		end
		local n = (pts[2] - pts[1]):Cross(pts[3] - pts[1])
		if n.Y < 0 then n = -n end
		groundNormal = if n.Magnitude > 1e-3 then n.Unit else nil
		normalSource = if groundNormal then "plane3" else "none"
	elseif liveCount == 2 then
		-- Two wheels supported, two hanging off (straddling a ledge / cresting a
		-- ridge). A plane through 2 points is underdetermined, so rather than hold
		-- the previous normal -- which leaves the kart visually flat while half off
		-- the edge -- synthesize a lean toward the unsupported pair: the horizontal
		-- component of a ground normal points toward the LOW side, so aiming it at
		-- the missing wheels rolls/pitches the chassis into the drop, matching what
		-- the 4-wheel path renders for the same slope. Diagonal support (FL+BR /
		-- FR+BL) sums to zero -> no lean direction, so hold the previous normal.
		local dx, dz = 0, 0
		for i = 1, 4 do
			if not liveHits[i] then
				dx += offsets[i].X
				dz += offsets[i].Z
			end
		end
		local dropMag = math.sqrt(dx * dx + dz * dz)
		if dropMag > 1e-3 then
			local lean = stats.TwoWheelLeanRad
			local s = math.sin(lean) / dropMag
			groundNormal = Vector3.new(dx * s, math.cos(lean), dz * s).Unit
			normalSource = "synth2"
			if workspace:GetAttribute("Kart_TiltLog") == true then
				print(string.format(
					"[TILT] 2-wheel synth: bodyLean=%.1f -> forced lean=%.1f deg (drop toward %.2f,%.2f) missing=%s%s%s%s",
					math.deg(math.acos(math.clamp(upN.Y, -1, 1))), math.deg(lean), dx, dz,
					if liveHits[1] then "" else "FL ", if liveHits[2] then "" else "FR ",
					if liveHits[3] then "" else "BL ", if liveHits[4] then "" else "BR "))
			end
		else
			partialHit = true -- diagonal support: hold previous smoothNormal
			normalSource = "hold"
		end
	end
	-- 0 or 1 live wheels: no plane, no lean direction, NO attitude information. Say so, rather than
	-- returning nil with partialHit false -- which downstream reads as "measured, and flat"
	-- (restNormalY falls back to 1). This is the frozen-on-one-wheel case.
	if liveCount < 2 then
		partialHit = true
	end

	-- Sub-climb obstacle ride-up. The wall sweep deliberately ignores anything below
	-- STEP_CLIMB_HEIGHT (curbs/seams), and the 4 corner rays can straddle a small prop
	-- entirely, so a crate sitting between the wheels would be driven straight through.
	-- Sample an inner grid; if a point pokes above the fitted wheel plane by more than
	-- ground noise, lift the whole footprint so the chassis climbs onto it and rests on
	-- top (driving off = the grid clears and the footprint springs back down). Clamped
	-- to STEP_CLIMB_HEIGHT: anything taller is a wall the sweep already blocks, not
	-- something to mount. Needs a real plane (>= 3 live corners); the synthesized
	-- 2-wheel lean isn't a measured surface, so skip it there. `rideUpObstacles = false` skips the
	-- whole grid (5 casts): it only edits footprintGroundY, which a caller that takes its height from
	-- somewhere else (a spectator drawing a replicated pose) never reads.
	if rideUpObstacles ~= false and groundNormal and liveCount >= 3 and groundNormal.Y > OBSTACLE_MIN_GROUND_NY then
		local cx, cy, cz, cn = 0, 0, 0, 0
		for i = 1, 4 do
			if livePos[i] then
				local p = livePos[i] :: Vector3
				cx += p.X; cy += p.Y; cz += p.Z; cn += 1
			end
		end
		cx /= cn; cy /= cn; cz /= cn
		local N = groundNormal
		local obstacleOffsets = {
			Vector3.zero,
			fwd * halfL,
			-fwd * halfL,
			-rightDir * halfW,
			rightDir * halfW,
		}
		local vizOn = SimViz.enabled()
		local maxExcess = 0
		for oi, off in obstacleOffsets do
			local q = castAt(rootPosition + off)
			if q then
				local p = q.Position
				local planeY = cy - (N.X * (p.X - cx) + N.Z * (p.Z - cz)) / N.Y
				local rawExcess = p.Y - planeY
				-- Ignore a raised sample that sits on a walkable SLOPE: that's the ramp continuing, not a
				-- prop to mount. Only a near-flat top (crate/curb/step) is a real obstacle to ride up onto.
				local isRamp = q.Normal.Y < OBSTACLE_FLAT_TOP_NY
				local excess = if isRamp then 0 else rawExcess
				if excess > maxExcess then maxExcess = excess end
				if vizOn then
					local hot = excess > stats.ObstacleClearMinHeight
					SimViz.arrow(p, Vector3.new(0, math.max(excess, 0.3), 0),
						if hot then SimViz.WALL else SimViz.WALKABLE,
						string.format("obst +%.2f", excess))
					-- Explain why a dot is (or nearly is) RED: which sample pokes above the wheel plane,
					-- by how much, the surface tilt (nY), and the verdict -- suppressed as ramp vs a real
					-- prop lift. Only prints when the raw poke clears the same threshold that reddens it.
					if rawExcess > stats.ObstacleClearMinHeight then
						local verdict = if isRamp
							then "RAMP-skip (green: walkable slope, not a prop)"
							elseif hot then "PROP-lift (RED: near-flat raised top)"
							else "below-thresh (green)"
						print(string.format(
							"[OBST] %s rawExcess=%.2f nY=%.2f hitY=%.2f planeY=%.2f -> %s",
							OBSTACLE_NAMES[oi], rawExcess, q.Normal.Y, p.Y, planeY, verdict))
					end
				end
			end
		end
		if maxExcess > stats.ObstacleClearMinHeight then
			footprintGroundY += math.min(maxExcess, WallClassify.stepClimbHeight())
		end
	end

	-- Touch test against the CURRENT footprint (not look-ahead) so a crest/ledge
	-- stays grounded until the wheels actually leave it. Resting height scales with
	-- the kart's hitbox (GiantMode/MiniMode) so a scaled kart can still re-ground.
	-- No measured normal -> fall back to the BODY's current attitude, not to flat. Ride height is
	-- restingYOffset/cos(tilt), so assuming flat on a slope puts restingY too low, `touching` reads
	-- false, and the kart is declared airborne while it is sitting on the hill -- it then slides
	-- down until enough wheels register again. upN is last tick's committed pose, which on a slope
	-- is far closer to the truth than 1.0.
	local restNormalY = if groundNormal
		then groundNormal.Y
		elseif workspace:GetAttribute("Kart_RestNormalFallback") ~= false then upN.Y
		else 1
	local restingY = footprintGroundY + MathUtil.slopeRideOffset(stats.RestingYOffset * (sizeScale or 1), restNormalY)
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
		footprintLowY = minY,
		wheelGroundY = wheelGroundY,
		wheelLive = { liveHits[1] ~= nil, liveHits[2] ~= nil, liveHits[3] ~= nil, liveHits[4] ~= nil },
		liveCount = liveCount,
		normalSource = normalSource,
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
