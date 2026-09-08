--!strict
--@title: BotHazards
--[[@description:
	Where the solid hazards of a hard map sit, in the units BotPilot drives in: studs off the road
	centre at a node index. Boulders are the only thing on a race map a kart cannot drive through,
	and every bot solves the SAME racing line -- so on a hard variant the whole field aimed at the
	same rock, crashed, reversed off it, aimed at it again, and was teleported back on the road.

	Built once per layer off the Boulder tag and scoped to that layer's road path by distance, which
	is also what keeps one arena's rocks out of another's index.

	Pure helper: no Init/Start. BotDriver owns the cache lifetime (clear on teardown).
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ObstacleConfig = require(ReplicatedStorage.Config.ObstacleConfig)
local Log = require(ReplicatedStorage.Scripts.Log)
local BotConfig = require(ReplicatedStorage.Config.BotConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local RoadPath = Import("Scripts/RoadPath")

local HAZ = BotConfig.Hazards

local BotHazards = {}

type Rock = { lat: number, clear: number }
export type Index = { byNode: { [number]: { Rock } }, spacing: number, nodes: number, count: number }

local byLayer: { [string]: Index } = {}

-- Half the part's XZ diagonal: rotation-proof without asking for a bounding box per rock, and erring
-- wide is the right way to err for something that stops a kart dead.
local function radiusOf(part: BasePart): number
	return 0.5 * Vector3.new(part.Size.X, 0, part.Size.Z).Magnitude
end

local function partsOf(inst: Instance, out: { BasePart })
	if inst:IsA("BasePart") then
		table.insert(out, inst)
		return
	end
	for _, d in inst:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(out, d)
		end
	end
end

local function build(path: RoadPath.Path): Index
	local positions = path.positions
	local index: Index = { byNode = {}, spacing = RoadPath.meanSpacing(path), nodes = #positions, count = 0 }
	local parts: { BasePart } = {}
	for _, inst in CollectionService:GetTagged(ObstacleConfig.BOULDER_TAG) do
		if inst:IsDescendantOf(workspace) then
			partsOf(inst, parts)
		end
	end
	for _, part in parts do
		local pos = part.Position
		local idx = RoadPath.nearestIndex(path, pos)
		local node = positions[idx]
		if not node or (Vector3.new(pos.X - node.X, 0, pos.Z - node.Z)).Magnitude > HAZ.MaxFromRoad then
			continue -- another arena's copy, or scenery nowhere near the line
		end
		local heading = RoadPath.headingAt(path, node)
		if not heading then
			continue
		end
		local sideDir = Vector3.new(-heading.Z, 0, heading.X)
		local d = pos - node
		local bucket = index.byNode[idx]
		if not bucket then
			bucket = {}
			index.byNode[idx] = bucket
		end
		table.insert(bucket, { lat = d.X * sideDir.X + d.Z * sideDir.Z, clear = radiusOf(part) + HAZ.Clearance })
		index.count += 1
	end
	return index
end

-- nil when the layer's map carries no boulders, which is every normal map: the pilot then pays a
-- table lookup per corner solve and nothing else.
function BotHazards.forLayer(layer: string, path: RoadPath.Path?): Index?
	if not path or #path.positions < 2 then
		return nil
	end
	local index = byLayer[layer]
	if not index then
		index = build(path)
		byLayer[layer] = index
		Log.printf("[BotHazards] %s: %d boulders near the racing line", layer, index.count)
	end
	return if index.count > 0 then index else nil
end

function BotHazards.clear(layer: string)
	byLayer[layer] = nil
end

-- Studs to shift `natural` (this bot's own line, offset from the road centre) by to miss the first
-- rock it would otherwise drive into. Zero when the line is already clear.
--
-- Only the NEAREST blocking rock is answered. Summing every rock ahead cancels a pair flanking a gap
-- and aims the bot at the rock between them; clearing them one at a time threads it.
function BotHazards.avoid(index: Index, nodeIdx: number, natural: number): number
	local ahead = math.max(1, math.round(HAZ.Lookahead / index.spacing))
	-- From one node BACK: at Desert's 49-stud spacing a rock the bot has just indexed past can still be
	-- beside it, and dropping the dodge there puts the tail of the kart into it.
	for k = -1, ahead do
		local at = nodeIdx + k
		if at < 1 then
			continue
		end
		if at > index.nodes then
			at = (at - 1) % index.nodes + 1
		end
		local bucket = index.byNode[at]
		if not bucket then
			continue
		end
		local best, bestShift = math.huge, 0
		for _, rock in bucket do
			local gap = natural - rock.lat
			if math.abs(gap) >= rock.clear then
				continue
			end
			-- Pass either side; take the shorter move, unless it lanes the bot off the road -- past the
			-- verge the rock is the cheaper hit.
			local left, right = rock.lat - rock.clear, rock.lat + rock.clear
			local shift = if math.abs(left - natural) <= math.abs(right - natural) then left - natural else right - natural
			if math.abs(natural + shift) > HAZ.Max then
				local other = if shift == left - natural then right - natural else left - natural
				if math.abs(natural + other) <= HAZ.Max then
					shift = other
				end
			end
			if math.abs(shift) < best then
				best, bestShift = math.abs(shift), shift
			end
		end
		if best < math.huge then
			return math.clamp(bestShift, -HAZ.Shift, HAZ.Shift)
		end
	end
	return 0
end

return BotHazards
