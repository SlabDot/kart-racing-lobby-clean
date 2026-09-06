--!strict
--@title: MapReady
--[[@description:
	One answer to "has the world around this point actually arrived on my client". Shared by the
	match loading gate's ack (MatchViewController) and the transition cover's release, so both wait
	for the same thing instead of two different guesses at it.

	Under StreamingEnabled a map arrives as a trickle: a measured LongHallway race had 82 of its 510
	road nodes at the green light and was still filling in at the finish. Part counts near a point
	plateau constantly during that trickle, so "the count stopped changing" is not arrival. The road
	chain is, because it is the one authored thing that says where the track goes: if the nodes in
	front of the grid are here, so is the ground they were laid on.
]]

local Workspace = game:GetService("Workspace")

local RoadPath = require(script.Parent.RoadPath)

local MapReady = {}

--- Authored node count, stamped on GameLogic at load (MapInstance.prepGameLogic) so a client can tell
--- "this map has no road chain" from "the chain has not streamed in yet".
MapReady.NODE_ATTR = "RoadNodeCount"

--- How much road in front of the arrival point has to be here. A lap's worth would hold every phone
--- at the door; this is the grid plus the first corner or two.
MapReady.ROAD_AHEAD = 400
--- A hole in the chain (RoadPath closes gaps over silently) is a step much longer than this map's own
--- spacing, so the threshold is measured per chain rather than guessed: authored spacing is a plugin
--- setting and differs per map. The floor keeps a densely-noded map from calling a legitimately long
--- straight a hole.
MapReady.SPAN_FACTOR = 3
MapReady.SPAN_FLOOR = 60
--- The chain has not reached the arrival point at all if its nearest node is further than this.
MapReady.NEAR_STUDS = 200
MapReady.GROUND_UP = 20
MapReady.GROUND_DOWN = 250

--- Is there anything solid under `at`? True of a grid pad, a training floor and a lobby slab alike,
--- which is why it is the half of the test that runs everywhere.
function MapReady.ground(at: Vector3, ignore: { Instance }?): boolean
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore or {}
	params.IgnoreWater = true
	return Workspace:Raycast(at + Vector3.yAxis * MapReady.GROUND_UP,
		Vector3.yAxis * -(MapReady.GROUND_UP + MapReady.GROUND_DOWN), params) ~= nil
end

-- What counts as a gap in THIS chain: the median step, scaled. Median rather than mean because a chain
-- with holes in it is exactly the input here, and holes drag a mean up until they stop looking like
-- holes at all.
local function holeSpan(positions: { Vector3 }): number
	local spans: { number } = {}
	for i = 2, #positions do
		table.insert(spans, (positions[i] - positions[i - 1]).Magnitude)
	end
	if #spans == 0 then
		return MapReady.SPAN_FLOOR
	end
	table.sort(spans)
	local median = spans[(#spans + 1) // 2]
	return math.max(MapReady.SPAN_FLOOR, median * MapReady.SPAN_FACTOR)
end

-- Re-reading the chain is the expensive half (a pass over every RoadNode, a sort, then the median),
-- and the callers poll: the transition cover asks 20x a second. The streamed set does not change
-- anywhere near that fast, so the read is cached per map for CACHE_TTL and the walk below runs on it.
-- Weak keys: an arena that is torn down takes its entry with it.
local CACHE_TTL = 0.4
type Chain = { at: number, path: RoadPath.Path?, hole: number }
local cache: { [Instance]: Chain } = setmetatable({}, { __mode = "k" }) :: any

local function chainOf(gameLogic: Instance): (RoadPath.Path?, number)
	local now = os.clock()
	local hit = cache[gameLogic]
	if hit and now - hit.at < CACHE_TTL then
		return hit.path, hit.hole
	end
	local path = RoadPath.read(gameLogic)
	local hole = if path then holeSpan(path.positions) else MapReady.SPAN_FLOOR
	cache[gameLogic] = { at = now, path = path, hole = hole }
	return path, hole
end

--- (ready, studs of unbroken road found). A map with no authored chain answers ready with 0 — there is
--- nothing to wait for and the ground test above is the whole gate.
function MapReady.roadAhead(gameLogic: Instance?, at: Vector3, studs: number?): (boolean, number)
	if not gameLogic then
		return false, 0
	end
	local expected = gameLogic:GetAttribute(MapReady.NODE_ATTR)
	if typeof(expected) ~= "number" or expected < 2 then
		return true, 0
	end
	local path, hole = chainOf(gameLogic)
	if not path then
		return false, 0
	end
	local positions = path.positions
	local n = #positions
	local idx = RoadPath.nearestIndex(path, at)
	if (positions[idx] - at).Magnitude > MapReady.NEAR_STUDS then
		return false, 0
	end
	local want = studs or MapReady.ROAD_AHEAD
	local acc = 0
	local i = idx
	while acc < want do
		local nextIdx = i + 1
		if nextIdx > n then
			if not path.loop then
				break -- the end of a point-to-point track is as far ahead as there is
			end
			nextIdx = 1
		end
		local span = (positions[nextIdx] - positions[i]).Magnitude
		if span > hole then
			return false, acc
		end
		acc += span
		i = nextIdx
		if i == idx then
			break
		end
	end
	return true, acc
end

--- (ready, why). `why` names the gate that is still holding, because "the cover sat there for eight
--- seconds" is unactionable without it.
function MapReady.check(gameLogic: Instance?, at: Vector3, ignore: { Instance }?, studs: number?): (boolean, string)
	if not gameLogic then
		return false, "the map's GameLogic has not reached this client"
	end
	if not MapReady.ground(at, ignore) then
		return false, "no ground streamed under the arrival point"
	end
	local ok, found = MapReady.roadAhead(gameLogic, at, studs)
	if not ok then
		return false, string.format("only %d studs of road ahead have streamed", math.floor(found))
	end
	return true, "ground and road are here"
end

return MapReady
