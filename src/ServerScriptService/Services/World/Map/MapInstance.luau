--@title: MapInstance
--[[@description:
	One loaded race map, as an independent handle — the multi-match building block. A clone of
	a map-library template (see MapService.library), placed either at its baked world coordinates
	(offset = 0) or translated to a free "arena slot" region (a big offset into empty space) so
	MULTIPLE maps — including duplicates of the same map — can be live in one server at once
	without overlapping. Each handle exposes its own spawns / lap line / checkpoints / fall-
	rescue plane, so a Match drives one of these instead of the single global MapService.CurrentMap.

	Maps are tens of thousands of studs apart per slot, so (with StreamingEnabled) clients only
	stream their own arena and the kart contact octree never sees another match's karts.

	Constructor returns a closure-table handle (matching the KartService Lifecycle pattern — no
	metatables), or nil if the map is unusable (no spawns / no lap line).
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local MapConfig = require(ReplicatedStorage.Config.MapConfig)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MapReady = require(ReplicatedStorage.Scripts.MapReady)
local Import = require(script:FindFirstAncestor("Services").Import)

local MapInstance = {}

local STASH_FOLDER = "ArenaPropStash"

-- Lift the authored knock-props out of a SHARED clone before it is parented, so nobody ever sees the
-- originals: they have no single owner, and each match gets a copy of this instead (acquireProps).
-- Lazy import -- the prop service owns the tag list and requiring it up here would tie map loading to
-- a service that loads later.
local function stashProps(clone: Instance, mapName: string): Folder?
	local tags = Import("InteractiblePropService").tags()
	local stash: Folder? = nil
	for _, inst in clone:GetDescendants() do
		if not inst:IsDescendantOf(clone) then
			continue -- already moved with a tagged ancestor
		end
		for _, tag in tags do
			if CollectionService:HasTag(inst, tag) then
				if not stash then
					local f = Instance.new("Folder")
					f.Name = `{STASH_FOLDER}_{mapName}`
					f.Parent = ServerStorage
					stash = f
				end
				inst.Parent = stash
				break
			end
		end
	end
	return stash
end

--- Make a fresh clone into the variant `mapName` asks for: a normal map drops the obstacle folder
--- whole. MUST run before stashProps -- the hard set carries tagged props of its own, and stashing
--- first would hand a normal race barrels it deleted a line later.
function MapInstance.applyVariant(clone: Instance, mapName: string)
	if MapConfig.HasObstacles(mapName) then
		return
	end
	local obstacles = clone:FindFirstChild(MapConfig.ObstacleFolder)
	if obstacles then
		obstacles:Destroy()
	end
end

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

local function scrubCollision(inst: Instance)
	for _, p in inst:GetDescendants() do
		if p:IsA("BasePart") then
			p.CanCollide, p.CanQuery, p.CanTouch = false, false, false
		end
	end
	if inst:IsA("BasePart") then
		inst.CanCollide, inst.CanQuery, inst.CanTouch = false, false, false
	end
end

-- Hidden entirely: nothing reads their look in play.
local HIDDEN_MARKERS = { "KillPlane", "KillVolumes", "Checkpoints", "Showcase", "RoadNodes" }
-- Collision-only: an anchored CanCollide pad lands in the Track group (see classifyTrackPart) and
-- becomes a wall on the grid / finish line, but their authored look can be real track art, so it
-- stays. Lap + progress detection is position-based, never .Touched.
local PASSIVE_MARKERS = { "SpawnLocations", "LapDetection" }

-- Every map load path must run this: geometry the kart sim should drive straight through.
function MapInstance.prepGameLogic(gameLogic: Instance?)
	if not gameLogic then
		return
	end
	for _, name in HIDDEN_MARKERS do
		local f = gameLogic:FindFirstChild(name)
		if f then
			scrubMarker(f)
		end
	end
	for _, name in PASSIVE_MARKERS do
		local f = gameLogic:FindFirstChild(name)
		if f then
			scrubCollision(f)
		end
	end
	-- The client's arrival test (MapReady) counts the road nodes it has received against this. Without
	-- it a chain that has not streamed yet is indistinguishable from a map that never had one.
	local nodes = gameLogic:FindFirstChild("RoadNodes")
	local count = 0
	if nodes then
		for _, p in nodes:GetChildren() do
			if p:IsA("BasePart") then
				count += 1
			end
		end
	end
	gameLogic:SetAttribute(MapReady.NODE_ATTR, count)
	if count < 2 then
		warn(`[MapInstance]: '{gameLogic.Parent and gameLogic.Parent.Name or "?"}' has no RoadNodes chain`
			.. " — bots steer by it, and clients cannot tell whether the track has streamed in before the"
			.. " race starts (MapReady falls back to a bare ground check). Run the RoadPath plugin on it.")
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
-- A map may ship more than one part named KillPlane (a duplicate left over from authoring, or a slab
-- meant as an off-road kill volume). The LOWEST top face is the only one that can be the plane: a
-- higher one sits over the road itself and rescues every kart on the track, for ever.
local function killPlaneTopY(gameLogic: Instance?): number?
	if not gameLogic then
		return nil
	end
	local top: number? = nil
	for _, child in gameLogic:GetChildren() do
		if child.Name == "KillPlane" and child:IsA("BasePart") then
			local y = child.Position.Y + child.Size.Y / 2
			top = if top then math.min(top, y) else y
		end
	end
	return top
end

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
function MapInstance.translate(root: Instance, offset: Vector3)
	if offset.Magnitude < 1e-3 then
		return
	end
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			d.Position += offset
		end
	end
end

export type FlagNodes = { rig: Model, spawn: BasePart, center: BasePart }

export type Handle = {
	name: string,
	offset: Vector3,
	root: Instance,
	gameLogic: () -> Instance?,
	getSpawnParts: () -> { BasePart },
	getLapDetection: () -> BasePart?,
	getFlagMarshal: () -> FlagNodes?,
	getFallRescueY: () -> number?,
	destroy: () -> (),
}

-- The flag marshal (GameLogic.FlagMarshal): Rig + Spawn + Center markers. Scrub the markers, make
-- the rig passive, and PARK it out of sight — FlagMarshal walks it back in at the countdown, so it
-- must not be standing on the line through voting/selection.
local function prepFlagMarshal(gameLogic: Instance?): FlagNodes?
	local folder = gameLogic and gameLogic:FindFirstChild("FlagMarshal")
	if not folder then
		return nil
	end
	local rig = folder:FindFirstChild("Rig")
	local spawn = folder:FindFirstChild("Spawn")
	local center = folder:FindFirstChild("Center")
	if not (rig and rig:IsA("Model") and spawn and spawn:IsA("BasePart") and center and center:IsA("BasePart")) then
		return nil
	end
	scrubMarker(spawn)
	scrubMarker(center)
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			d.CanCollide, d.CanQuery, d.CanTouch = false, false, false
		end
	end
	rig:PivotTo(rig:GetPivot() + Vector3.new(0, -500, 0))
	return { rig = rig, spawn = spawn, center = center }
end

-- Build a live map under `parent` (e.g. a per-match Folder). offset nil/zero = baked coords.
-- `layerId` stamps the arena with the match it belongs to, under the SAME attribute a kart carries,
-- so anything living in the map (knock-props today) can find its layer by walking up. Set before
-- parenting: tagged content inside the clone is discovered the instant it enters the DataModel, and
-- a discovery that ran before the stamp would read the arena as free-roam.
-- Returns nil (and cleans up) if the map has no spawn pads or no lap line.
function MapInstance.new(template: Instance, parent: Instance, mapName: string, offset: Vector3?, layerId: string?): Handle?
	local off = offset or Vector3.zero
	local clone = template:Clone()
	MapInstance.applyVariant(clone, mapName)
	MapInstance.translate(clone, off)
	if layerId and layerId ~= "" then
		clone:SetAttribute(MatchLayer.KART_ATTR, layerId)
	end
	local propStash = if layerId and layerId ~= "" then nil else stashProps(clone, mapName)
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

	-- Showcase (victory markers) is hidden here too; PodiumShowcase still reads their CFrames.
	MapInstance.prepGameLogic(gameLogic)

	local flagNodes = prepFlagMarshal(gameLogic)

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
	function self.getFlagMarshal()
		return flagNodes
	end
	-- A SHARED arena (no layer stamp: several matches on one clone) has one authored marshal rig and
	-- several start sequences to run on it, so each match gets its own copy, stamped and streamed like
	-- a kart -- PersistentPerPlayer reaches only the players the caller pins. Returns the nodes plus
	-- the teardown for whatever it had to build. An exclusive arena just uses the authored rig.
	function self.acquireFlagMarshal(layerId: string?): (FlagNodes?, (() -> ())?)
		if not flagNodes or clone:GetAttribute(MatchLayer.KART_ATTR) ~= nil then
			return flagNodes, nil
		end
		if not layerId or layerId == "" then
			return flagNodes, nil
		end
		local rig = flagNodes.rig:Clone()
		rig.ModelStreamingMode = Enum.ModelStreamingMode.PersistentPerPlayer
		rig:SetAttribute(MatchLayer.KART_ATTR, layerId)
		-- He is not a kart and not a player, so the client's visibility pass has no other handle on him:
		-- without the tag every match on this clone watches every other match's marshal walk the line.
		CollectionService:AddTag(rig, MatchLayer.LAYER_RIG_TAG)
		rig.Parent = flagNodes.rig.Parent
		return { rig = rig, spawn = flagNodes.spawn, center = flagNodes.center }, function()
			rig:Destroy()
		end
	end
	-- This match's own copy of the arena's knock-props, stamped and streamed like the marshal rig
	-- above, so a barrel one race knocks over is still standing in the race sharing the clone. An
	-- exclusive arena keeps its authored props in place and gets nothing here. Returns the container
	-- (for MatchStreaming) and its teardown.
	function self.acquireProps(layerId: string?): (Model?, (() -> ())?)
		if not propStash or not layerId or layerId == "" then
			return nil, nil
		end
		local container = Instance.new("Model")
		container.Name = `Props_{layerId}`
		for _, inst in propStash:GetChildren() do
			inst:Clone().Parent = container
		end
		container:SetAttribute(MatchLayer.KART_ATTR, layerId)
		container.ModelStreamingMode = Enum.ModelStreamingMode.PersistentPerPlayer
		-- PersistentPerPlayer cannot DENY: the arena region is open to every match sharing the clone, so
		-- without this tag each match sees every other match's copy standing in the same spot. Collision
		-- is already handled (G.LayeredProp); this is the visibility half.
		CollectionService:AddTag(container, MatchLayer.LAYER_RIG_TAG)
		container.Parent = clone -- stamped FIRST, so the props register off this stamp, not off nothing
		Import("InteractiblePropService").scan(container)
		return container, function()
			container:Destroy()
		end
	end
	function self.getFallRescueY()
		local planeTop = killPlaneTopY(clone:FindFirstChild("GameLogic"))
		if planeTop then
			return planeTop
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
		if propStash then
			propStash:Destroy()
		end
	end

	return self
end

return MapInstance
