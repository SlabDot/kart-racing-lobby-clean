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

local mapsFolder: Instance
local currentFolder: Folder
local currentModel: Model? = nil
local currentName: string? = nil

function MapService:Init()
	mapsFolder = ReplicatedStorage.Assets.Maps

	local existing = workspace:FindFirstChild("CurrentMap")
	if existing then
		existing:Destroy()
	end

	currentFolder = Instance.new("Folder")
	currentFolder.Name = "CurrentMap"
	currentFolder.Parent = workspace
end

function MapService:Start() end

function MapService:Load(mapName: string): Model?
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
