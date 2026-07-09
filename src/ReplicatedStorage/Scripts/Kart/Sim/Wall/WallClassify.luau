--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: WallClassify
--[[@description:
	The kart's surface classifier. Every collision face is sorted into drive / wall /
	ceiling from ONE per-face signal -- the hit NORMAL -- which is all a Roblox raycast
	exposes (there are no per-triangle authored flags like MKW's KCL). Geometry alone
	decides normal cases; a `SurfaceKind` ATTRIBUTE on a dedicated single-purpose part
	is the only override, for the rare face whose angle is ambiguous (a >75-deg wall-ride
	bank, a flat-topped invisible blocker). No classification TAGS -- a per-instance tag
	on a mixed mesh (drive faces AND side walls in one part) is exactly what broke ramps.
	Orthogonally, the volumetric "band" (STEP_CLIMB_HEIGHT) governs how TALL a wall must
	be to matter; that's height, not class.
]]

local WallClassify = {}

-- Surfaces flatter than this drive; steeper ones are walls. 75 lets a steep jump ramp
-- drive cleanly while upright barrier faces (~90) stay walls. This is the level-design
-- contract: a drivable surface must be <= this angle, else mark the PART SurfaceKind="Drive".
WallClassify.MAX_DRIVE_ANGLE_DEG = 75
WallClassify.MAX_DRIVE_NORMAL_Y = math.cos(math.rad(WallClassify.MAX_DRIVE_ANGLE_DEG))
WallClassify.MIN_WALL_NORMAL_Y = -0.3

-- Per-part override attribute (dedicated single-purpose parts ONLY, never a mixed mesh):
--   SurfaceKind = "Drive" -> force drivable at any angle (banked wall-ride, steep launch face)
--   SurfaceKind = "Wall"  -> force wall at any angle (flat-topped invisible blocker)
WallClassify.SURFACE_KIND_ATTR = "SurfaceKind"

WallClassify.KART_PROBE_TAG = "KartProbe"
-- Legacy classification tags -- NO LONGER consulted for drive/wall (kept only so
-- lingering map tags and the RAMP_TAG re-export resolve; safe to delete once maps are clean).
WallClassify.RAMP_TAG = "Ramp"
WallClassify.ROAD_SURFACE_TAG = "RoadSurface"

-- Bottom of the wall band above the kart's ground level. Obstacles entirely
-- below it (curbs, seams, hull facets) are stepped over; anything reaching into
-- it blocks. Single knob for "how tall must a barrier be".
WallClassify.STEP_CLIMB_HEIGHT = 3.0

export type FaceClass = "drive" | "wall" | "ceiling"

-- The one classifier. `SurfaceKind` on the hit part wins; otherwise the normal decides:
-- flat-enough -> drive, downward-enough -> ceiling, in between -> wall.
function WallClassify.classify(n: Vector3, inst: Instance?): FaceClass
	if inst then
		local kind = inst:GetAttribute(WallClassify.SURFACE_KIND_ATTR)
		if kind == "Drive" then return "drive" end
		if kind == "Wall" then return "wall" end
	end
	if n.Y >= WallClassify.MAX_DRIVE_NORMAL_Y then return "drive" end
	if n.Y <= WallClassify.MIN_WALL_NORMAL_Y then return "ceiling" end
	return "wall"
end

function WallClassify.isWalkable(n: Vector3, inst: Instance?): boolean
	return WallClassify.classify(n, inst) == "drive"
end

-- True for a face that blocks (respects a SurfaceKind override). Prefer this over the raw
-- angle test at call sites that have the instance, so overridden parts classify correctly.
function WallClassify.isWall(n: Vector3, inst: Instance?): boolean
	return WallClassify.classify(n, inst) == "wall"
end

-- Angle-only wall test (no instance / no override) -- for callers that only have a normal.
function WallClassify.isWallNormal(n: Vector3): boolean
	return n.Y < WallClassify.MAX_DRIVE_NORMAL_Y and n.Y > WallClassify.MIN_WALL_NORMAL_Y
end

-- Live override for the climb band (Workspace attr Kart_StepClimbHeight); absent -> the
-- default. Lets it be dialed at runtime (incl. 0 to disable) with no code change. WARNING:
-- at 0 the wall-sweep volume is no longer lifted, so ramp entry lips / end-caps / curbs
-- read as walls again -- the "fake wall at ramp entry" the band exists to prevent.
function WallClassify.stepClimbHeight(): number
	local v = workspace:GetAttribute("Kart_StepClimbHeight")
	return if typeof(v) == "number" then v else WallClassify.STEP_CLIMB_HEIGHT
end

return WallClassify
