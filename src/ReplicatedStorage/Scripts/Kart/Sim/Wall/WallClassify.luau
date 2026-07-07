--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: WallClassify
--[[@description:
	Wall thresholds shared by WallProbe / Wallcast / the step branches. The wall
	rule is volumetric ("the band"): anything solid between ground + STEP_CLIMB_HEIGHT
	and the kart's roof is a wall; anything lower is a curb/step the kart rolls over.
	Probes cast inside that band, so a hit IS a wall by construction — no per-part
	bbox or down-cast heuristics. isWallNormal filters out drivable slopes (ramps).
]]

local WallClassify = {}

-- Surfaces steeper than this are walls; flatter ones are drivable slope/ramp.
-- 75 lets steep jump ramps drive cleanly; still well under vertical, so upright
-- barrier faces (~90) stay walls. (The old 85 let near-vertical beveled barrier
-- faces read as "drivable" and karts climbed straight over them.)
WallClassify.MAX_DRIVE_ANGLE_DEG = 75
WallClassify.MAX_DRIVE_NORMAL_Y = math.cos(math.rad(WallClassify.MAX_DRIVE_ANGLE_DEG))
WallClassify.MIN_WALL_NORMAL_Y = -0.3

WallClassify.KART_PROBE_TAG = "KartProbe"
WallClassify.RAMP_TAG = "Ramp"
WallClassify.ROAD_SURFACE_TAG = "RoadSurface"

-- Bottom of the wall band above the kart's ground level. Obstacles entirely
-- below it (curbs, seams, hull facets) are stepped over; anything reaching into
-- it blocks. Single knob for "how tall must a barrier be".
WallClassify.STEP_CLIMB_HEIGHT = 3.0

function WallClassify.isWallNormal(n: Vector3): boolean
	return n.Y < WallClassify.MAX_DRIVE_NORMAL_Y and n.Y > WallClassify.MIN_WALL_NORMAL_Y
end

return WallClassify
