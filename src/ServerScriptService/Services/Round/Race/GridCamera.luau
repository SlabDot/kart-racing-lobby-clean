--@title: GridCamera
--[[@description:
	The cinematic "look down the start grid" camera pose + the grid centre, plus the shared "which way
	is forward off the grid" resolver, used by RoundService (single global map), Match (per-match arena
	instance) AND the kart spawn heading so the camera and the karts always agree. Pure geometry — pass
	the Spawn<n> pads and the map's GameLogic folder.

	Forward priority: the RoadNodes tangent at the grid (the racing line's actual down-track direction)
	→ Checkpoint1 → LapDetection → the raw pad facing. The node tangent is what keeps the grid true:
	a chord to Checkpoint1 or LapDetection skews wherever that marker sits past the first bend (each is
	straight-ahead on some maps, sideways on others), so the markers are only a fallback for node-less maps.
]]

local GridCamera = {}

local Import = require(script:FindFirstAncestor("Services").Import)
local RoadPath = Import("Scripts/RoadPath")

-- The camera sits DOWN-TRACK of the grid (forward side) and looks back at it, so the karts face the
-- camera (their real front, local -X, points down-track) instead of showing their rear ends. Front > 0
-- = studs ahead of the grid; UP = height; LOOK_PAST = how far behind the grid the aim sits (tilts the
-- shot slightly down onto the karts).
-- Close and low on purpose: from 42 studs out and 22 up the pack read as toy karts seen from a drone.
-- These three are the whole shot — pull FRONT out for a wider pack, raise UP for more of a fly-over.
local FRONT = 26
local UP = 11
local LOOK_PAST = 6

local function centreOf(spawnParts: { BasePart }): Vector3
	local sum = Vector3.zero
	for _, p in spawnParts do
		sum += p.Position
	end
	return sum / #spawnParts
end

-- Flat unit direction from the grid toward `part`, or nil if it's not usable.
local function towardPart(centre: Vector3, part: Instance?): Vector3?
	if part and part:IsA("BasePart") then
		local d = part.Position - centre
		local flat = Vector3.new(d.X, 0, d.Z)
		if flat.Magnitude > 1e-3 then
			return flat.Unit
		end
	end
	return nil
end

-- The down-track forward off the grid: RoadNodes tangent → Checkpoint1 → LapDetection → raw first-pad
-- facing. nil only when there are no pads. `gameLogic` is the map's GameLogic folder (RoadNodes /
-- Checkpoints / LapDetection live under it).
function GridCamera.trackForward(spawnParts: { BasePart }, gameLogic: Instance?): Vector3?
	if #spawnParts == 0 then
		return nil
	end
	local centre = centreOf(spawnParts)
	local path = RoadPath.read(gameLogic)
	if path then
		local tangent = RoadPath.headingAt(path, centre)
		if tangent then
			return tangent
		end
	end
	local cps = gameLogic and gameLogic:FindFirstChild("Checkpoints")
	local cp1 = cps and cps:FindFirstChild("Checkpoint1")
	local lap = gameLogic and gameLogic:FindFirstChild("LapDetection")
	return towardPart(centre, cp1) or towardPart(centre, lap) or spawnParts[1].CFrame.LookVector
end

-- Returns (cameraCFrame, gridCentre). Both nil when there are no pads.
function GridCamera.compute(spawnParts: { BasePart }, gameLogic: Instance?): (CFrame?, Vector3?)
	if #spawnParts == 0 then
		return nil, nil
	end
	local centre = centreOf(spawnParts)
	local topY = spawnParts[1].Position.Y + spawnParts[1].Size.Y / 2
	local ground = Vector3.new(centre.X, topY, centre.Z)
	local forward = GridCamera.trackForward(spawnParts, gameLogic) :: Vector3

	local eye = ground + forward * FRONT + Vector3.new(0, UP, 0)
	return CFrame.lookAt(eye, ground - forward * LOOK_PAST), ground
end

return GridCamera
