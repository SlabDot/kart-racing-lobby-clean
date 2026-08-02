--!strict
--@title: RoadPath
--[[@description:
	Reads the linked road-node chain a map author lays down with the RoadPath plugin (GameLogic.
	RoadNodes -> Node1..NodeN, each with an Index attribute; folder carries a Loop flag) and exposes it
	as an ordered position list plus progress helpers. Shared by BotDriver (the racing line the AI
	follows) and LapTracker (fine-grained standings, denser than sparse Checkpoints).

	Positions are horizontal-only in intent — every helper compares on XZ so a kart that fell / drowned
	still resolves against the track above it.
]]

local RoadPath = {}

export type Path = { positions: { Vector3 }, loop: boolean }

-- Ordered node world-positions (by Index attribute, else the NodeN suffix) + loop flag from a map's
-- GameLogic. nil when the map has no usable RoadNodes (fewer than 2).
function RoadPath.read(gameLogic: Instance?): Path?
	local folder = gameLogic and gameLogic:FindFirstChild("RoadNodes")
	if not folder then
		return nil
	end
	local byIndex: { [number]: Vector3 } = {}
	for _, p in folder:GetChildren() do
		if p:IsA("BasePart") then
			local idx = p:GetAttribute("Index")
			if typeof(idx) ~= "number" then
				idx = tonumber(p.Name:match("^Node(%d+)$"))
			end
			if typeof(idx) == "number" then
				byIndex[idx] = p.Position
			end
		end
	end
	local positions: { Vector3 } = {}
	local i = 1
	while byIndex[i] do
		positions[i] = byIndex[i]
		i += 1
	end
	if #positions < 2 then
		return nil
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

return RoadPath
