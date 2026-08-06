--@title: LapService
--@author: Catalinz9
--@date: 04/23/26
--[[@description:
	Server-side lap counting + live race standings, from a single ~12 Hz poll of kart
	positions (reliable at high speed; a thin .Touched gate tunnels).

	Checkpoint-validated laps, robust against shortcuts and reverse-cheats:
	  * Forgiving sequential checkpoints: nextCp advances to the furthest gate the racer
	    is inside (CHECKPOINT_RADIUS). Skipped gates tally as misses; up to
	    MAX_CHECKPOINT_MISS are tolerated, beyond that the lap is rejected (LapRejected).
	  * Directional swept finish line: a lap counts on a forward sign-change of signed
	    distance to the finish plane, within a lateral band. Forward-only, never tunnels.
	  * A crossing counts a lap only with all gates cleared; the grid-leaving crossing
	    (nextCp==1) is ignored.
	  Maps with no checkpoints fall back to a plain directional finish crossing.

	Reaching LapGoal locks a racer's result (finish position + time).

	Remotes:
		LapUpdated (S->C)     { userId, lap, lapGoal }
		RacerFinished (S->C)  { userId, name, finishPosition, raceTime }
		LapRejected (S->C)    { userId } -- crossed the line without clearing the gates in order
		RacePositions (S->C)  { total, order = { { userId, name, lap, nextCp, finished, finishPosition }, ... } }
		                      -- full ranked standings + each racer's nextCp (drives the arrow)

	API: StartRace / EndRace / IsRacing / IsRaceComplete / FirstFinishAt / GetResults
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local MatchScene = require(Shared.MatchScene)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
local MapConfig = require(Config.MapConfig)
local RoundConfig = require(Config.RoundConfig)

local Import = require(script:FindFirstAncestor("Services").Import)
local MapService = Import("MapService")
local Catchup = Import("Catchup")
-- One band for the whole place: a match place runs a single race at a time.
local catchup = Catchup.new()

local MIN_CROSS_VELOCITY = 5
local CHECKPOINT_RADIUS = 60 -- generous: a fast / boosted pass still lands inside the gate
local MAX_CHECKPOINT_MISS = 2 -- a lap still counts if at most this many gates went unregistered
local FINISH_HALF_WIDTH = 45 -- lateral band of the finish crossing (covers the road width)
local PROGRESS_INTERVAL = 1 / 12 -- checkpoint + finish poll cadence (s)
local POSITION_INTERVAL = 0.4 -- standings broadcast cadence (s)
local DEFAULT_LAP_GOAL = 3

local LapService = {}

type RacerState = {
	userId: number,
	name: string,
	lap: number,
	lastLapAt: number,
	finishedAt: number?, -- os.clock when LapGoal was reached
	finishPosition: number?, -- 1 = first across the line
	nextCp: number, -- next REQUIRED checkpoint (1..N); N+1 = all cleared, head to finish
	misses: number, -- gates skipped this lap (each within the skip window)
	prevFwd: number?, -- previous signed distance to the finish plane (for the swept crossing)
	lastRejectAt: number, -- nudge cooldown
}

local racers: { [Player]: RacerState } = {}
local isRacing = false
local mapConfig: any = nil
local raceStartedAt: number = 0
local finishedCount = 0
local firstFinishAt: number? = nil
local checkpointPositions: { Vector3 } = {}
-- Finish plane: position + the horizontal forward axis (race direction) + a horizontal
-- lateral axis, so a crossing is "signed distance went - -> + within the lateral band".
local finishPos: Vector3? = nil
local finishFwd: Vector3? = nil
local finishRight: Vector3? = nil

local function lapGoal(): number
	local g = mapConfig and mapConfig.LapGoal
	if typeof(g) == "number" and g > 0 then
		return g
	end
	return RoundConfig.DefaultLapGoal or DEFAULT_LAP_GOAL
end

-- Ordered Checkpoint1..N world positions from the loaded map ({} when the map has none).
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

-- Live world position per racing userId (SnapPosition pose attribute, Body.Position fallback).
local function kartPositions(): { [number]: Vector3 }
	local out: { [number]: Vector3 } = {}
	for _, kart in MatchScene.eachKart() do
		local ownerId = kart:GetAttribute("OwnerUserId")
		if typeof(ownerId) ~= "number" then continue end
		-- Authoritative live position (registry). Fallback to the Body only for scene karts that
		-- aren't registered racers (e.g. static showcase karts), where the Body is still current.
		local pos = KartRegistry.positionByModel(kart)
		if not pos then
			local body = kart:FindFirstChild("Body")
			if body and body:IsA("BasePart") then
				pos = body.Position
			end
		end
		if pos then
			out[ownerId] = pos
		end
	end
	return out
end

local function kartByOwner(ownerId: number): Model?
	return MatchScene.findByOwner(ownerId)
end

-- Horizontal signed distance from `pos` across the finish plane (>0 = past it, forward).
local function signedFwd(pos: Vector3): number
	if not (finishPos and finishFwd) then
		return 0
	end
	local d = pos - finishPos
	return d.X * finishFwd.X + d.Z * finishFwd.Z
end

local function broadcastLap(player: Player, state: RacerState)
	Network:FireAllClients("LapUpdated", {
		userId = player.UserId,
		lap = state.lap,
		lapGoal = lapGoal(),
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

-- A forward finish crossing was detected for `player`. Count a lap if the time-lock has
-- elapsed, the kart is moving, and all checkpoints were cleared in order this lap.
local function tryCountLap(player: Player, state: RacerState, now: number)
	if now - state.lastLapAt < (mapConfig.MinLapTime or 0) then
		return
	end
	local kart = kartByOwner(state.userId)
	local speed = kart and KartRegistry.velocityByModel(kart)
	if typeof(speed) == "number" and speed < MIN_CROSS_VELOCITY then
		return
	end

	local need = #checkpointPositions
	if need > 0 then
		-- Total gates not actually hit = skipped (misses) + not-yet-reached. A lap counts
		-- if at most MAX_CHECKPOINT_MISS were missed.
		local unhit = state.misses + math.max(0, need - (state.nextCp - 1))
		if unhit > MAX_CHECKPOINT_MISS then
			-- nextCp == 1 → just leaving the grid at the start; silent. Otherwise it's a
			-- genuine "cut the course / missed too many" → reject + nudge.
			if state.nextCp > 1 and now - state.lastRejectAt > 2 then
				state.lastRejectAt = now
				Network:FireAllClients("LapRejected", { userId = state.userId })
			end
			return
		end
	end

	state.lap += 1
	state.lastLapAt = now
	state.nextCp = 1 -- reset checkpoint progress for the next lap
	state.misses = 0
	broadcastLap(player, state)

	local goal = lapGoal()
	if goal > 0 and state.lap >= goal then
		markFinished(player, state, now)
	end
end

-- One poll step: strict-sequential checkpoint advance + directional swept finish crossing.
local function advanceAndDetect(positions: { [number]: Vector3 })
	local n = #checkpointPositions
	local now = os.clock()
	for player, state in racers do
		if state.finishedAt then continue end
		local pos = positions[state.userId]
		if not pos then continue end

		-- Forward-only: advance to the furthest gate we're inside, so an unregistered
		-- gate never strands the racer. Jumped gates tally as misses (caught below).
		if n > 0 and state.nextCp <= n then
			local reached: number? = nil
			for i = state.nextCp, n do
				local cp = checkpointPositions[i]
				local dx, dz = cp.X - pos.X, cp.Z - pos.Z
				if dx * dx + dz * dz <= CHECKPOINT_RADIUS * CHECKPOINT_RADIUS then
					reached = i -- furthest gate ahead we are inside
				end
			end
			if reached then
				state.misses += reached - state.nextCp -- gates jumped over
				state.nextCp = reached + 1
			end
		end

		-- Directional swept finish crossing: signed distance went - -> + within the band.
		if finishPos and finishFwd and finishRight then
			local fwd = signedFwd(pos)
			if state.prevFwd ~= nil and state.prevFwd < 0 and fwd >= 0 then
				local d = pos - finishPos
				local lat = math.abs(d.X * finishRight.X + d.Z * finishRight.Z)
				if lat <= FINISH_HALF_WIDTH then
					tryCountLap(player, state, now)
				end
			end
			state.prevFwd = fwd
		end
	end
end

-- Horizontal distance from `pos` to the racer's current target (next gate, or finish once
-- all gates are cleared). Smooths the standings order between gates.
local function distToTarget(state: RacerState, pos: Vector3?): number
	if not pos then
		return math.huge
	end
	local n = #checkpointPositions
	local target = if n > 0 and state.nextCp <= n then checkpointPositions[state.nextCp] else finishPos
	if not target then
		return 0
	end
	local dx, dz = target.X - pos.X, target.Z - pos.Z
	return math.sqrt(dx * dx + dz * dz)
end

local function broadcastPositions(positions: { [number]: Vector3 })
	local list = {}
	for _, state in racers do
		table.insert(list, {
			userId = state.userId,
			name = state.name,
			lap = state.lap,
			nextCp = state.nextCp,
			toTarget = distToTarget(state, positions[state.userId]),
			finished = state.finishedAt ~= nil,
			finishPosition = state.finishPosition,
			lastLapAt = state.lastLapAt,
		})
	end
	if #list == 0 then
		return
	end
	table.sort(list, function(a, b)
		if a.finished ~= b.finished then
			return a.finished
		end
		if a.finished and b.finished then
			return (a.finishPosition or 0) < (b.finishPosition or 0)
		end
		if a.lap ~= b.lap then
			return a.lap > b.lap
		end
		if a.nextCp ~= b.nextCp then
			return a.nextCp > b.nextCp -- cleared more gates this lap = ahead
		end
		if math.abs(a.toTarget - b.toTarget) > 0.5 then
			return a.toTarget < b.toTarget -- closer to the next target = ahead
		end
		if a.lastLapAt ~= b.lastLapAt then
			return a.lastLapAt < b.lastLapAt
		end
		return a.name < b.name
	end)
	-- Rubber-band assist, scaled by the gap to the leader. Progress here is only as fine as the gate
	-- spacing (no racing-line nodes in this place), so cleared gates stand in for the lap fraction.
	local gates = #checkpointPositions
	local standings = {}
	for _, e in list do
		table.insert(standings, {
			userId = e.userId,
			lapsDone = if gates > 0 then e.lap + (e.nextCp - 1) / gates else nil,
		})
	end
	catchup.apply(standings, kartByOwner)

	local order = {}
	for _, e in list do
		table.insert(order, {
			userId = e.userId,
			name = e.name,
			lap = e.lap,
			nextCp = e.nextCp,
			finished = e.finished,
			finishPosition = e.finishPosition,
		})
	end
	Network:FireAllClients("RacePositions", { total = #order, order = order })
end

function LapService:Init()
	Network.getRemoteEvent("LapUpdated")
	Network.getRemoteEvent("RacerFinished")
	Network.getRemoteEvent("RacePositions")
	Network.getRemoteEvent("LapRejected")
end

function LapService:Start()
	Players.PlayerRemoving:Connect(function(player)
		racers[player] = nil
	end)

	task.spawn(function()
		local lastBroadcast = 0
		while true do
			task.wait(PROGRESS_INTERVAL)
			if not isRacing then continue end
			local positions = kartPositions()
			advanceAndDetect(positions)
			if os.clock() - lastBroadcast >= POSITION_INTERVAL then
				lastBroadcast = os.clock()
				broadcastPositions(positions)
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

	-- Finish plane orientation. Forward = toward the first checkpoint (race direction); on
	-- a checkpoint-less map, fall back to the grid -> line direction.
	local part = MapService:GetLapDetection()
	finishPos = part and part.Position or nil
	finishFwd, finishRight = nil, nil
	if finishPos then
		local fwdDir: Vector3? = nil
		if #checkpointPositions > 0 then
			fwdDir = checkpointPositions[1] - finishPos
		else
			-- average spawn -> line: the grid sits just behind the line, so this points forward
			local sum, count = Vector3.zero, 0
			for _, player in players do
				-- spawn positions aren't stored; approximate with current kart pos (on grid)
				local kart = kartByOwner(player.UserId)
				local body = kart and kart:FindFirstChild("Body")
				if body and body:IsA("BasePart") then
					sum += body.Position
					count += 1
				end
			end
			if count > 0 then
				fwdDir = finishPos - (sum / count)
			end
		end
		if fwdDir then
			local flat = Vector3.new(fwdDir.X, 0, fwdDir.Z)
			if flat.Magnitude > 1e-3 then
				finishFwd = flat.Unit
				finishRight = Vector3.new(finishFwd.Z, 0, -finishFwd.X)
			end
		end
	else
		warn(`[{script.Name}]: no LapDetection on map '{mapName}'`)
	end

	for _, player in players do
		local kart = kartByOwner(player.UserId)
		local body = kart and kart:FindFirstChild("Body")
		local startPos = (body and body:IsA("BasePart")) and body.Position or finishPos
		racers[player] = {
			userId = player.UserId,
			name = player.Name,
			lap = 0,
			lastLapAt = raceStartedAt,
			finishedAt = nil,
			finishPosition = nil,
			nextCp = 1,
			misses = 0,
			-- prime the swept-crossing baseline from the grid (behind the line, so < 0)
			prevFwd = if startPos then signedFwd(startPos) else nil,
			lastRejectAt = 0,
		}
	end

	isRacing = true
end

function LapService:EndRace()
	isRacing = false
	finishPos, finishFwd, finishRight = nil, nil, nil
end

function LapService:IsRacing(): boolean
	return isRacing
end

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
