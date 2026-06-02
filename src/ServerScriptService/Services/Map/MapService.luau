--@title: MapService
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Loads and unloads race maps. Clones a chosen map out of
	ReplicatedStorage.Assets.Maps into Workspace.CurrentMap at its
	baked world position - maps are designed with fixed coordinates
	so LapDetection, SpawnLocations, and decor land exactly where
	the level designer placed them.

	Exposes helpers that other services need: the LapDetection part
	(for the touch connection in LapService) and the SpawnLocations
	parts in numeric order (for kart spawning in RoundService -
	consumers read .CFrame and .Size so they can stack things on
	the top face of each spawn part).

	API:
		MapService:Load(mapName): Model or nil
		MapService:Unload()
		MapService:GetCurrent(): (mapName, model, gameLogic)
		MapService:GetLapDetection(): BasePart or nil
		MapService:GetSpawnParts(): { BasePart } indexed 1..N
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MapService = {}

local mapsFolder: Instance? = nil
local currentFolder: Folder
local currentModel: Model? = nil
local currentName: string? = nil

function MapService:Init()
	-- Resolve ReplicatedStorage.Assets.Maps defensively: if it's missing we warn
	-- once and leave mapsFolder nil (Load guards on it) rather than erroring out of
	-- Init, which would also abort currentFolder setup and break the whole service.
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	mapsFolder = assets and assets:FindFirstChild("Maps")
	if not mapsFolder then
		warn(`[{script.Name}]: ReplicatedStorage.Assets.Maps not found - create it (a Folder of map Models) before races can load`)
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

-- Verify the map has the contract every consumer relies on: a GameLogic folder
-- with a LapDetection BasePart and a SpawnLocations folder holding at least one
-- Spawn<n> part. Warns with the exact missing piece so a misauthored map fails
-- loudly at load instead of silently producing zero laps / no spawns mid-round.
-- Returns the spawn-part count (0 = unusable).
local function validateMap(model: Model, mapName: string): number
	local gameLogic = model:FindFirstChild("GameLogic")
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

function MapService:Load(mapName: string): Model?
	if not mapsFolder then
		warn(`[{script.Name}]: cannot load '{mapName}' - ReplicatedStorage.Assets.Maps is missing`)
		return nil
	end
	local template = mapsFolder:FindFirstChild(mapName)
	if not template or not template:IsA("Model") then
		warn(`[{script.Name}]: no map named '{mapName}' in {mapsFolder:GetFullName()}`)
		return nil
	end

	MapService:Unload()

	local clone = template:Clone()
	clone.Parent = currentFolder

	currentModel = clone
	currentName = mapName

	validateMap(clone, mapName)
	return clone
end

function MapService:Unload()
	if currentModel then
		currentModel:Destroy()
	end
	currentModel = nil
	currentName = nil
end

function MapService:GetCurrent(): (string?, Model?, Instance?)
	if not currentModel then
		return nil, nil, nil
	end
	return currentName, currentModel, currentModel:FindFirstChild("GameLogic")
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
