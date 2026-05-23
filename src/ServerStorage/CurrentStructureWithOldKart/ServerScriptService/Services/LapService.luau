--@title: LapService
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Server side lap counting. Listens on the current map's
	LapDetection Part and increments the driver's lap count when
	all gating checks pass:

	  - a race is actively running (not before start, not after end)
	  - the map's MinLapTime has elapsed since the player's last
	    lap (this is the time-lock that prevents lap farming by
	    going back and forth through the finish line)
	  - the kart body is actually moving (MIN_CROSS_VELOCITY) so a
	    stationary re-trigger on a collider overlap does not count

	The race has no lap goal - it always runs for the full round
	time set by GameState.MaxRaceTime. When the race ends, results
	are sorted by lap count descending; ties break on who crossed
	their most recent lap earliest (proxy for "further ahead on the
	track" given a single LapDetection trigger), with a final
	alphabetic fallback for determinism.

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

local Shared = ReplicatedStorage.Shared
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local MapConfig = require(Config.MapConfig)

local MapService = require(script.Parent.MapService)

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

	for _, desc in kartModel:GetDescendants() do
		if (desc:IsA("Seat") or desc:IsA("VehicleSeat")) and desc.Occupant then
			local character = desc.Occupant.Parent
			local player = character and Players:GetPlayerFromCharacter(character)
			if player then
				return player, kartModel
			end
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

	local body = kartModel:FindFirstChild("Body")
	if body and body:IsA("BasePart") and body.AssemblyLinearVelocity.Magnitude < MIN_CROSS_VELOCITY then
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
