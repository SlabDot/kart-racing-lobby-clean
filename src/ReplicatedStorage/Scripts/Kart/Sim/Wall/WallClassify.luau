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

local CollectionService = game:GetService("CollectionService")

local LiveAttr = require(script.Parent.Parent.Parent.Util.LiveAttr)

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

-- A world query that passes THROUGH other karts' overlap probes. A probe is a solid,
-- queryable box the height of the chassis, so a ground/ceiling ray that stops on one reads
-- a neighbour kart as floor and pops the chassis up onto it. Kart-vs-kart is KartContact's
-- job alone. The sim's rcParams exclude list covers this too, but it is a SNAPSHOT (rebuilt
-- on kart add/remove, deferred a frame on the server) so a kart that just spawned, streamed
-- in, or swapped group for a no-collide window stays visible for a few ticks -- exactly the
-- ticks where karts are overlapping. Bounded: 3 stacked probes and we report a miss.
local KART_SKIP_EPS = 0.05
local MAX_KART_SKIPS = 3
function WallClassify.rayPastKarts(origin: Vector3, delta: Vector3, params: RaycastParams): RaycastResult?
	local from, remaining = origin, delta
	for _ = 1, MAX_KART_SKIPS + 1 do
		local hit = workspace:Raycast(from, remaining, params)
		if not hit or not CollectionService:HasTag(hit.Instance, WallClassify.KART_PROBE_TAG) then
			return hit
		end
		local mag = remaining.Magnitude
		if mag < 1e-4 then return nil end
		local dir = remaining / mag
		local travelled = math.min(hit.Distance + KART_SKIP_EPS, mag)
		from += dir * travelled
		remaining = dir * (mag - travelled)
	end
	return nil
end

-- Live override for the climb band (Workspace attr Kart_StepClimbHeight); absent -> the
-- default. Lets it be dialed at runtime (incl. 0 to disable) with no code change. WARNING:
-- at 0 the wall-sweep volume is no longer lifted, so ramp entry lips / end-caps / curbs
-- read as walls again -- the "fake wall at ramp entry" the band exists to prevent.
function WallClassify.stepClimbHeight(): number
	return LiveAttr.num("Kart_StepClimbHeight", WallClassify.STEP_CLIMB_HEIGHT)
end

return WallClassify
