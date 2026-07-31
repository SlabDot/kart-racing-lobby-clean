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
local Zones = require(Shared.Zones)
local KartService = require(Services.KartService.Main)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local LobbySpawnService = Import("LobbySpawnService")
local TrainingDisplay = Import("TrainingDisplay")
local ZoneService = Import("ZoneService")

local TP_PART_NAME = "TpTraining"
local GOBACK_PART_NAME = "KartToGoBack"
local SPAWN_PART_NAME = "TrainingSpawn"
local ENTER_DEBOUNCE = 1.5
local LOBBY_SPAWN_NAMES = { "LobbySpawnLocation", "SpawnLocation" }

local TrainingService = {}

local lastEnterAttempt: { [Player]: number } = {}
local trainingSpawn: BasePart? = nil
local lobbySpawn: BasePart? = nil
local goBackPart: BasePart? = nil

-- The InTraining attribute is the authority. `roster` is a cache of it, rebuilt only on a Training
-- zone transition (see Start) -- the previous parallel table was written by hand and returnToLobby,
-- which clears the attribute without going through leaveTraining, left it stale: the go-back poll
-- then kept despawning karts of players who had long since moved on to a match.
local roster: { [Player]: true } = {}

local function isTraining(player: Player): boolean
	return player:GetAttribute(Zones.TRAINING_ATTR) == true
end
TrainingService.isTraining = isTraining

-- Push the current training roster to the TpTraining board (shared PlayerCard prefab).
local function refreshDisplay()
	table.clear(roster)
	local ids: { number } = {}
	for _, p in Players:GetPlayers() do
		if isTraining(p) then
			roster[p] = true
			table.insert(ids, p.UserId)
		end
	end
	TrainingDisplay.apply(ids)
end

-- The marker is rotated in the place file, so Size.Y is one of its LOCAL axes, not its world height —
-- taking it as the drop distance put the floor ~8 studs under the ground.
local function worldHalfHeight(part: BasePart): number
	local cf, s = part.CFrame, part.Size
	return (math.abs(cf.RightVector.Y) * s.X + math.abs(cf.UpVector.Y) * s.Y + math.abs(cf.LookVector.Y) * s.Z) / 2
end

-- Everyone used to spawn on the exact same CFrame, so entrants past the first landed inside the pile
-- and the contact solver shoved someone into the KartToGoBack gate ~45 studs away — which reads as
-- "training is full at 5". Slots fan out to +X and behind (the gate is at -X, the drift track is open).
local SLOT_SPACING_X = 14
local SLOT_SPACING_Z = 16
local SLOTS_PER_ROW = 6
local SLOT_CLEAR = 11 -- studs from an existing kart before a slot counts as taken
local SLOT_COUNT = 36

local function slotOffset(index: number): Vector3
	local col = index % SLOTS_PER_ROW
	local row = index // SLOTS_PER_ROW
	return Vector3.new(col * SLOT_SPACING_X, 0, -row * SLOT_SPACING_Z)
end

local function slotTaken(point: Vector3): boolean
	for p in roster do
		local kart = KartService:GetKartModel(p)
		local pos = if kart then KartService:LivePositionByModel(kart) else nil
		if pos and (Vector3.new(pos.X, 0, pos.Z) - Vector3.new(point.X, 0, point.Z)).Magnitude < SLOT_CLEAR then
			return true
		end
	end
	return false
end

-- Floor CFrame of the first free slot; SpawnFor lifts the kart onto it.
local function spawnFloorCFrame(): CFrame?
	if not trainingSpawn then
		return nil
	end
	local base = CFrame.new(trainingSpawn.Position - Vector3.new(0, worldHalfHeight(trainingSpawn), 0))
		* CFrame.Angles(0, math.pi, 0)
	for i = 0, SLOT_COUNT - 1 do
		local at = base + slotOffset(i) -- world-space: base carries a 180° spin that would mirror a local offset
		if not slotTaken(at.Position) then
			return at
		end
	end
	return base
end

-- Rebuild a training player's kart at the training spawn. Anything that respawns a LIVE kart has to
-- come through here: the garage is reachable from training, and a plain KartService.RespawnKart
-- claims a lobby pad, which drops the player outside the area they opened the garage from.
-- kartId nil = keep whatever they have equipped. False if they aren't in training (caller's cue to
-- fall back to a normal respawn) or the spawn is missing.
local function respawnInPlace(player: Player, kartId: string?): boolean
	if not isTraining(player) then
		return false
	end
	local floor = spawnFloorCFrame()
	if not (floor and KartService:SpawnFor(player, kartId, floor)) then
		return false
	end
	KartService.SetDriveEnabled(player, true)
	return true
end
TrainingService.respawnInPlace = respawnInPlace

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
	player:SetAttribute(Zones.TRAINING_ATTR, true)
	-- Training is where a player goes to TRY their abilities, so it is the one place a collapsed rack
	-- is unmissable. Repairing on the way in means a profile broken by anything -- an old football
	-- session, an admin trim -- heals itself here instead of needing to be noticed and reported.
	Import("AbilityService").normalizeLoadout(player)
	-- kartName nil: SpawnFor resolves the player's EquippedKart internally.
	local model = KartService:SpawnFor(player, nil, floor)
	if not model then
		player:SetAttribute(Zones.TRAINING_ATTR, nil)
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
	player:SetAttribute(Zones.TRAINING_ATTR, nil)
	KartService:DespawnFor(player)
	-- Reset the character in place (unseat, clear cloak fade / Mini-Giant scale, zero momentum)
	-- and pivot to the lobby spawn. In-place, not a respawn, so the ability HUD/controllers stay.
	LobbySpawnService.returnToLobby(player)
	Network:FireClient("TrainingState", player, false)
	refreshDisplay()
end
TrainingService.leaveTraining = leaveTraining

-- Swap the training kart live: persist the equipped kart and rebuild it in place. Owned-only.
local function switchKart(player: Player, kartId: string)
	if not isTraining(player) or type(kartId) ~= "string" then
		return
	end
	local owned = DataService:Get(player, "OwnedKarts")
	if type(owned) ~= "table" or not table.find(owned, kartId) then
		return
	end
	DataService:Set(player, "EquippedKart", kartId)
	respawnInPlace(player, kartId)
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
	for player in roster do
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
		lastEnterAttempt[player] = nil
		refreshDisplay()
	end)

	-- Rebuilds the roster cache as well as the board, so it also covers the paths that clear
	-- InTraining without calling leaveTraining (returnToLobby, a match pulling a player out).
	ZoneService.Changed:Connect(function(_player, zone, previous)
		if zone == Zones.Zone.Training or previous == Zones.Zone.Training then
			refreshDisplay()
		end
	end)
end

return TrainingService
