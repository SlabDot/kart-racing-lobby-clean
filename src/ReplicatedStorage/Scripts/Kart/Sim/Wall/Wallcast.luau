--!strict
--@title: Wallcast
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Collide-and-slide motion solver for the kart body, plus the welded-probe overlap
	test. moveAndSlide sweeps the body volume along the motion; on a hit the leftover
	motion slides along the surface, so geometry resolves itself: a ramp redirects
	motion up its slope, a wall strips the into-wall component, a ceiling stops a
	rise. Surface normals classify FEEL only (walkable / wall / ceiling) — whether
	you collide is never a per-part guess. The swept volume's bottom is lifted by
	STEP_CLIMB_HEIGHT (kart-anchored), so curbs/seams/ramp end-caps below climb
	height never register — SurfaceFollow lifts the kart over them. Probe
	Size/offset come from CURRENT_PROBE (cached in setCurrentKart). No physics
	state touched.
]]

local CollectionService = game:GetService("CollectionService")

local KartConfigs = require(script.Parent.Parent.Parent.Config.KartConfigs)
local MathUtil = require(script.Parent.Parent.Parent.Util.MathUtil)
local DebugFlags = require(script.Parent.Parent.Parent.Util.DebugFlags)
local HitLog = require(script.Parent.Parent.Parent.Util.HitLog)
local Log = require(script.Parent.Parent.Parent.Parent.Log)
local WallClassify = require(script.Parent.WallClassify)
local SimViz = require(script.Parent.SimViz)

local Wallcast = {}

local CURRENT_BODY: BasePart? = nil
local CURRENT_MODEL: Model? = nil
local CURRENT_PROBE: BasePart? = nil
local CURRENT_PROBE_LOCAL: Vector3 = Vector3.zero

-- Gap kept between the body and any surface it slides against, so the next
-- tick's sweep never starts overlapping (shapecasts can't see geometry they
-- start inside).
local SKIN = 0.1
local MAX_SLIDE_ITERS = 3
-- Blockcast errors outright past 1024 studs. A sane tick never asks for a fraction of that; a
-- runaway fall does, and losing the overflow beats losing the whole tick to an error.
local MAX_CAST = 1000

local function buildBodyCFrame(position: Vector3, yaw: number): CFrame
	return CFrame.new(position) * CFrame.fromOrientation(0, yaw, 0)
end

local function buildProbeCFrame(position: Vector3, yaw: number): CFrame
	local offset = MathUtil.yawRotate(CURRENT_PROBE_LOCAL, yaw)
	return CFrame.new(position + offset) * CFrame.fromOrientation(0, yaw, 0)
end

function Wallcast.setCurrentKart(body: BasePart, probe: BasePart)
	if not body.Parent or not probe.Parent then
		return
	end
	local model = body.Parent
	if not model:IsA("Model") then
		return
	end
	CURRENT_BODY = body
	CURRENT_MODEL = model
	CURRENT_PROBE = probe
	-- Body-local probe-center offset. Constant (the weld is permanent),
	-- but recapture each setCurrentKart in case the spawn order
	-- changed.
	CURRENT_PROBE_LOCAL = body.CFrame:ToObjectSpace(probe.CFrame).Position
end

-- The three CURRENT_* refs pin a whole kart -- Model, Body and probe -- so the view that set them
-- has to hand them back when it detaches, or the last kart raced survives the whole lobby session.
-- Passing the probe makes this a no-op when a newer kart has already claimed the slot.
function Wallcast.clearCurrentKart(probe: BasePart?)
	if probe and CURRENT_PROBE ~= probe then
		return
	end
	CURRENT_BODY = nil
	CURRENT_MODEL = nil
	CURRENT_PROBE = nil
	CURRENT_PROBE_LOCAL = Vector3.zero
end

-- Rotation that maps world +Y onto `up`, for tilting the swept volume to the
-- ground plane. Near-vertical or degenerate ups fall back to identity.
local function tiltFromUp(up: Vector3): CFrame
	if up.Y > 0.999 then
		return CFrame.identity
	end
	local axis = Vector3.yAxis:Cross(up)
	if axis.Magnitude < 1e-4 then
		return CFrame.identity
	end
	return CFrame.fromAxisAngle(axis.Unit, math.acos(math.clamp(up.Y, -1, 1)))
end

-- Swept WALL volume: the probe box TILTED to the ground normal (so on a slope
-- it hugs the surface exactly like the kart does, instead of an upright box
-- digging its leading corner into the incline), with its bottom lifted by
-- STEP_CLIMB_HEIGHT along that normal. Anything below climb height — curbs,
-- seams, ramp end-caps, the next platform's side face at a crest — is
-- SurfaceFollow's job (it lifts the kart), so the sweep must not see it.
-- `fullHeight` keeps the volume's real bottom. The climb-height lift exists because
-- SurfaceFollow rides the kart OVER sub-climb geometry -- which only happens while grounded.
-- Airborne there is nothing lifting the kart, so the lift just blinds the sweep to anything
-- thinner than the band (thin ramps get jumped straight through).
local function wallVolumeAt(position: Vector3, yaw: number, stats: KartConfigs.Stats, up: Vector3?, fullHeight: boolean?): (CFrame, Vector3)
	local upV = if up and up.Y >= 0.5 then up else Vector3.yAxis
	local rot = tiltFromUp(upV) * CFrame.fromOrientation(0, yaw, 0)
	local probe = CURRENT_PROBE
	local localOffset: Vector3
	local size: Vector3
	if probe and probe.Parent then
		localOffset = CURRENT_PROBE_LOCAL
		size = probe.Size
	else
		-- Fallback for unit tests / unbound callers.
		localOffset = stats.KartCenter
		size = Vector3.new(stats.KartHalfLength * 2, stats.KartHalfHeight * 2, stats.KartHalfWidth * 2)
	end
	local climb = if fullHeight then 0 else WallClassify.stepClimbHeight()
	local newHeight = math.max(size.Y - climb, 0.5)
	local lift = size.Y - newHeight
	local cframe = CFrame.new(position + rot:VectorToWorldSpace(localOffset) + upV * (lift * 0.5)) * rot
	-- Trim the footprint toward the visible chassis (the full BB includes spoilers/
	-- wheels that snag ramp rails and props the kart looks clear of).
	return cframe, Vector3.new(size.X * stats.WallVolumeLengthScale, newHeight, size.Z * stats.WallVolumeWidthScale)
end

-- The swept wall volume, for callers that must agree with what the sweep collides against
-- (depenetration: pushing out of anything the sweep does NOT see re-fights the climb band).
Wallcast.wallVolume = wallVolumeAt

export type MoveResult = {
	wallHit: boolean,
	wallNormal: Vector3?, -- horizontal outward normal of the wall (feel hooks: steer/bounce)
	wallInstance: BasePart?,
	ceilingHit: boolean,
}

-- Sweep the wall volume along moveVec, sliding the leftover on each hit (max 3
-- planes). `upNormal` tilts the volume to the ground plane (grounded callers
-- pass the smoothed ground normal; airborne callers omit it -> upright). Kart
-- probes are ignored (kart-vs-kart belongs to KartContact).
function Wallcast.moveAndSlide(
	position: Vector3,
	yaw: number,
	moveVec: Vector3,
	stats: KartConfigs.Stats,
	rcParams: RaycastParams,
	upNormal: Vector3?,
	fullHeight: boolean?
): (Vector3, MoveResult)
	local res: MoveResult = {
		wallHit = false,
		wallNormal = nil,
		wallInstance = nil,
		ceilingHit = false,
	}
	local pos = position
	local remaining = moveVec
	local firstWallNormal: Vector3? = nil
	local viz = SimViz.enabled()

	for _ = 1, MAX_SLIDE_ITERS do
		local mag = remaining.Magnitude
		if mag < 1e-4 then
			break
		end
		if mag > MAX_CAST then
			remaining = remaining * (MAX_CAST / mag)
			mag = MAX_CAST
		end
		local cframe, size = wallVolumeAt(pos, yaw, stats, upNormal, fullHeight)
		local hit = workspace:Blockcast(cframe, size, remaining, rcParams)
		if viz then
			SimViz.box(cframe, size, SimViz.VOLUME)
			SimViz.arrow(pos, remaining * 10, SimViz.MOTION)
		end
		if not hit then
			pos += remaining
			break
		end
		if CollectionService:HasTag(hit.Instance, WallClassify.KART_PROBE_TAG) then
			pos += remaining
			break
		end

		local n = hit.Normal
		local cls = WallClassify.classify(n, hit.Instance)
		local dir = remaining / mag
		local allowed = math.max(hit.Distance - SKIN, 0)
		pos += dir * allowed
		local leftover = dir * (mag - allowed)
		if viz then
			local color = if cls == "drive" then SimViz.WALKABLE
				elseif cls == "ceiling" then SimViz.CEILING
				else SimViz.WALL
			SimViz.arrow(hit.Position, n * 3, color,
				string.format("%s nY=%.2f d=%.2f", hit.Instance.Name, n.Y, hit.Distance))
		end

		if cls == "drive" then
			-- Ground/ramp: slide the leftover along the plane — this is what makes
			-- a slope redirect motion uphill instead of reading as an obstacle.
			remaining = leftover - n * leftover:Dot(n)
		elseif cls == "ceiling" then
			res.ceilingHit = true
			remaining = Vector3.new(leftover.X, math.min(leftover.Y, 0), leftover.Z)
		else
			res.wallHit = true
			res.wallInstance = hit.Instance
			local horiz = Vector3.new(n.X, 0, n.Z)
			if firstWallNormal and firstWallNormal:Dot(n) < 0.99 then
				-- Second distinct wall (inside corner): slide along the crease line
				-- so the two planes can't ping-pong the leftover between them.
				local crease = firstWallNormal:Cross(n)
				if crease.Magnitude > 1e-4 then
					crease = crease.Unit
					remaining = crease * leftover:Dot(crease)
				else
					remaining = Vector3.zero
				end
				local c = firstWallNormal + n
				local cHoriz = Vector3.new(c.X, 0, c.Z)
				res.wallNormal = if cHoriz.Magnitude > 1e-3 then cHoriz.Unit else res.wallNormal
			else
				firstWallNormal = n
				res.wallNormal = if horiz.Magnitude > 1e-3 then horiz.Unit else n
				remaining = leftover - n * leftover:Dot(n)
			end
			HitLog.report("wall", hit.Instance,
				string.format("n=(%.2f, %.2f, %.2f) dist=%.2f", n.X, n.Y, n.Z, hit.Distance))
			if DebugFlags.read("WALLHIT_LOG") then
				Log.printf("[WALLHIT] instance=%s (%s) n=(%.2f, %.2f, %.2f) dist=%.2f leftover=%.3f",
					hit.Instance:GetFullName(), hit.Instance.ClassName,
					n.X, n.Y, n.Z, hit.Distance, remaining.Magnitude)
				SimViz.markPart(hit.Instance :: BasePart, SimViz.WALL)
			end
		end
	end

	return pos, res
end

function Wallcast.overlap(
	position: Vector3,
	yaw: number,
	stats: KartConfigs.Stats,
	overlapParams: OverlapParams,
	ignoreInstance: Instance?
): { BasePart }
	local probe = CURRENT_PROBE
	local model = CURRENT_MODEL
	if not probe or not probe.Parent or not model or not model.Parent then
		return {}
	end
	-- PivotTo moves the rootPart to (position, yaw); the welded probe
	-- already sits at its spawn-time offset and rides along atomically.
	-- Client cosmetics may set Body.PivotOffset for visual chassis tilt;
	-- overlap queries must ignore that or the local collision volume tilts
	-- into ramps/ground while the server still simulates yaw-only.
	local body = CURRENT_BODY
	local oldPivotOffset = if body and body.Parent then body.PivotOffset else CFrame.identity
	if body and body.Parent then
		body.PivotOffset = CFrame.identity
	end
	model:PivotTo(buildBodyCFrame(position, yaw))
	local hits = workspace:GetPartsInPart(probe, overlapParams)
	if body and body.Parent then
		body.PivotOffset = oldPivotOffset
	end
	local result = {}
	for _, part in hits do
		if part == probe then
			continue
		end
		if part == ignoreInstance then
			continue
		end
		table.insert(result, part)
		if DebugFlags.read("OVERLAP_LOG") then
			Log.printf("[OVERLAP] instance=%s shape=%s kartPos=(%.1f, %.1f, %.1f) partPos=(%.1f, %.1f, %.1f) partSize=(%.1f, %.1f, %.1f)",
				part.Name,
				tostring(part:IsA("Part") and part.Shape or "n/a"),
				position.X, position.Y, position.Z,
				part.Position.X, part.Position.Y, part.Position.Z,
				part.Size.X, part.Size.Y, part.Size.Z)
		end
	end
	return result
end

return Wallcast
