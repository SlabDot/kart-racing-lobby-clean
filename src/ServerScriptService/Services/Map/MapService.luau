--@title: MapService
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Loads/unloads race maps. Clones the chosen map from
	ReplicatedStorage.Assets.Maps into Workspace.CurrentMap at its baked world
	position (fixed coordinates, so LapDetection/SpawnLocations/decor land as
	placed). Exposes the LapDetection part and the SpawnLocations parts in
	numeric order for LapService / RoundService.

	Optional map content under GameLogic (both fully optional, features degrade):
	  KillPlane   -- BasePart marker; its TOP face Y is the fall-rescue plane.
	                 Collision/visibility are scrubbed at load. Without it the
	                 plane is the map's bounding-box bottom - FallRescueBelowMap.
	  Checkpoints -- Folder of Checkpoint1..N BaseParts laid along the track in
	                 racing order (LapDetection sits between N and 1). Drives the
	                 client WRONG WAY indicator; also scrubbed at load.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MapConfig = require(ReplicatedStorage.Config.MapConfig)
local MapInstance = require(script.Parent.MapInstance)

local MapService = {}

local mapsFolder: Instance? = nil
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
	-- Resolve Assets.Maps defensively: warn and leave nil (Load guards) rather
	-- than erroring out of Init and aborting currentFolder setup.
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	mapsFolder = assets and assets:FindFirstChild("Maps")
	if not mapsFolder then
		warn(`[{script.Name}]: ReplicatedStorage.Assets.Maps not found - create it (a Folder of map Folders) before races can load`)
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

function MapService:Load(mapName: string): Instance?
	-- Re-resolve lazily: Assets.Maps may have synced in after Init ran.
	if not mapsFolder then
		local assets = ReplicatedStorage:FindFirstChild("Assets")
		mapsFolder = assets and assets:FindFirstChild("Maps")
	end
	if not mapsFolder then
		warn(`[{script.Name}]: cannot load '{mapName}' - ReplicatedStorage.Assets.Maps is missing`)
		return nil
	end
	local template = mapsFolder:FindFirstChild(mapName)
	-- A map is a Folder (preferred) or a Model — anything carrying GameLogic.
	if not template or not isMapRoot(template) then
		warn(`[{script.Name}]: no map named '{mapName}' (Folder/Model) in {mapsFolder:GetFullName()}`)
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

	-- Marker parts (KillPlane, Checkpoints) are logic anchors, not geometry: make
	-- sure a forgotten CanCollide can't wall a kart, and hide them in live play.
	local gameLogic = clone:FindFirstChild("GameLogic")
	if gameLogic then
		local function scrubMarker(inst: Instance)
			for _, p in inst:GetDescendants() do
				if p:IsA("BasePart") then
					p.CanCollide = false
					p.CanQuery = false
					p.CanTouch = false
					p.Transparency = 1
				end
			end
			if inst:IsA("BasePart") then
				inst.CanCollide = false
				inst.CanQuery = false
				inst.CanTouch = false
				inst.Transparency = 1
			end
		end
		local killPlane = gameLogic:FindFirstChild("KillPlane")
		if killPlane then scrubMarker(killPlane) end
		local checkpoints = gameLogic:FindFirstChild("Checkpoints")
		if checkpoints then scrubMarker(checkpoints) end
	end

	return clone
end

-- MULTI-MATCH: load an INDEPENDENT map handle (see MapInstance) under Workspace.Arenas, at its
-- baked coords (offset nil) or a free arena-slot offset for a duplicate. Coexists with other
-- instances and with the legacy single CurrentMap, so several matches can run in one server.
-- Returns a MapInstance.Handle, or nil if the map is unusable.
function MapService:LoadInstance(mapName: string, offset: Vector3?): MapInstance.Handle?
	if not mapsFolder then
		local assets = ReplicatedStorage:FindFirstChild("Assets")
		mapsFolder = assets and assets:FindFirstChild("Maps")
	end
	local template = mapsFolder and mapsFolder:FindFirstChild(mapName)
	if not template or not isMapRoot(template) then
		warn(`[{script.Name}]: LoadInstance — no map '{mapName}' (Folder/Model) in Assets.Maps`)
		return nil
	end
	if not arenasFolder or not arenasFolder.Parent then
		arenasFolder = Instance.new("Folder")
		arenasFolder.Name = "Arenas"
		arenasFolder.Parent = workspace
	end
	return MapInstance.new(template, arenasFolder, mapName, offset)
end

-- True if `mapName` has a loadable asset (exists AND carries GameLogic). Vote-candidate
-- selection filters on this so a config entry without a real map folder can't be picked.
function MapService:Exists(mapName: string): boolean
	if not mapsFolder then
		local assets = ReplicatedStorage:FindFirstChild("Assets")
		mapsFolder = assets and assets:FindFirstChild("Maps")
	end
	local template = mapsFolder and mapsFolder:FindFirstChild(mapName)
	return template ~= nil and isMapRoot(template)
end

-- World Y below which a racing kart should be rescued back onto the road.
-- Explicit GameLogic.KillPlane marker wins (its top face); otherwise the map's
-- bounding-box bottom minus the per-map FallRescueBelowMap margin. Nil = no map.
function MapService:GetFallRescueY(): number?
	if not currentMap then
		return nil
	end
	local gameLogic = currentMap:FindFirstChild("GameLogic")
	local killPlane = gameLogic and gameLogic:FindFirstChild("KillPlane")
	if killPlane and killPlane:IsA("BasePart") then
		return killPlane.Position.Y + killPlane.Size.Y / 2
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
