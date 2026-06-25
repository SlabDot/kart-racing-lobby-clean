--@title: MapInstance
--[[@description:
	One loaded race map, as an independent handle — the multi-match building block. A clone of
	a ReplicatedStorage.Assets.Maps template, placed either at its baked world coordinates
	(offset = 0) or translated to a free "arena slot" region (a big offset into empty space) so
	MULTIPLE maps — including duplicates of the same map — can be live in one server at once
	without overlapping. Each handle exposes its own spawns / lap line / checkpoints / fall-
	rescue plane, so a Match drives one of these instead of the single global MapService.CurrentMap.

	Maps are tens of thousands of studs apart per slot, so (with StreamingEnabled) clients only
	stream their own arena and the kart contact octree never sees another match's karts.

	Constructor returns a closure-table handle (matching the KartService Lifecycle pattern — no
	metatables), or nil if the map is unusable (no spawns / no lap line).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MapConfig = require(ReplicatedStorage.Config.MapConfig)

local MapInstance = {}

-- Marker parts (KillPlane, Checkpoints) are logic anchors: never let a stray CanCollide wall a
-- kart, and hide them in play.
local function scrubMarker(inst: Instance)
	for _, p in inst:GetDescendants() do
		if p:IsA("BasePart") then
			p.CanCollide, p.CanQuery, p.CanTouch, p.Transparency = false, false, false, 1
		end
	end
	if inst:IsA("BasePart") then
		inst.CanCollide, inst.CanQuery, inst.CanTouch, inst.Transparency = false, false, false, 1
	end
end

-- Spawn<n> parts in numeric order.
local function spawnPartsOf(gameLogic: Instance?): { BasePart }
	local folder = gameLogic and gameLogic:FindFirstChild("SpawnLocations")
	if not folder then
		return {}
	end
	local byIndex: { [number]: BasePart } = {}
	for _, child in folder:GetChildren() do
		if child:IsA("BasePart") then
			local i = tonumber(child.Name:match("^Spawn(%d+)$"))
			if i then
				byIndex[i] = child
			end
		end
	end
	local ordered: { BasePart } = {}
	local i = 1
	while byIndex[i] do
		ordered[i] = byIndex[i]
		i += 1
	end
	return ordered
end

-- AABB Y extent over the map's parts (a Folder map has no GetBoundingBox).
local function boundsY(root: Instance): (number?, number?)
	local minY, maxY = math.huge, -math.huge
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			local half = d.Size.Y * 0.5
			minY = math.min(minY, d.Position.Y - half)
			maxY = math.max(maxY, d.Position.Y + half)
		end
	end
	if minY == math.huge then
		return nil, nil
	end
	return (minY + maxY) * 0.5, maxY - minY
end

-- Shift every part of an anchored map clone by `offset` (maps are baked + anchored, so moving
-- each part by the same vector preserves all relative geometry — markers, decor, spawns ride along).
local function translate(root: Instance, offset: Vector3)
	if offset.Magnitude < 1e-3 then
		return
	end
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			d.Position += offset
		end
	end
end

export type Handle = {
	name: string,
	offset: Vector3,
	root: Instance,
	gameLogic: () -> Instance?,
	getSpawnParts: () -> { BasePart },
	getLapDetection: () -> BasePart?,
	getFallRescueY: () -> number?,
	destroy: () -> (),
}

-- Build a live map under `parent` (e.g. a per-match Folder). offset nil/zero = baked coords.
-- Returns nil (and cleans up) if the map has no spawn pads or no lap line.
function MapInstance.new(template: Instance, parent: Instance, mapName: string, offset: Vector3?): Handle?
	local off = offset or Vector3.zero
	local clone = template:Clone()
	translate(clone, off)
	clone.Parent = parent

	local gameLogic = clone:FindFirstChild("GameLogic")
	local spawns = spawnPartsOf(gameLogic)
	local lap = gameLogic and gameLogic:FindFirstChild("LapDetection")
	local lapPart = (lap and lap:IsA("BasePart")) and lap or nil
	if #spawns == 0 or not lapPart then
		warn(`[MapInstance] '{mapName}' unusable (spawns={#spawns}, lap={lapPart ~= nil}) — discarded`)
		clone:Destroy()
		return nil
	end

	if gameLogic then
		local kill = gameLogic:FindFirstChild("KillPlane")
		if kill then
			scrubMarker(kill)
		end
		local cps = gameLogic:FindFirstChild("Checkpoints")
		if cps then
			scrubMarker(cps)
		end
	end

	local self: Handle = {
		name = mapName,
		offset = off,
		root = clone,
	} :: any

	function self.gameLogic()
		return clone:FindFirstChild("GameLogic")
	end
	function self.getSpawnParts()
		return spawnPartsOf(clone:FindFirstChild("GameLogic"))
	end
	function self.getLapDetection()
		local gl = clone:FindFirstChild("GameLogic")
		local p = gl and gl:FindFirstChild("LapDetection")
		return (p and p:IsA("BasePart")) and p or nil
	end
	function self.getFallRescueY()
		local gl = clone:FindFirstChild("GameLogic")
		local killPlane = gl and gl:FindFirstChild("KillPlane")
		if killPlane and killPlane:IsA("BasePart") then
			return killPlane.Position.Y + killPlane.Size.Y / 2
		end
		local centerY, sizeY = boundsY(clone)
		if not centerY then
			return nil
		end
		local cfg = MapConfig.Get(mapName)
		local margin = (cfg and cfg.FallRescueBelowMap) or 30
		return (centerY :: number) - (sizeY :: number) / 2 - margin
	end
	function self.destroy()
		clone:Destroy()
	end

	return self
end

return MapInstance
