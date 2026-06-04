--@title: LapService
--@author: Catalinz9
--@date: 04/23/26
--[[@description:
	Server-side lap counting on the map's LapDetection Part. Increments a driver's
	lap when a race is running, the map's MinLapTime has elapsed (time-lock against
	farming), and the kart is moving (MIN_CROSS_VELOCITY, rejects a stationary
	re-trigger). No lap goal - runs for the full MaxRaceTime. Results sort by laps
	desc, then earliest last-lap crossing, then name for determinism.

	Remotes:
		LapUpdated (S->C) { userId, lap }

	API:
		LapService:StartRace(mapName: string, players: { Player })
		LapService:EndRace()
		LapService:IsRacing(): boolean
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

local LapService = {}

type RacerState = {
	userId: number,
	name: string,
	lap: number,
	lastLapAt: number,
}

local racers: { [Player]: RacerState } = {}
local isRacing = false
local mapConfig: any = nil
local raceStartedAt: number = 0
local touchedConn: RBXScriptConnection? = nil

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
	if not state then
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
end

function LapService:Init()
	Network.getRemoteEvent("LapUpdated")
end

function LapService:Start()
	Players.PlayerRemoving:Connect(function(player)
		racers[player] = nil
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

	for _, player in players do
		racers[player] = {
			userId = player.UserId,
			name = player.Name,
			lap = 0,
			lastLapAt = raceStartedAt,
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

function LapService:GetResults(): { any }
	local list = {}
	for _, state in racers do
		table.insert(list, {
			userId = state.userId,
			name = state.name,
			lap = state.lap,
			lastLapAt = state.lastLapAt,
		})
	end

	table.sort(list, function(a, b)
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
