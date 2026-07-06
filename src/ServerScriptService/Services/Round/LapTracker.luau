--@title: LapTracker
--[[@description:
	Per-match lap counting + live standings — the multi-match form of LapService. Each match runs on
	its OWN map instance (its own arena slot), so a LapTracker is handed THAT instance's lap-detection
	part + checkpoints (from the match's mapHandle) and only watches its own racers crossing them,
	sending lap/standings events to its match's members via `send` (not FireAllClients). Closure-table
	handle (no metatables), driven by Match. Mirrors LapService's checkpoint-validated, swept-finish logic.

	send(remoteName, payload) — fan out to this match's recipients (members + spectators).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local MapConfig = require(Config.MapConfig)
local RoundConfig = require(Config.RoundConfig)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)

local LapTracker = {}

local MIN_CROSS_VELOCITY = 5
local CHECKPOINT_RADIUS = 60
local MAX_CHECKPOINT_MISS = 2
local FINISH_HALF_WIDTH = 45
local PROGRESS_INTERVAL = 1 / 12
local POSITION_INTERVAL = 0.4
local CATCHUP_MAX = 25

type RacerState = {
	userId: number,
	name: string,
	lap: number,
	lastLapAt: number,
	finishedAt: number?,
	finishPosition: number?,
	nextCp: number,
	misses: number,
	prevFwd: number?,
	lastRejectAt: number,
}

local function kartByOwner(ownerId: number): Model?
	return MatchScene.findByOwner(ownerId)
end

-- mapName: drives lap/min-lap config; gameLogic + lapPart: this match's map-instance geometry;
-- players: this match's racers; send: scoped fan-out.
function LapTracker.new(mapName: string, gameLogic: Instance?, lapPart: BasePart?, players: { Player }, send: (string, any) -> ())
	local self = {}

	local mapConfig = MapConfig.Get(mapName)
	local racers: { [Player]: RacerState } = {}
	local checkpoints: { Vector3 } = {}
	local finishPos: Vector3?, finishFwd: Vector3?, finishRight: Vector3? = nil, nil, nil
	local raceStartedAt = 0
	local finishedCount = 0
	local firstFinishAt: number? = nil
	local running = false

	local function lapGoal(): number
		local g = mapConfig and mapConfig.LapGoal
		if typeof(g) == "number" and g > 0 then
			return g
		end
		return RoundConfig.DefaultLapGoal or 3
	end

	local function signedFwd(pos: Vector3): number
		if not (finishPos and finishFwd) then
			return 0
		end
		local d = pos - finishPos
		return d.X * finishFwd.X + d.Z * finishFwd.Z
	end

	-- This match's racers' world positions (SnapPosition pose attr, Body fallback).
	local function positions(): { [number]: Vector3 }
		local out: { [number]: Vector3 } = {}
		for _, state in racers do
			local kart = kartByOwner(state.userId)
			if kart then
				local snap = kart:GetAttribute("SnapPosition")
				if typeof(snap) == "Vector3" then
					out[state.userId] = snap
				else
					local body = kart:FindFirstChild("Body")
					if body and body:IsA("BasePart") then
						out[state.userId] = body.Position
					end
				end
			end
		end
		return out
	end

	local function markFinished(state: RacerState, now: number)
		finishedCount += 1
		state.finishedAt = now
		state.finishPosition = finishedCount
		firstFinishAt = firstFinishAt or now
		send("RacerFinished", {
			userId = state.userId,
			name = state.name,
			finishPosition = state.finishPosition,
			raceTime = now - raceStartedAt,
		})
	end

	local function tryCountLap(state: RacerState, now: number)
		if now - state.lastLapAt < (mapConfig and mapConfig.MinLapTime or 0) then
			return
		end
		local kart = kartByOwner(state.userId)
		local speed = kart and kart:GetAttribute("Speed")
		if typeof(speed) == "number" and speed < MIN_CROSS_VELOCITY then
			return
		end
		local need = #checkpoints
		if need > 0 then
			local unhit = state.misses + math.max(0, need - (state.nextCp - 1))
			-- Allowed miss scales with checkpoint density: a flat 2 is lenient on a 4-checkpoint
			-- map but rejects a slightly-wide lap on a dense (~17) racing-line map. Sparse maps keep
			-- the old floor; dense ones tolerate proportionally more near-line-but-outside-radius passes.
			local allowedMiss = math.max(MAX_CHECKPOINT_MISS, math.floor(need * 0.3))
			if unhit > allowedMiss then
				if state.nextCp > 1 and now - state.lastRejectAt > 2 then
					state.lastRejectAt = now
					send("LapRejected", { userId = state.userId })
				end
				return
			end
		end
		state.lap += 1
		state.lastLapAt = now
		state.nextCp = 1
		state.misses = 0
		send("LapUpdated", { userId = state.userId, lap = state.lap, lapGoal = lapGoal() })
		if state.lap >= lapGoal() then
			markFinished(state, now)
		end
	end

	local function advance(pos: { [number]: Vector3 })
		local n = #checkpoints
		local now = os.clock()
		for _, state in racers do
			if state.finishedAt then
				continue
			end
			local p = pos[state.userId]
			if not p then
				continue
			end
			if n > 0 and state.nextCp <= n then
				local reached: number? = nil
				for i = state.nextCp, n do
					local cp = checkpoints[i]
					local dx, dz = cp.X - p.X, cp.Z - p.Z
					if dx * dx + dz * dz <= CHECKPOINT_RADIUS * CHECKPOINT_RADIUS then
						reached = i
					end
				end
				if reached then
					state.misses += reached - state.nextCp
					state.nextCp = reached + 1
				end
			end
			if finishPos and finishFwd and finishRight then
				local fwd = signedFwd(p)
				if state.prevFwd ~= nil and state.prevFwd < 0 and fwd >= 0 then
					local d = p - finishPos
					local lat = math.abs(d.X * finishRight.X + d.Z * finishRight.Z)
					if lat <= FINISH_HALF_WIDTH then
						tryCountLap(state, now)
					end
				end
				state.prevFwd = fwd
			end
		end
	end

	local function distToTarget(state: RacerState, p: Vector3?): number
		if not p then
			return math.huge
		end
		local n = #checkpoints
		local target = if n > 0 and state.nextCp <= n then checkpoints[state.nextCp] else finishPos
		if not target then
			return 0
		end
		local dx, dz = target.X - p.X, target.Z - p.Z
		return math.sqrt(dx * dx + dz * dz)
	end

	local function broadcastPositions(pos: { [number]: Vector3 })
		local list = {}
		for _, state in racers do
			table.insert(list, {
				userId = state.userId,
				name = state.name,
				lap = state.lap,
				nextCp = state.nextCp,
				toTarget = distToTarget(state, pos[state.userId]),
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
				return a.nextCp > b.nextCp
			end
			if math.abs(a.toTarget - b.toTarget) > 0.5 then
				return a.toTarget < b.toTarget
			end
			return a.lastLapAt < b.lastLapAt
		end)
		local total = #list
		for rank, e in list do
			local kart = kartByOwner(e.userId)
			if kart then
				local frac = if total > 1 then (rank - 1) / (total - 1) else 0
				kart:SetAttribute("CatchupBonus", CATCHUP_MAX * frac)
				-- Live scoreboard stats, stamped on the kart so they replicate to racers AND spectators
				-- (the in-match Tab board reads these off the kart attributes).
				kart:SetAttribute("Place", rank)
				kart:SetAttribute("Lap", e.lap)
				kart:SetAttribute("LapGoal", lapGoal())
				local p = Players:GetPlayerByUserId(e.userId)
				if p then
					kart:SetAttribute("Ping", math.floor(p:GetNetworkPing() * 1000 + 0.5))
				end
			end
		end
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
		send("RacePositions", { total = #order, order = order })
	end

	function self.start()
		raceStartedAt = os.clock()
		finishedCount = 0
		firstFinishAt = nil
		racers = {}

		checkpoints = {}
		local cpFolder = gameLogic and gameLogic:FindFirstChild("Checkpoints")
		if cpFolder then
			local byIndex: { [number]: Vector3 } = {}
			for _, child in cpFolder:GetChildren() do
				if child:IsA("BasePart") then
					local idx = tonumber(child.Name:match("^Checkpoint(%d+)$"))
					if idx then
						byIndex[idx] = child.Position
					end
				end
			end
			local i = 1
			while byIndex[i] do
				checkpoints[i] = byIndex[i]
				i += 1
			end
		end

		finishPos = lapPart and lapPart.Position or nil
		finishFwd, finishRight = nil, nil
		if finishPos and #checkpoints > 0 then
			local flat = Vector3.new((checkpoints[1] - finishPos).X, 0, (checkpoints[1] - finishPos).Z)
			if flat.Magnitude > 1e-3 then
				finishFwd = flat.Unit
				finishRight = Vector3.new(finishFwd.Z, 0, -finishFwd.X)
			end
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
				nextCp = 1,
				misses = 0,
				prevFwd = if startPos then signedFwd(startPos) else nil,
				lastRejectAt = 0,
			}
		end

		running = true
		task.spawn(function()
			local lastBroadcast = 0
			while running do
				task.wait(PROGRESS_INTERVAL)
				if not running then
					break
				end
				local pos = positions()
				advance(pos)
				if os.clock() - lastBroadcast >= POSITION_INTERVAL then
					lastBroadcast = os.clock()
					broadcastPositions(pos)
				end
			end
		end)
	end

	function self.stop()
		running = false
	end

	function self.isComplete(): boolean
		local any = false
		for _, state in racers do
			any = true
			if not state.finishedAt then
				return false
			end
		end
		return any
	end

	function self.firstFinishAt(): number?
		return firstFinishAt
	end

	function self.results(): { any }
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
				return (a.finishPosition or 0) < (b.finishPosition or 0)
			end
			if a.lap ~= b.lap then
				return a.lap > b.lap
			end
			return a.lastLapAt < b.lastLapAt
		end)
		for i, entry in list do
			entry.position = i
		end
		return list
	end

	return self
end

return LapTracker
