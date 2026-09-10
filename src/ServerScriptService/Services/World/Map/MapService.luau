--@title: MapService
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Loads/unloads race maps. Clones the chosen map from the map library into
	Workspace.CurrentMap at its baked world position (fixed coordinates, so
	LapDetection/SpawnLocations/decor land as placed). Exposes the LapDetection
	part and the SpawnLocations parts in numeric order for LapService /
	RoundService.

	WHERE THE LIBRARY LIVES: ServerStorage.Maps, falling back to the old
	ReplicatedStorage.Assets.Maps. ServerStorage is the right home and the
	fallback only exists so a place that hasn't moved yet still runs -- maps are
	cloned HERE, on the server, and the clone replicates from Workspace on its
	own. A copy in ReplicatedStorage is therefore downloaded by every client at
	join, in full, for something no client code ever reads (measured: 14,214
	instances, 65% of everything in ReplicatedStorage). Worse, ReplicatedStorage
	is never streamed, so parking maps there opts the single biggest thing in the
	game out of StreamingEnabled.

	Optional map content under GameLogic (both fully optional, features degrade):
	  KillPlane   -- BasePart marker; its TOP face Y is the fall-rescue plane.
	                 Collision/visibility are scrubbed at load. Without it the
	                 plane is the map's bounding-box bottom - FallRescueBelowMap.
	  Checkpoints -- Folder of Checkpoint1..N BaseParts laid along the track in
	                 racing order (LapDetection sits between N and 1). Drives the
	                 client WRONG WAY indicator; also scrubbed at load.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")

local MapConfig = require(ReplicatedStorage.Config.MapConfig)
local MapInstance = require(script.Parent.MapInstance)

local MapService = {}

local mapsFolder: Instance? = nil
local warnedLegacyHome = false

-- The map library, wherever it currently lives. Re-resolved on miss (it may sync in after Init) and
-- cached once found. ANY caller that needs to look a map up by name goes through this, so there is
-- one answer to "where are the maps" rather than four copies of the path.
function MapService.library(): Instance?
	if mapsFolder and mapsFolder.Parent then
		return mapsFolder
	end
	mapsFolder = ServerStorage:FindFirstChild("Maps")
	if mapsFolder then
		return mapsFolder
	end
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	mapsFolder = assets and assets:FindFirstChild("Maps")
	if mapsFolder and not warnedLegacyHome then
		warnedLegacyHome = true
		warn(`[{script.Name}]: maps are still in ReplicatedStorage.Assets.Maps — every client downloads`
			.. ` them at join and none of them read it. Move the folder to ServerStorage.Maps.`)
	end
	return mapsFolder
end
local arenasFolder: Folder? = nil
local currentFolder: Folder
-- The live map root: a Folder (preferred) or a Model. Both clone as-is at their
-- baked world coordinates; the only Model-only API we relied on was
-- GetBoundingBox, replaced by mapBounds() below so a Folder works identically.
local currentMap: Instance? = nil
local currentName: string? = nil

-- A map root is anything carrying the GameLogic contract — a Folder or a Model.
local function isMapRoot(inst: Instance?): boolean
	return inst ~= nil and (inst:IsA("Folder") or inst:IsA("Model"))
end

-- AABB over every BasePart under `root` (works for a Folder, which has no
-- GetBoundingBox). Returns (centerY, sizeY) — the only axis the fall plane needs.
-- nil when the map has no parts.
local function mapBoundsY(root: Instance): (number?, number?)
	local minY, maxY = math.huge, -math.huge
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			local half = d.Size.Y * 0.5
			-- Use the part's own Y extent; ignore rotation (good enough for a
			-- floor-ward rescue plane, and cheap).
			local y = d.Position.Y
			minY = math.min(minY, y - half)
			maxY = math.max(maxY, y + half)
		end
	end
	if minY == math.huge then
		return nil, nil
	end
	return (minY + maxY) * 0.5, maxY - minY
end

function MapService:Init()
	-- Resolve defensively: warn and leave nil (Load guards) rather than erroring
	-- out of Init and aborting currentFolder setup.
	if not MapService.library() then
		warn(`[{script.Name}]: no map library found - create ServerStorage.Maps (a Folder of map Folders) before races can load`)
	end

	local existing = workspace:FindFirstChild("CurrentMap")
	if existing then
		existing:Destroy()
	end

	currentFolder = Instance.new("Folder")
	currentFolder.Name = "CurrentMap"
	currentFolder.Parent = workspace
end

function MapService:Start() end

-- Verify the map contract (GameLogic + LapDetection + SpawnLocations/Spawn<n>),
-- warning on the exact missing piece. Returns spawn-part count (0 = unusable).
local function validateMap(root: Instance, mapName: string): number
	local gameLogic = root:FindFirstChild("GameLogic")
	if not gameLogic then
		warn(`[{script.Name}]: map '{mapName}' has no GameLogic folder`)
		return 0
	end
	local lap = gameLogic:FindFirstChild("LapDetection")
	if not (lap and lap:IsA("BasePart")) then
		warn(`[{script.Name}]: map '{mapName}' GameLogic has no LapDetection BasePart`)
	end
	local spawns = gameLogic:FindFirstChild("SpawnLocations")
	if not spawns then
		warn(`[{script.Name}]: map '{mapName}' GameLogic has no SpawnLocations folder`)
		return 0
	end
	local count = 0
	for _, child in spawns:GetChildren() do
		if child:IsA("BasePart") and child.Name:match("^Spawn(%d+)$") then
			count += 1
		end
	end
	if count == 0 then
		warn(`[{script.Name}]: map '{mapName}' SpawnLocations has no Spawn<n> parts`)
	end
	return count
end

-- `offset` translates the clone away from its baked coordinates, and callers should pass one: the
-- authored maps sit 664-707 studs from Workspace.Lobby (Desert intersects Workspace.Training), so a
-- map loaded at baked coords is inside every lobby player's streaming radius and everything racing on
-- it replicates to people who are not in it. Real matches never come through here (they take an
-- arena slot via LoadInstance); this is the legacy/debug single-map path.
function MapService:Load(mapName: string, offset: Vector3?): Instance?
	-- Re-resolve lazily: the library may have synced in after Init ran.
	local library = MapService.library()
	if not library then
		warn(`[{script.Name}]: cannot load '{mapName}' - no map library (ServerStorage.Maps) found`)
		return nil
	end
	local template = library:FindFirstChild(MapConfig.FolderName(mapName))
	-- A map is a Folder (preferred) or a Model — anything carrying GameLogic.
	if not template or not isMapRoot(template) then
		warn(`[{script.Name}]: no map named '{mapName}' (Folder/Model) in {library:GetFullName()}`)
		return nil
	end

	MapService:Unload()

	-- Lazy-ensure the holder: in the lobby place MapService is MatchOnly so its :Init() (which
	-- creates CurrentMap) is skipped, but MatchManager still loads the shared map through here.
	if not currentFolder or not currentFolder.Parent then
		currentFolder = (workspace:FindFirstChild("CurrentMap") :: Folder?) or Instance.new("Folder")
		currentFolder.Name = "CurrentMap"
		currentFolder.Parent = workspace
	end

	local clone = template:Clone()
	MapInstance.applyVariant(clone, mapName)
	MapInstance.translate(clone, offset or Vector3.zero)
	clone.Parent = currentFolder

	currentMap = clone
	currentName = mapName

	-- An unusable map (no spawn pads / no lap line) must FAIL the load — returning
	-- it anyway would run a 60s race nobody can spawn into or score in. RoundService
	-- already skips the round cleanly when Load returns nil.
	local spawnCount = validateMap(clone, mapName)
	if spawnCount == 0 or not MapService:GetLapDetection() then
		MapService:Unload()
		return nil
	end

	MapInstance.prepGameLogic(clone:FindFirstChild("GameLogic"))

	return clone
end

-- MULTI-MATCH: load an INDEPENDENT map handle (see MapInstance) under Workspace.Arenas, at its
-- baked coords (offset nil) or a free arena-slot offset for a duplicate. Coexists with other
-- instances and with the legacy single CurrentMap, so several matches can run in one server.
-- Returns a MapInstance.Handle, or nil if the map is unusable.
function MapService:LoadInstance(mapName: string, offset: Vector3?, layerId: string?): MapInstance.Handle?
	local library = MapService.library()
	local template = library and library:FindFirstChild(MapConfig.FolderName(mapName))
	if not template or not isMapRoot(template) then
		warn(`[{script.Name}]: LoadInstance — no map '{mapName}' (Folder/Model) in the map library`)
		return nil
	end
	if not arenasFolder or not arenasFolder.Parent then
		arenasFolder = Instance.new("Folder")
		arenasFolder.Name = "Arenas"
		arenasFolder.Parent = workspace
	end
	return MapInstance.new(template, arenasFolder, mapName, offset, layerId)
end

-- True if `mapName` has a loadable asset (exists AND carries GameLogic). Vote-candidate
-- selection filters on this so a config entry without a real map folder can't be picked.
function MapService:Exists(mapName: string): boolean
	local library = MapService.library()
	local template = library and library:FindFirstChild(MapConfig.FolderName(mapName))
	return template ~= nil and isMapRoot(template)
end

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

-- World Y below which a racing kart should be rescued back onto the road.
-- Explicit GameLogic.KillPlane marker wins (its top face); otherwise the map's
-- bounding-box bottom minus the per-map FallRescueBelowMap margin. Nil = no map.
function MapService:GetFallRescueY(): number?
	if not currentMap then
		return nil
	end
	local planeTop = killPlaneTopY(currentMap:FindFirstChild("GameLogic"))
	if planeTop then
		return planeTop
	end
	-- Manual AABB (Folder has no GetBoundingBox).
	local centerY, sizeY = mapBoundsY(currentMap)
	if not centerY then
		return nil
	end
	local cfg = currentName and MapConfig.Get(currentName)
	local margin = (cfg and cfg.FallRescueBelowMap) or 30
	return (centerY :: number) - (sizeY :: number) / 2 - margin
end

function MapService:Unload()
	if currentMap then
		currentMap:Destroy()
	end
	currentMap = nil
	currentName = nil
end

function MapService:GetCurrent(): (string?, Instance?, Instance?)
	if not currentMap then
		return nil, nil, nil
	end
	return currentName, currentMap, currentMap:FindFirstChild("GameLogic")
end

function MapService:GetLapDetection(): BasePart?
	local _, _, gameLogic = MapService:GetCurrent()
	if not gameLogic then
		return nil
	end

	local part = gameLogic:FindFirstChild("LapDetection")
	if part and part:IsA("BasePart") then
		return part
	end
	return nil
end

function MapService:GetSpawnParts(): { BasePart }
	local _, _, gameLogic = MapService:GetCurrent()
	if not gameLogic then
		return {}
	end

	local folder = gameLogic:FindFirstChild("SpawnLocations")
	if not folder then
		return {}
	end

	local parts: { [number]: BasePart } = {}
	for _, child in folder:GetChildren() do
		if child:IsA("BasePart") then
			local index = tonumber(child.Name:match("^Spawn(%d+)$"))
			if index then
				parts[index] = child
			end
		end
	end

	local ordered: { BasePart } = {}
	local i = 1
	while parts[i] do
		ordered[i] = parts[i]
		i += 1
	end
	return ordered
end

return MapService
