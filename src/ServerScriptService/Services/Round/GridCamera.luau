--@title: GridCamera
--[[@description:
	The cinematic "look down the start grid" camera pose + the grid centre, plus the shared "which way
	is forward off the grid" resolver, used by RoundService (single global map), Match (per-match arena
	instance) AND the kart spawn heading so the camera and the karts always agree. Pure geometry — pass
	the Spawn<n> pads and the map's GameLogic folder.

	Forward priority: Checkpoint1 (the first checkpoint you drive to) → LapDetection (the start/finish
	line, which sits directly ahead of the grid on every authored map) → the raw pad facing. The
	LapDetection fallback keeps maps with NO checkpoints (e.g. UnderwaterMap) from spawning karts /
	aiming the camera sideways off the badly-authored pad rotation.
]]

local GridCamera = {}

-- The camera sits DOWN-TRACK of the grid (forward side) and looks back at it, so the karts face the
-- camera (their real front, local -X, points down-track) instead of showing their rear ends. Front > 0
-- = studs ahead of the grid; UP = height; LOOK_PAST = how far behind the grid the aim sits (tilts the
-- shot slightly down onto the karts).
local FRONT = 30
local UP = 12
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

-- The down-track forward off the grid: Checkpoint1 → LapDetection → raw first-pad facing. nil only
-- when there are no pads. `gameLogic` is the map's GameLogic folder (Checkpoints / LapDetection live under it).
function GridCamera.trackForward(spawnParts: { BasePart }, gameLogic: Instance?): Vector3?
	if #spawnParts == 0 then
		return nil
	end
	local centre = centreOf(spawnParts)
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
