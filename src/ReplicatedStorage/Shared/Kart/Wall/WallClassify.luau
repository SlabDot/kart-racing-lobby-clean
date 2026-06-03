--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: WallClassify
--[[@description:
	Universal wall-vs-drivable classifier. Used by WallProbe (ray
	contacts), Wallcast.sweep (forward block), and the Integrator
	(sweep-hit drop logic). Single place to tune wall thresholds.

	Three conditions to count as a wall (all must hold):
	  1. NOT ROAD: part must NOT be tagged RoadSurface. Roads are
	     drive-on surfaces by definition — their bounding box / hull may
	     have vertical sides (curved-MeshPart bounding boxes, thick road
	     slabs) but those sides are NOT walls. Without this, the kart
	     slides to a halt against its own road part.
	  2. NORMAL ANGLE: surface normal Y between MIN_WALL_NORMAL_Y
	     (overhang/ceiling threshold) and MAX_DRIVE_NORMAL_Y (steepest
	     drivable):
	       1.0  flat floor      (drivable)
	       0.5  60 deg slope    (drivable)
	       0.09 85 deg slope    (drivable, boundary)
	       0.0  vertical wall   (wall, if not road)
	      -ve   overhang        (ignored)
	  3. HEIGHT: the part's world-space top must extend at least
	     MIN_WALL_HEIGHT_ABOVE_KART studs above the kart's current Y.
	     Short obstacles (curbs, speed bumps, low decorations) are
	     driven over.

	The two functions:
	  isWallNormal(n)        — angle check only (legacy / fast path,
	                            no tag or height check)
	  isWall(n, part, kartY) — full check (tag + angle + height)
]]

local CollectionService = game:GetService("CollectionService")

local WallClassify = {}

WallClassify.MAX_DRIVE_ANGLE_DEG = 85
WallClassify.MAX_DRIVE_NORMAL_Y = math.cos(math.rad(WallClassify.MAX_DRIVE_ANGLE_DEG))
WallClassify.MIN_WALL_NORMAL_Y = -0.3
-- A surface counts as a wall only if its top rises at least this many
-- studs above the kart Y. Tune to taste — 5 = quite forgiving (curbs
-- and small bumps are drivable), 10 = strict (only real walls block).
WallClassify.MIN_WALL_HEIGHT_ABOVE_KART = 5

WallClassify.KART_PROBE_TAG = "KartProbe"
WallClassify.RAMP_TAG = "Ramp"
WallClassify.ROAD_SURFACE_TAG = "RoadSurface"

function WallClassify.isWallNormal(n: Vector3): boolean
	return n.Y < WallClassify.MAX_DRIVE_NORMAL_Y and n.Y > WallClassify.MIN_WALL_NORMAL_Y
end

-- World-space top Y of a part's oriented bounding box. Each local axis
-- contributes its absolute Y component times half its extent — works
-- for any rotation, not just axis-aligned.
local function partTopY(part: BasePart): number
	local cf = part.CFrame
	local size = part.Size
	local extentY = math.abs(cf.RightVector.Y) * size.X * 0.5
		+ math.abs(cf.UpVector.Y) * size.Y * 0.5
		+ math.abs(cf.LookVector.Y) * size.Z * 0.5
	return cf.Position.Y + extentY
end

-- Full wall check: NOT road + normal angle + height. If part or kartY is
-- omitted (legacy callers), the part-dependent checks are skipped and
-- this degenerates to isWallNormal.
function WallClassify.isWall(n: Vector3, part: BasePart?, kartY: number?): boolean
	if not WallClassify.isWallNormal(n) then return false end
	if not part then return true end
	-- Road parts are never walls. Their bounding box / collision hull
	-- can have vertical sides (curved-MeshPart envelopes, slab edges)
	-- that the kart would otherwise slide to a halt against.
	if CollectionService:HasTag(part, WallClassify.ROAD_SURFACE_TAG) then
		return false
	end
	if not kartY then return true end
	return (partTopY(part) - kartY) >= WallClassify.MIN_WALL_HEIGHT_ABOVE_KART
end

return WallClassify
