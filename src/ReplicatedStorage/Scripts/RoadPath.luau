--!strict
--!native
--@title: RoadPath
--[[@description:
	Reads the linked road-node chain a map author lays down with the RoadPath plugin (GameLogic.
	RoadNodes -> Node1..NodeN, each with an Index attribute; folder carries a Loop flag) and exposes it
	as an ordered position list plus progress helpers. Shared by BotDriver (the racing line the AI
	follows), LapTracker (fine-grained standings, denser than sparse Checkpoints) and NavArrowController
	(the way home for a lost driver).

	In ReplicatedStorage because that last consumer is a CLIENT: the nodes are scrubbed invisible
	(MapInstance.prepGameLogic) but they still replicate, so a client can read the same racing line
	rather than re-deriving direction from the map's four sparse Checkpoints. Reach it as
	Import("Scripts/RoadPath") from either side.

	Positions are horizontal-only in intent — every helper compares on XZ so a kart that fell / drowned
	still resolves against the track above it.
]]

local RunService = game:GetService("RunService")

local RoadPath = {}

export type Path = { positions: { Vector3 }, loop: boolean }

-- Ordered node world-positions (by Index attribute, else the NodeN suffix) + loop flag from a map's
-- GameLogic. nil when the map has no usable RoadNodes (fewer than 2).
--
-- MISSING INDICES ARE SKIPPED, not treated as the end of the chain. Walking 1,2,3.. until the first
-- gap silently truncated the line to whatever preceded the hole, and a truncated LOOP is far worse
-- than a sparse one: the seam wraps early, so LapTracker credits a lap partway round and BotDriver's
-- lookahead teleports the racing line back to the grid. Studs' four missing nodes cut it to 17 of
-- 46 that way. Two causes, both normal — an author deleting a node, and a client whose far-side nodes
-- have not streamed in — so the gap is closed over and the segment across it is just a long one.
function RoadPath.read(gameLogic: Instance?): Path?
	local folder = gameLogic and gameLogic:FindFirstChild("RoadNodes")
	if not folder then
		return nil
	end
	local byIndex: { [number]: Vector3 } = {}
	local indices: { number } = {}
	for _, p in folder:GetChildren() do
		if p:IsA("BasePart") then
			local idx = p:GetAttribute("Index")
			if typeof(idx) ~= "number" then
				idx = tonumber(p.Name:match("^Node(%d+)$"))
			end
			if typeof(idx) == "number" and byIndex[idx] == nil then
				byIndex[idx] = p.Position
				table.insert(indices, idx)
			end
		end
	end
	if #indices < 2 then
		return nil
	end
	table.sort(indices)
	local positions: { Vector3 } = {}
	for _, idx in indices do
		table.insert(positions, byIndex[idx])
	end
	-- Server-side only: on a client the holes are just unstreamed geometry, so this would fire on
	-- every map for every player. On the server it means the authored chain has nodes missing.
	local holes = indices[#indices] - indices[1] + 1 - #indices
	if holes > 0 and RunService:IsServer() then
		warn(string.format("[RoadPath] '%s' RoadNodes has %d missing index(es) in 1..%d — closing the gaps; re-run the RoadPath plugin to renumber",
			if folder.Parent and folder.Parent.Parent then folder.Parent.Parent.Name else "?", holes, indices[#indices]))
	end
	return { positions = positions, loop = folder:GetAttribute("Loop") == true }
end

local function distSq(p: Vector3, pos: Vector3): number
	local dx, dz = p.X - pos.X, p.Z - pos.Z
	return dx * dx + dz * dz
end

-- Nearest node index to `pos` over the whole chain (init / one-off; O(n)).
function RoadPath.nearestIndex(path: Path, pos: Vector3): number
	local best, bestD = 1, math.huge
	for i, p in path.positions do
		local d = distSq(p, pos)
		if d < bestD then
			bestD, best = d, i
		end
	end
	return best
end

-- Unit down-track direction at the node nearest `pos` — the racing line's tangent there, horizontal
-- only. The canonical "which way is forward" at a point on the track (start-grid facing, etc.); a
-- chord to a single marker skews when that marker sits past the first bend. nil if the path is too
-- short to form a segment.
function RoadPath.headingAt(path: Path, pos: Vector3): Vector3?
	local positions = path.positions
	local n = #positions
	if n < 2 then
		return nil
	end
	local idx = RoadPath.nearestIndex(path, pos)
	local nextIdx = idx + 1
	if nextIdx > n then
		nextIdx = if path.loop then 1 else idx
	end
	if nextIdx == idx then -- last node of an open path: take the segment leading into it
		idx, nextIdx = n - 1, n
	end
	local a, b = positions[idx], positions[nextIdx]
	local flat = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
	if flat.Magnitude < 1e-3 then
		return nil
	end
	return flat.Unit
end

-- Nearest index within a forward-biased window of `fromIdx` (wrapping when the path loops). Keeps a
-- racer's progress monotonic past hairpins, where a far-index node can be spatially closer than the
-- one actually ahead of them. `back` allows a small step back to absorb jitter.
function RoadPath.advance(path: Path, pos: Vector3, fromIdx: number, window: number, back: number?): number
	local positions = path.positions
	local n = #positions
	local best, bestD = fromIdx, math.huge
	for off = -(back or 2), window do
		local i = fromIdx + off
		if path.loop then
			i = (i - 1) % n + 1
		elseif i < 1 or i > n then
			continue
		end
		local d = distSq(positions[i], pos)
		if d < bestD then
			bestD, best = d, i
		end
	end
	return best
end

-- Update a tracked index toward `pos`: a local forward window normally, but a full re-scan after a
-- big displacement (fling / knockback / teleport) so the tracked node isn't stranded far from the kart.
function RoadPath.track(path: Path, pos: Vector3, fromIdx: number, window: number): number
	local idx = if fromIdx > 0 then fromIdx else 1
	if distSq(path.positions[idx], pos) > 3600 then -- >60 studs off the tracked node
		return RoadPath.nearestIndex(path, pos)
	end
	return RoadPath.advance(path, pos, idx, window)
end

-- Continuous progress scalar: node index + the fraction travelled toward the next node (0..#nodes).
-- Higher = further along the lap; combine with lap count for a global ranking.
function RoadPath.progress(path: Path, pos: Vector3, idx: number): number
	local positions = path.positions
	local n = #positions
	local a = positions[idx]
	local nextIdx = idx + 1
	if nextIdx > n then
		nextIdx = if path.loop then 1 else n
	end
	local b = positions[nextIdx]
	local segX, segZ = b.X - a.X, b.Z - a.Z
	local segLenSq = segX * segX + segZ * segZ
	if segLenSq < 1e-6 then
		return idx
	end
	local frac = ((pos.X - a.X) * segX + (pos.Z - a.Z) * segZ) / segLenSq
	return idx + math.clamp(frac, 0, 1)
end

-- Shortest signed step between two progress coordinates on a loop of `n` nodes, so crossing the
-- node-N -> node-1 seam reads as a small forward step rather than a big backward jump.
function RoadPath.loopDelta(cur: number, prev: number, n: number): number
	local d = cur - prev
	if d > n / 2 then
		d -= n
	elseif d < -n / 2 then
		d += n
	end
	return d
end

-- Mean stud distance between consecutive nodes (closing segment included when looping). The
-- conversion factor between real speed and the node units `progress` counts in, which is what lets
-- LapTracker cap a racer's credited travel against studs/sec. See docs/anticheat.md.
function RoadPath.meanSpacing(path: Path): number
	local positions = path.positions
	local n = #positions
	if n < 2 then
		return 1
	end
	local total = 0
	local segments = if path.loop then n else n - 1
	for i = 1, segments do
		local b = positions[if i == n then 1 else i + 1]
		total += (b - positions[i]).Magnitude
	end
	return if total > 1e-3 then total / segments else 1
end

-- The point ~`studs` ahead of `idx` along the chain (wraps when looping; clamps to the last node on
-- an open path). The pure-pursuit target BotDriver steers toward.
function RoadPath.lookahead(path: Path, idx: number, studs: number): Vector3
	local positions = path.positions
	local n = #positions
	local acc = 0
	local i = idx
	while acc < studs do
		local nextIdx = i + 1
		if nextIdx > n then
			if not path.loop then
				return positions[n]
			end
			nextIdx = 1
		end
		acc += (positions[nextIdx] - positions[i]).Magnitude
		i = nextIdx
		if i == idx then
			break -- walked the whole loop; avoid spinning
		end
	end
	return positions[i]
end

-- Pure-pursuit aim: the point `studs` away from the KART along the road ahead. Distance is measured
-- as the chord, not as arc from the tracked node -- an arc reading shortens by however far past that
-- node the kart has driven, so the aim sawtooths in and out once per node and the pursuit weaves.
-- Walking stops early where the chord stops keeping up with the arc, which is the only way a
-- switchback's far leg cannot read as a straight ahead of you.
local MIN_AIM_CHORD = 6
function RoadPath.aimAhead(path: Path, idx: number, from: Vector3, studs: number, ratio: number?): Vector3
	local positions = path.positions
	local n = #positions
	local minRatio = ratio or 0.7
	local function chord(p: Vector3): number
		return (Vector3.new(p.X - from.X, 0, p.Z - from.Z)).Magnitude
	end
	local best: Vector3? = nil
	local arc = 0
	local i = idx
	local prevChord = chord(positions[idx])
	while true do
		local nextIdx = i + 1
		if nextIdx > n then
			if not path.loop then
				break
			end
			nextIdx = 1
		end
		local seg = (positions[nextIdx] - positions[i]).Magnitude
		arc += seg
		i = nextIdx
		local node = positions[i]
		local c = chord(node)
		if c >= studs then
			local span = c - prevChord
			local t = if span > 1e-4 then math.clamp((studs - prevChord) / span, 0, 1) else 1
			best = positions[if nextIdx == 1 then n else nextIdx - 1]:Lerp(node, t)
			break
		end
		if best ~= nil and c < arc * minRatio then
			break -- doubling back: keep the aim on the corner rather than through it
		end
		if c >= MIN_AIM_CHORD then
			best = node -- a target the kart is sitting on gives no direction to steer in
		end
		prevChord = c
		if i == idx then
			break
		end
	end
	return best or positions[if path.loop then idx else n]
end

-- Signed heading change (radians, + = left) over the next `studs` of road from `idx`, measured as the
-- angle between the chord into the halfway point and the chord out of it. This is the corner ahead
-- expressed as one number: divided into `studs` it gives the bend's radius, which is what BotPilot
-- turns into a corner speed. Two chords rather than per-node tangents so node jitter doesn't read as
-- a corner. The second return is the average GRADE over the same window (rise/run, negative
-- downhill): a corner speed solved without it is a flat-road answer, and gravity down a 20 degree
-- descent is most of a kart's brake authority.
function RoadPath.shapeAhead(path: Path, idx: number, studs: number): (number, number)
	local here = path.positions[idx]
	if not here then
		return 0, 0
	end
	-- ONE walk for both points. Two lookahead calls meant the second re-walked everything the first
	-- had already stepped over, and BotPilot re-solves this per bot per tick in the tutorial.
	local positions = path.positions
	local n = #positions
	local half = studs * 0.5
	local acc = 0
	local i = idx
	local mid: Vector3? = nil
	while acc < studs do
		local nextIdx = i + 1
		if nextIdx > n then
			if not path.loop then
				break
			end
			nextIdx = 1
		end
		acc += (positions[nextIdx] - positions[i]).Magnitude
		i = nextIdx
		if not mid and acc >= half then
			mid = positions[i]
		end
		if i == idx then
			break -- walked the whole loop; avoid spinning
		end
	end
	local far = positions[i]
	mid = mid or far
	local aX, aZ = mid.X - here.X, mid.Z - here.Z
	local bX, bZ = far.X - mid.X, far.Z - mid.Z
	local run = math.sqrt(aX * aX + aZ * aZ) + math.sqrt(bX * bX + bZ * bZ)
	local grade = if run > 1e-3 then (far.Y - here.Y) / run else 0
	if (aX * aX + aZ * aZ) < 1e-4 or (bX * bX + bZ * bZ) < 1e-4 then
		return 0, grade
	end
	return math.atan2(aX * bZ - aZ * bX, aX * bX + aZ * bZ), grade
end

function RoadPath.bendAhead(path: Path, idx: number, studs: number): number
	return (RoadPath.shapeAhead(path, idx, studs))
end

-- Segments searched behind `idx` by restPoint: a caller's anchor can trail the point it asks about.
local REST_BACK_SEGMENTS = 4

local function flatUnit(a: Vector3, b: Vector3): Vector3?
	local x, z = b.X - a.X, b.Z - a.Z
	local len = math.sqrt(x * x + z * z)
	return if len > 1e-3 then Vector3.new(x / len, 0, z / len) else nil
end

-- `pos` projected onto the line near `idx` (3D nearest, so a road overhead never wins), pulled `back`
-- studs down-track. Returns that point, the heading there, pos's signed side offset, flat distance off, line Y.
function RoadPath.restPoint(path: Path, pos: Vector3, idx: number, back: number): (Vector3?, Vector3, number, number, number)
	local positions = path.positions
	local n = #positions
	local bestI, bestT, bestD = 0, 0, math.huge
	for off = -REST_BACK_SEGMENTS, 1 do
		local i = idx + off
		if path.loop then
			i = (i - 1) % n + 1
		elseif i < 1 or i >= n then
			continue
		end
		local a, b = positions[i], positions[if i == n then 1 else i + 1]
		local sx, sz = b.X - a.X, b.Z - a.Z
		local lenSq = sx * sx + sz * sz
		local t = if lenSq > 1e-6 then math.clamp(((pos.X - a.X) * sx + (pos.Z - a.Z) * sz) / lenSq, 0, 1) else 0
		local d = (a:Lerp(b, t) - pos).Magnitude
		if d < bestD then
			bestI, bestT, bestD = i, t, d
		end
	end
	if bestI == 0 then
		return nil, Vector3.zero, 0, math.huge, 0
	end
	local a, b = positions[bestI], positions[if bestI == n then 1 else bestI + 1]
	local lineHeading = flatUnit(a, b)
	if not lineHeading then
		return nil, Vector3.zero, 0, math.huge, 0
	end
	local on = a:Lerp(b, bestT)
	local dx, dz = pos.X - on.X, pos.Z - on.Z
	local lateral = dz * lineHeading.X - dx * lineHeading.Z
	local offLine = math.sqrt(dx * dx + dz * dz)

	local i, t, left = bestI, bestT, back
	while left > 0 do
		local seg = (positions[if i == n then 1 else i + 1] - positions[i]).Magnitude
		local along = t * seg
		if along >= left then
			t = (along - left) / seg
			break
		end
		left -= along
		local prev = i - 1
		if prev < 1 then
			if not path.loop then
				t = 0
				break
			end
			prev = n
		end
		if prev == bestI then
			break
		end
		i, t = prev, 1
	end
	local from, to = positions[i], positions[if i == n then 1 else i + 1]
	return from:Lerp(to, t), flatUnit(from, to) or lineHeading, lateral, offLine, on.Y
end

return RoadPath
