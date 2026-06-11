--@title: LapService
--@author: Catalinz9
--@date: 04/23/26
--[[@description:
	Server-side lap counting on the map's LapDetection Part. Increments a driver's
	lap when a race is running, the map's MinLapTime has elapsed (time-lock against
	farming), and the kart is moving (MIN_CROSS_VELOCITY, rejects a stationary
	re-trigger). A racer who reaches the map's LapGoal is FINISHED: their result
	locks (finish position + race time) and further crossings are ignored.
	RoundService polls IsRaceComplete/FirstFinishAt to end the race early.
	Results sort: finished racers by finish time, then unfinished by laps desc,
	then earliest last-lap crossing, then name for determinism.

	Remotes:
		LapUpdated (S->C)     { userId, lap, lapGoal }
		RacerFinished (S->C)  { userId, name, finishPosition, raceTime }
		RacePositions (S->C)  { total, order = { userId, ... } } -- rank order, every POSITION_INTERVAL
		                      -- Ranking: finished first (by crossing), then laps,
		                      -- then checkpoint progress (maps with GameLogic.Checkpoints),
		                      -- then earliest last crossing.

	API:
		LapService:StartRace(mapName: string, players: { Player })
		LapService:EndRace()
		LapService:IsRacing(): boolean
		LapService:IsRaceComplete(): boolean   -- every present racer finished
		LapService:FirstFinishAt(): number?    -- os.clock of the first finish
		LapService:GetResults(): { ResultEntry }
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Shared
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local MapConfig = require(Config.MapConfig)

local MapService = require(ServerScriptService.Services.Map.MapService)

local MIN_CROSS_VELOCITY = 5
local POSITION_INTERVAL = 1.5

local LapService = {}

type RacerState = {
	userId: number,
	name: string,
	lap: number,
	lastLapAt: number,
	finishedAt: number?,       -- os.clock when LapGoal was reached
	finishPosition: number?,   -- 1 = first across the line
}

local racers: { [Player]: RacerState } = {}
local isRacing = false
local mapConfig: any = nil
local raceStartedAt: number = 0
local touchedConn: RBXScriptConnection? = nil
local finishedCount = 0
local firstFinishAt: number? = nil
local checkpointPositions: { Vector3 } = {}

-- Ordered Checkpoint1..N world positions from the loaded map (optional content;
-- {} when absent and the mid-lap ranking falls back to laps only).
local function loadCheckpoints(): { Vector3 }
	local _, _, gameLogic = MapService:GetCurrent()
	local folder = gameLogic and gameLogic:FindFirstChild("Checkpoints")
	if not folder then
		return {}
	end
	local byIndex: { [number]: Vector3 } = {}
	for _, child in folder:GetChildren() do
		if child:IsA("BasePart") then
			local idx = tonumber(child.Name:match("^Checkpoint(%d+)$"))
			if idx then
				byIndex[idx] = child.Position
			end
		end
	end
	local ordered: { Vector3 } = {}
	local i = 1
	while byIndex[i] do
		ordered[i] = byIndex[i]
		i += 1
	end
	return ordered
end

-- Continuous within-lap progress at `pos`: nearest checkpoint index plus the
-- 0..1 fraction covered toward the next one. 0 when the map has no checkpoints.
local function checkpointProgress(pos: Vector3): number
	local n = #checkpointPositions
	if n == 0 then
		return 0
	end
	local bestIdx, bestDist = 1, math.huge
	for i, cp in checkpointPositions do
		local dx, dz = cp.X - pos.X, cp.Z - pos.Z
		local d = dx * dx + dz * dz
		if d < bestDist then
			bestDist = d
			bestIdx = i
		end
	end
	local a = checkpointPositions[bestIdx]
	local b = checkpointPositions[(bestIdx % n) + 1]
	local seg = (Vector3.new(b.X, 0, b.Z) - Vector3.new(a.X, 0, a.Z)).Magnitude
	local frac = 0
	if seg > 1e-3 then
		local toNext = (Vector3.new(b.X - pos.X, 0, b.Z - pos.Z)).Magnitude
		frac = math.clamp(1 - toNext / seg, 0, 1)
	end
	return bestIdx + frac
end

-- Live world position per racing userId (server reads the SnapPosition pose
-- attribute the driver stream stamps; Body.Position as a fallback).
local function kartPositions(): { [number]: Vector3 }
	local out: { [number]: Vector3 } = {}
	local kartsFolder = workspace:FindFirstChild("Karts")
	if not kartsFolder then
		return out
	end
	for _, kart in kartsFolder:GetChildren() do
		if not kart:IsA("Model") then continue end
		local ownerId = kart:GetAttribute("OwnerUserId")
		if typeof(ownerId) ~= "number" then continue end
		local snap = kart:GetAttribute("SnapPosition")
		if typeof(snap) == "Vector3" then
			out[ownerId] = snap
		else
			local body = kart:FindFirstChild("Body")
			if body and body:IsA("BasePart") then
				out[ownerId] = body.Position
			end
		end
	end
	return out
end

local function broadcastPositions()
	local positions = kartPositions()
	local list = {}
	for _, state in racers do
		table.insert(list, {
			userId = state.userId,
			name = state.name,
			lap = state.lap,
			lastLapAt = state.lastLapAt,
			finishPosition = state.finishPosition,
			progress = if state.finishedAt or not positions[state.userId]
				then 0
				else checkpointProgress(positions[state.userId]),
		})
	end
	if #list == 0 then
		return
	end
	table.sort(list, function(a, b)
		if (a.finishPosition ~= nil) ~= (b.finishPosition ~= nil) then
			return a.finishPosition ~= nil
		end
		if a.finishPosition and b.finishPosition then
			return a.finishPosition < b.finishPosition
		end
		if a.lap ~= b.lap then
			return a.lap > b.lap
		end
		if a.progress ~= b.progress then
			return a.progress > b.progress
		end
		if a.lastLapAt ~= b.lastLapAt then
			return a.lastLapAt < b.lastLapAt
		end
		return a.name < b.name
	end)
	local order = {}
	for _, entry in list do
		table.insert(order, entry.userId)
	end
	Network:FireAllClients("RacePositions", { total = #order, order = order })
end

local function findPlayerFromTouch(touchedPart: BasePart): (Player?, Model?)
	local kartsFolder = workspace:FindFirstChild("Karts")
	if not kartsFolder then
		return nil, nil
	end

	local cursor: Instance? = touchedPart
	while cursor and cursor.Parent ~= kartsFolder do
		cursor = cursor.Parent
	end
	if not cursor or not cursor:IsA("Model") then
		return nil, nil
	end
	local kartModel: Model = cursor

	-- Seat.Occupant is never set (manual Weld + Disabled Seat); owner is the
	-- OwnerUserId attribute stamped on the kart Model at spawn.
	local ownerId = kartModel:GetAttribute("OwnerUserId")
	if typeof(ownerId) == "number" then
		local player = Players:GetPlayerByUserId(ownerId)
		if player then
			return player, kartModel
		end
	end

	return nil, kartModel
end

local function broadcastLap(player: Player, state: RacerState)
	Network:FireAllClients("LapUpdated", {
		userId = player.UserId,
		lap = state.lap,
		lapGoal = mapConfig and mapConfig.LapGoal or nil,
	})
end

local function markFinished(player: Player, state: RacerState, now: number)
	finishedCount += 1
	state.finishedAt = now
	state.finishPosition = finishedCount
	if not firstFinishAt then
		firstFinishAt = now
	end
	Network:FireAllClients("RacerFinished", {
		userId = state.userId,
		name = state.name,
		finishPosition = state.finishPosition,
		raceTime = now - raceStartedAt,
	})
end

local function onLapDetectionTouched(touchedPart: BasePart)
	if not isRacing or not mapConfig then
		return
	end

	local player, kartModel = findPlayerFromTouch(touchedPart)
	if not player or not kartModel then
		return
	end

	local state = racers[player]
	if not state or state.finishedAt then
		return
	end

	local now = os.clock()
	if now - state.lastLapAt < mapConfig.MinLapTime then
		return
	end

	-- Body is anchored so its AssemblyLinearVelocity is ~0; use the Speed attribute
	-- the server pose handler publishes instead.
	local speed = kartModel:GetAttribute("Speed")
	if typeof(speed) == "number" and speed < MIN_CROSS_VELOCITY then
		return
	end

	state.lap += 1
	state.lastLapAt = now
	broadcastLap(player, state)

	local goal = mapConfig.LapGoal
	if typeof(goal) == "number" and goal > 0 and state.lap >= goal then
		markFinished(player, state, now)
	end
end

function LapService:Init()
	Network.getRemoteEvent("LapUpdated")
	Network.getRemoteEvent("RacerFinished")
	Network.getRemoteEvent("RacePositions")
end

function LapService:Start()
	Players.PlayerRemoving:Connect(function(player)
		racers[player] = nil
	end)

	-- Live position ticker: feeds the client position HUD + spectate target.
	task.spawn(function()
		while true do
			task.wait(POSITION_INTERVAL)
			if isRacing then
				broadcastPositions()
			end
		end
	end)
end

function LapService:StartRace(mapName: string, players: { Player })
	LapService:EndRace()

	mapConfig = MapConfig.Get(mapName)
	if not mapConfig then
		warn(`[{script.Name}]: unknown map '{mapName}', lap counting skipped`)
		return
	end

	raceStartedAt = os.clock()
	racers = {}
	finishedCount = 0
	firstFinishAt = nil
	checkpointPositions = loadCheckpoints()

	for _, player in players do
		racers[player] = {
			userId = player.UserId,
			name = player.Name,
			lap = 0,
			lastLapAt = raceStartedAt,
			finishedAt = nil,
			finishPosition = nil,
		}
	end

	local part = MapService:GetLapDetection()
	if not part then
		warn(`[{script.Name}]: no LapDetection on map '{mapName}'`)
		isRacing = true
		return
	end

	touchedConn = part.Touched:Connect(onLapDetectionTouched)
	isRacing = true
end

function LapService:EndRace()
	isRacing = false
	if touchedConn then
		touchedConn:Disconnect()
		touchedConn = nil
	end
end

function LapService:IsRacing(): boolean
	return isRacing
end

-- True once every racer still in the server has finished. Leavers are removed
-- from `racers` on PlayerRemoving, so a quit never deadlocks the race.
function LapService:IsRaceComplete(): boolean
	if not isRacing then
		return false
	end
	local any = false
	for _, state in racers do
		any = true
		if not state.finishedAt then
			return false
		end
	end
	return any
end

function LapService:FirstFinishAt(): number?
	return firstFinishAt
end

function LapService:GetResults(): { any }
	local list = {}
	for _, state in racers do
		table.insert(list, {
			userId = state.userId,
			name = state.name,
			lap = state.lap,
			lastLapAt = state.lastLapAt,
			finished = state.finishedAt ~= nil,
			finishPosition = state.finishPosition,
			raceTime = if state.finishedAt then state.finishedAt - raceStartedAt else nil,
		})
	end

	table.sort(list, function(a, b)
		-- Finished racers rank above unfinished, ordered by who crossed first.
		if a.finished ~= b.finished then
			return a.finished
		end
		if a.finished and b.finished then
			return a.finishPosition < b.finishPosition
		end
		if a.lap ~= b.lap then
			return a.lap > b.lap
		end
		if a.lastLapAt ~= b.lastLapAt then
			return a.lastLapAt < b.lastLapAt
		end
		return a.name < b.name
	end)

	for i, entry in list do
		entry.position = i
	end
	return list
end

return LapService
