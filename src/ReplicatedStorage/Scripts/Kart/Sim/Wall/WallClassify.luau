--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: WallClassify
--[[@description:
	Universal wall-vs-drivable classifier (used by WallProbe, Wallcast.sweep, and the
	Integrator sweep-hit drop logic). Single place to tune wall thresholds. A wall must
	meet all three: NOT tagged RoadSurface, NORMAL ANGLE between MIN_WALL_NORMAL_Y and
	MAX_DRIVE_NORMAL_Y, and its top HEIGHT >= WALL_MIN_HEIGHT_ABOVE_GROUND above the
	kart's ground level (shorter obstacles are driven over). isWallNormal(n) = angle
	only (fast path); isWall(n, part, groundY) = full check.
]]

local CollectionService = game:GetService("CollectionService")

local WallClassify = {}

WallClassify.MAX_DRIVE_ANGLE_DEG = 85
WallClassify.MAX_DRIVE_NORMAL_Y = math.cos(math.rad(WallClassify.MAX_DRIVE_ANGLE_DEG))
WallClassify.MIN_WALL_NORMAL_Y = -0.3
-- A surface is a wall only if its top rises at least this many studs above the
-- kart's GROUND level (the road Y under it, passed by callers). 2 = curbs/seams up
-- to 2 studs are driven over, anything taller blocks.
WallClassify.WALL_MIN_HEIGHT_ABOVE_GROUND = 2.0

WallClassify.KART_PROBE_TAG = "KartProbe"
WallClassify.RAMP_TAG = "Ramp"
WallClassify.ROAD_SURFACE_TAG = "RoadSurface"

-- Step climbing. An obstacle whose own drivable top sits within this many studs
-- above the kart's ground is a STEP it rolls up (curb, ledge, seam), not a wall.
-- Set above the biggest height you want to drive over; real walls should be taller.
WallClassify.STEP_CLIMB_HEIGHT = 4.5
-- The found top must be at least this drivable (normal.Y) to count as a mountable
-- step rather than another steep facet.
WallClassify.STEP_TOP_MIN_NORMAL_Y = 0.5

function WallClassify.isWallNormal(n: Vector3): boolean
	return n.Y < WallClassify.MAX_DRIVE_NORMAL_Y and n.Y > WallClassify.MIN_WALL_NORMAL_Y
end

-- World-space top Y of a part's oriented bounding box (works for any rotation:
-- each local axis contributes |Y component| * half-extent).
local function partTopY(part: BasePart): number
	local cf = part.CFrame
	local size = part.Size
	local extentY = math.abs(cf.RightVector.Y) * size.X * 0.5
		+ math.abs(cf.UpVector.Y) * size.Y * 0.5
		+ math.abs(cf.LookVector.Y) * size.Z * 0.5
	return cf.Position.Y + extentY
end

-- Full wall check: NOT road + normal angle + height. `groundY` is the road Y under
-- the kart (not the center). If part or groundY is omitted (viz/legacy callers) the
-- part-dependent checks are skipped, degenerating to isWallNormal (lenient — the
-- safe default for "don't clip" callers).
function WallClassify.isWall(n: Vector3, part: BasePart?, groundY: number?): boolean
	if not WallClassify.isWallNormal(n) then return false end
	if not part then return true end
	-- Road parts are never walls (their hull can have vertical sides the kart would
	-- otherwise halt against).
	if CollectionService:HasTag(part, WallClassify.ROAD_SURFACE_TAG) then
		return false
	end
	if not groundY then return true end
	return (partTopY(part) - groundY) >= WallClassify.WALL_MIN_HEIGHT_ABOVE_GROUND
end

-- Instance-agnostic "is the obstacle tall enough here" test — the fix for Roblox
-- "fake walls" (isWall's partTopY is the WHOLE part's bbox top, so a vertical hull
-- seam on a big road/terrain mesh passes the height gate, and a same-instance check
-- fails on multi-part roads). Decide wall vs climbable step by the obstacle's OWN
-- top: cast DOWN at the contact XZ from just above the climb ceiling.
--   * Step / curb / seam: the same part's drivable top sits within STEP_CLIMB_HEIGHT
--     -> the down-ray self-hits -> NOT a wall (kart rolls up; SurfaceFollow lifts it).
--   * Real wall: its top is above the ceiling, so the ray punches through to a
--     DIFFERENT part (or hits too high) -> stays a wall. The same-part check stops a
--     tall wall's down-ray (which reaches the floor beneath) from reading as climbable.
-- Returns true (treat as wall) on missing info so a wall is never wrongly dropped.
function WallClassify.isLocalWall(
	contactPart: BasePart?,
	contactPos: Vector3,
	groundY: number?,
	rcParams: RaycastParams
): boolean
	if groundY == nil or contactPart == nil then return true end
	local climb = WallClassify.STEP_CLIMB_HEIGHT
	local origin = Vector3.new(contactPos.X, groundY + climb + 0.5, contactPos.Z)
	local res = workspace:Raycast(origin, Vector3.new(0, -(climb + 1.0), 0), rcParams)
	if res
		and res.Instance == contactPart
		and res.Normal.Y >= WallClassify.STEP_TOP_MIN_NORMAL_Y
		and res.Position.Y <= groundY + climb
	then
		return false -- climbable step / curb / hull seam -> drive over
	end
	return true -- real wall
end

return WallClassify
