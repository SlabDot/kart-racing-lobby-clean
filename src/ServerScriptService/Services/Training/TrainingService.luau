--@title: TrainingService
--[[@description:
	Lobby training area. Walking into the TpTraining trigger spawns the player into
	the training area on their equipped kart with driving + abilities enabled (the
	racing gate reads the InTraining player attribute this service stamps). They
	leave via the client Leave button / M key, which despawns the kart and returns
	them to the lobby spawn.

	Remotes:
		TrainingState (S->C) inTraining: boolean   -- toggles the client leave HUD
		TrainingLeave (C->S)                        -- request to exit training
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Scripts
local Services = ServerScriptService.Services

local Network = require(Shared.Network)
local KartService = require(Services.KartService.Main)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local LobbySpawnService = Import("LobbySpawnService")
local TrainingDisplay = Import("TrainingDisplay")

local TP_PART_NAME = "TpTraining"
local GOBACK_PART_NAME = "KartToGoBack"
local SPAWN_PART_NAME = "TrainingSpawn"
local ENTER_DEBOUNCE = 1.5
local LOBBY_SPAWN_NAMES = { "LobbySpawnLocation", "SpawnLocation" }

local TrainingService = {}

local trainingPlayers: { [Player]: boolean } = {}
local lastEnterAttempt: { [Player]: number } = {}
local trainingSpawn: BasePart? = nil
local lobbySpawn: BasePart? = nil
local goBackPart: BasePart? = nil

local function isTraining(player: Player): boolean
	return trainingPlayers[player] == true
end
TrainingService.isTraining = isTraining

-- Push the current training roster to the TpTraining board (shared PlayerCard prefab).
local function refreshDisplay()
	local ids: { number } = {}
	for p in trainingPlayers do
		table.insert(ids, p.UserId)
	end
	TrainingDisplay.apply(ids)
end

-- Floor CFrame (bottom face of the marker); SpawnFor lifts the kart onto it.
local function spawnFloorCFrame(): CFrame?
	if not trainingSpawn then
		return nil
	end
	return CFrame.new(trainingSpawn.Position - Vector3.new(0, trainingSpawn.Size.Y / 2, 0))
end

local function enterTraining(player: Player)
	if isTraining(player) then
		return
	end
	-- Don't pull a player into training out of an active (instanced) match.
	local matchId = player:GetAttribute("MatchId")
	if typeof(matchId) == "string" and matchId ~= "" then
		return
	end
	local floor = spawnFloorCFrame()
	if not floor then
		warn(`[TrainingService] {SPAWN_PART_NAME} missing; cannot enter training`)
		return
	end
	trainingPlayers[player] = true
	player:SetAttribute("InTraining", true)
	-- kartName nil: SpawnFor resolves the player's EquippedKart internally.
	local model = KartService:SpawnFor(player, nil, floor)
	if not model then
		trainingPlayers[player] = nil
		player:SetAttribute("InTraining", nil)
		return
	end
	KartService.SetDriveEnabled(player, true)
	Network:FireClient("TrainingState", player, true)
	refreshDisplay()
end

local function leaveTraining(player: Player)
	if not isTraining(player) then
		return
	end
	trainingPlayers[player] = nil
	player:SetAttribute("InTraining", nil)
	KartService:DespawnFor(player)
	-- Reset the character in place (unseat, clear cloak fade / Mini-Giant scale, zero momentum)
	-- and pivot to the lobby spawn. In-place, not a respawn, so the ability HUD/controllers stay.
	LobbySpawnService.returnToLobby(player)
	Network:FireClient("TrainingState", player, false)
	refreshDisplay()
end
TrainingService.leaveTraining = leaveTraining

-- Swap the training kart live: persist the equipped kart and respawn it at the training
-- spawn (NOT the lobby pads a normal respawn would use). Owned-only.
local function switchKart(player: Player, kartId: string)
	if not isTraining(player) or type(kartId) ~= "string" then
		return
	end
	local owned = DataService:Get(player, "OwnedKarts")
	if type(owned) ~= "table" or not table.find(owned, kartId) then
		return
	end
	DataService:Set(player, "EquippedKart", kartId)
	local floor = spawnFloorCFrame()
	if floor and KartService:SpawnFor(player, kartId, floor) then
		KartService.SetDriveEnabled(player, true)
	end
end

local function onTouched(hit: BasePart)
	local character = hit and hit.Parent
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return
	end
	local player = Players:GetPlayerFromCharacter(character)
	if not player or isTraining(player) then
		return
	end
	local now = os.clock()
	if (lastEnterAttempt[player] or 0) + ENTER_DEBOUNCE > now then
		return
	end
	lastEnterAttempt[player] = now
	enterTraining(player)
end

-- Karts are server-anchored, so .Touched never fires for them. Instead poll each training player's
-- kart position against the pad's box every tick (throttled) and leave when it's inside.
local function insideBox(part: BasePart, point: Vector3): boolean
	local rel = part.CFrame:PointToObjectSpace(point)
	local half = part.Size / 2
	return math.abs(rel.X) <= half.X and math.abs(rel.Y) <= half.Y and math.abs(rel.Z) <= half.Z
end

-- The exit gate is authored as solid geometry. The kart's wall sweep is a CanQuery Blockcast,
-- so it slides off the gate rather than driving into it and checkGoBack never sees a kart inside.
local function makePassable(part: BasePart)
	part.CanCollide = false
	part.CanQuery = false
	for _, d in part:GetDescendants() do
		if d:IsA("BasePart") then
			d.CanCollide = false
			d.CanQuery = false
		end
	end
end

local function checkGoBack()
	if not goBackPart then
		return
	end
	for player in trainingPlayers do
		local kart = KartService:GetKartModel(player)
		local pos = if kart then KartService:LivePositionByModel(kart) else nil
		if pos and insideBox(goBackPart, pos) then
			leaveTraining(player)
		end
	end
end

function TrainingService:Init()
	Network.getRemoteEvent("TrainingState")
	Network.getRemoteEvent("TrainingLeave")
	Network.getRemoteEvent("TrainingEnter")
	Network.getRemoteEvent("TrainingSwitchKart")

	for _, name in LOBBY_SPAWN_NAMES do
		local found = workspace:FindFirstChild(name, true)
		if found and found:IsA("BasePart") then
			lobbySpawn = found
			break
		end
	end
end

function TrainingService:Start()
	trainingSpawn = workspace:FindFirstChild(SPAWN_PART_NAME, true) :: BasePart?
	if not trainingSpawn then
		warn(`[TrainingService] {SPAWN_PART_NAME} not found in Workspace`)
	end

	local tpPart = workspace:FindFirstChild(TP_PART_NAME, true)
	if tpPart and tpPart:IsA("BasePart") then
		tpPart.Touched:Connect(onTouched)
	else
		warn(`[TrainingService] {TP_PART_NAME} not found in Workspace`)
	end

	goBackPart = workspace:FindFirstChild(GOBACK_PART_NAME, true) :: BasePart?
	if goBackPart and goBackPart:IsA("BasePart") then
		makePassable(goBackPart)
		local acc = 0
		RunService.Heartbeat:Connect(function(dt)
			acc += dt
			if acc < 0.2 then
				return
			end
			acc = 0
			checkGoBack()
		end)
	else
		goBackPart = nil
		warn(`[TrainingService] {GOBACK_PART_NAME} not found in Workspace`)
	end

	-- Build the TpTraining roster board and seed it (empty until someone enters).
	TrainingDisplay.build()
	refreshDisplay()

	Network.OnServerEvent("TrainingLeave"):Connect(function(player)
		leaveTraining(player)
	end)

	-- Button-driven entry (the lobby "Go to Training" toggle), debounced like the touch pad.
	Network.OnServerEvent("TrainingEnter"):Connect(function(player)
		local now = os.clock()
		if (lastEnterAttempt[player] or 0) + ENTER_DEBOUNCE > now then
			return
		end
		lastEnterAttempt[player] = now
		enterTraining(player)
	end)

	Network.OnServerEvent("TrainingSwitchKart"):Connect(function(player, kartId)
		switchKart(player, kartId)
	end)

	Players.PlayerRemoving:Connect(function(player)
		trainingPlayers[player] = nil
		lastEnterAttempt[player] = nil
		refreshDisplay()
	end)
end

return TrainingService
