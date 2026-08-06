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
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local Import = require(script:FindFirstAncestor("Services").Import)
local RoadPath = Import("RoadPath")
local Catchup = Import("Catchup")
local KartRegistry = require(game:GetService("ServerScriptService").Services.KartService.Registry)

-- Forward-node search window each poll (~10 nodes ≈ 40 studs at 4-stud spacing): wide enough to keep
-- up with a fast kart between polls, tight enough to not jump across a hairpin.
local NODE_WINDOW = 12

local LapTracker = {}

local MIN_CROSS_VELOCITY = 5
local CHECKPOINT_RADIUS = 60
local MAX_CHECKPOINT_MISS = 2
local FINISH_HALF_WIDTH = 45
local PROGRESS_INTERVAL = 1 / 12
local POSITION_INTERVAL = 0.4

-- Anti-cheat backstop (docs/anticheat.md). Positions arrive from the driver's client, so a spoofed
-- one could otherwise be spent directly on laps + standings + the payout that hangs off them. Each
-- racer's credited travel comes out of a bucket refilling at their kart's plausible top speed, so
-- progress can never outrun what the kart could physically have driven. The bucket (rather than a
-- flat per-poll cap) is what keeps a legitimate fling or knockback fully credited -- it is one large
-- displacement, not sustained speed, and PoseGuard already bounds it to a shorter burst than this.
local PROGRESS_BURST_SECONDS = 1.5
-- A poll longer than this (a server hitch) refills at most this much, so nobody banks credit for
-- time the race wasn't advancing.
local PROGRESS_MAX_DT = 0.5

-- Off-track guard. OPTIONAL and OFF by default -- arm it with workspace Kart_OffTrackGuard = true.
-- The pose budget bounds how fast a kart moves but not WHERE it is, so a modified client can hover
-- or drive far off the course. It wins nothing (progress is capped, and measured on XZ), but it
-- looks broken to everyone else, so this is about the view more than the scoreboard -- which is
-- exactly why it defaults off: it can only ever cost a legitimate player, never gain them anything.
--
-- Deliberately not a physics check. The server doesn't simulate karts and never applies the sim's
-- gravity, so "are they falling correctly" isn't a question it can ask. "Are they anywhere near the
-- track" is, and it answers hovering, wall-clipping and off-course driving with one rule, off data
-- the tracker already computes (the racer's nearest road node).
local OFF_TRACK_STUDS = 120
-- Height ABOVE the road only. Below is a fall, which is KartService's watchdog to handle -- racing
-- this one against that one would snap a falling kart sideways mid-plunge.
local OFF_TRACK_HEIGHT = 80
-- Ramps, big air off a jump ability and a long knockback all read as off-track for a moment. Only a
-- sustained one is a cheat.
local OFF_TRACK_SECONDS = 3
local OFF_TRACK_ATTR = "Kart_OffTrackGuard"

local offTrackArmed = workspace:GetAttribute(OFF_TRACK_ATTR) == true
workspace:GetAttributeChangedSignal(OFF_TRACK_ATTR):Connect(function()
	offTrackArmed = workspace:GetAttribute(OFF_TRACK_ATTR) == true
end)

-- Shortest signed step between two loop coordinates (both in [1, n+1)), so crossing the node-N -> node-1
-- seam reads as a small +1 forward step, not a big -n jump. Used to accumulate unwrapped travel.
local function loopDelta(cur: number, prev: number, n: number): number
	local d = cur - prev
	if d > n / 2 then
		d -= n
	elseif d < -n / 2 then
		d += n
	end
	return d
end

-- Live lap/checkpoint tracing to the server console (F9 -> Server while playtesting). On by default while
-- we tune lap detection; silence at runtime with  workspace:SetAttribute("LapDebug", false)  (no resync).
local function lapLog(fmt: string, ...)
	if workspace:GetAttribute("LapDebug") ~= false then
		print("[LapTracker] " .. string.format(fmt, ...))
	end
end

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
	nodeIdx: number, -- position on the RoadNodes chain (0 = map has no path; fall back to checkpoints)
	progress: number?, -- distance travelled along the racing line (node units); the ranking scalar (nil w/o nodes)
	-- Node-loop lap counting (maps with a RoadNodes path): u = unwrapped loop coordinate accumulated via
	-- loopDelta; spawnU = u at the grid. lap = floor((u - spawnU) / nodeCount). prevS = last wrapped coord.
	u: number?,
	spawnU: number?,
	prevS: number?,
	stepBudget: number?, -- node units of travel this racer may still be credited for (see above)
	offTrackSince: number?,
	dbgSection: number?, -- last logged quarter-of-lap (0..3), so section changes print once
}

local function kartByOwner(ownerId: number): Model?
	return MatchScene.findByOwner(ownerId)
end

-- Lazy + cold: only ever reached by the off-track guard, and requiring KartService at load would pull
-- the whole spawn/lifecycle stack in behind a module Match already requires.
local function recoverToTrack(userId: number)
	local player = Players:GetPlayerByUserId(userId)
	if not player then
		return -- a bot: no client to be modified, so nothing to recover from
	end
	local KartService = require(game:GetService("ServerScriptService").Services.KartService.Main) :: any
	KartService:RecoverToTrack(player)
end

-- mapName: drives lap/min-lap config; gameLogic + lapPart: this match's map-instance geometry;
-- players: this match's racers; send: scoped fan-out.
function LapTracker.new(mapName: string, gameLogic: Instance?, lapPart: BasePart?, players: { Player }, send: (string, any) -> ())
	local self = {}

	local mapConfig = MapConfig.Get(mapName)
	local catchup = Catchup.new() -- per-match: a shared band has every concurrent match wiping the others' state
	local racers: { [Player]: RacerState } = {}
	local checkpoints: { Vector3 } = {}
	local nodePath: RoadPath.Path? = nil
	local nodeSpacing = 1 -- mean studs per node; converts a speed cap into node units
	local lastAdvanceAt = 0
	local finishPos: Vector3?, finishFwd: Vector3?, finishRight: Vector3? = nil, nil, nil
	local raceStartedAt = 0
	local firstFinishAt: number? = nil
	local running = false
	local lapListeners: { (number, number) -> () } = {}

	-- Every counted lap, whichever path counted it. Overtime (Match) rides this to decide sudden death
	-- the instant a lap lands, rather than polling standings.
	local function announceLap(state: RacerState)
		send("LapUpdated", { userId = state.userId, lap = state.lap })
		for _, cb in lapListeners do
			task.spawn(cb, state.userId, state.lap)
		end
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
			-- Authoritative live position from the registry (keyed by userId); Body fallback only if
			-- somehow unregistered (Body is frozen server-side now, so this is a last resort).
			local pos = KartRegistry.positionByUserId(state.userId)
			if not pos then
				local kart = kartByOwner(state.userId)
				local body = kart and kart:FindFirstChild("Body")
				if body and body:IsA("BasePart") then
					pos = body.Position
				end
			end
			if pos then
				out[state.userId] = pos
			end
		end
		return out
	end

	local function tryCountLap(state: RacerState, now: number)
		if now - state.lastLapAt < (mapConfig and mapConfig.MinLapTime or 0) then
			return
		end
		local kart = kartByOwner(state.userId)
		local speed = kart and KartRegistry.velocityByModel(kart)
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
				lapLog("%s finish-line cross REJECTED: only %d/%d checkpoints hit (unhit %d > allowed %d)",
					state.name, state.nextCp - 1, need, unhit, allowedMiss)
				if state.nextCp > 1 and now - state.lastRejectAt > 2 then
					state.lastRejectAt = now
					send("LapRejected", { userId = state.userId })
				end
				return
			end
		end
		-- Time-limited race: laps just accumulate (they drive the ranking + XP); no lap-goal "finish".
		state.lap += 1
		state.lastLapAt = now
		state.nextCp = 1
		state.misses = 0
		lapLog("%s ✓ COMPLETED lap %d (fallback finish line)", state.name, state.lap)
		announceLap(state)
	end

	local function advance(pos: { [number]: Vector3 })
		local n = #checkpoints
		local now = os.clock()
		local dt = math.clamp(now - lastAdvanceAt, 0, PROGRESS_MAX_DT)
		lastAdvanceAt = now
		for _, state in racers do
			if state.finishedAt then
				continue
			end
			local p = pos[state.userId]
			if not p then
				continue
			end
			-- Real-checkpoint proximity: feeds the fallback lap validation AND (any mode) logs each pass so a
			-- playtester can watch progress live. Node counting doesn't rely on it, but keeping it fed makes the
			-- checkpoint log + distToTarget HUD work everywhere.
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
					for i = state.nextCp, reached do
						lapLog("%s passed checkpoint %d/%d (on lap %d)", state.name, i, n, state.lap + 1)
					end
					state.misses += reached - state.nextCp
					state.nextCp = reached + 1
				end
			end
			-- Primary: node-loop lap counting. Track the racer along the RoadNodes racing line, accumulate
			-- unwrapped travel (u), and derive the lap from full loops completed since the grid. A lap needs a
			-- whole forward loop of node travel, so there's no shortcut to farm and no finish plane / lateral
			-- gate to mis-tune; progress (u - spawnU) doubles as the ranking scalar.
			if nodePath and state.u and state.spawnU and state.prevS then
				local nodes = #nodePath.positions
				state.nodeIdx = RoadPath.track(nodePath, p, state.nodeIdx, NODE_WINDOW)
				if offTrackArmed then
					local node = nodePath.positions[state.nodeIdx]
					local ndx, ndz = p.X - node.X, p.Z - node.Z
					local strayed = (ndx * ndx + ndz * ndz) > OFF_TRACK_STUDS * OFF_TRACK_STUDS
						or (p.Y - node.Y) > OFF_TRACK_HEIGHT
					if not strayed then
						state.offTrackSince = nil
					else
						state.offTrackSince = state.offTrackSince or now
						if now - (state.offTrackSince :: number) >= OFF_TRACK_SECONDS then
							state.offTrackSince = nil
							lapLog("%s off-track for %ds — recovering to the track", state.name, OFF_TRACK_SECONDS)
							task.spawn(recoverToTrack, state.userId)
						end
					end
				end
				local curS = RoadPath.progress(nodePath, p, state.nodeIdx)
				-- Credit travel only up to what this kart could have driven. prevS still follows the
				-- racer's real position -- we cap what a step is WORTH, we don't pretend they're
				-- somewhere else, so a spoofed jump simply buys nothing.
				-- Burst sizes the ceiling, sustained sizes the refill -- same split as PoseGuard, and for
				-- the same reason: refilling at peak means 2x base forever buys 2x the laps.
				local burstPerSecond = KartRegistry.plausibleTopSpeed(state.userId) / nodeSpacing
				local perSecond = KartRegistry.sustainedTopSpeed(state.userId) / nodeSpacing
				local budget = math.min(
					burstPerSecond * PROGRESS_BURST_SECONDS,
					(state.stepBudget or 0) + perSecond * dt)
				local raw = loopDelta(curS, state.prevS, nodes)
				local spend = math.min(math.abs(raw), budget)
				state.stepBudget = budget - spend
				state.u += if raw >= 0 then spend else -spend
				state.prevS = curS
				local dist = state.u - state.spawnU
				state.progress = dist
				local section = math.floor((dist % nodes) / nodes * 4) -- 0..3 quarter of the current lap
				if section ~= state.dbgSection then
					lapLog("%s at %d%% of lap %d (node %d/%d, dist %.0f)", state.name, section * 25, state.lap + 1, state.nodeIdx, nodes, dist)
					state.dbgSection = section
				end
				local lap = math.max(0, math.floor(dist / nodes))
				if lap > state.lap then
					state.lap = lap
					state.lastLapAt = now
					state.nextCp = 1 -- re-arm the checkpoint log for the new lap
					state.misses = 0
					lapLog("%s ✓ COMPLETED lap %d (dist %.0f / %d nodes)", state.name, lap, dist, nodes)
					announceLap(state)
				end
				continue
			end
			-- Fallback for maps with no usable RoadNodes: finish-line plane crossing (checkpoints scanned above).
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
			local p = pos[state.userId]
			table.insert(list, {
				userId = state.userId,
				name = state.name,
				lap = state.lap,
				nextCp = state.nextCp,
				toTarget = distToTarget(state, p),
				-- Racing-line rank scalar (lap*nodeCount + progress-along-lap), set in advance(). Finer than
				-- the sparse-checkpoint order and works on checkpoint-less maps; nil → legacy sort below.
				progress = state.progress,
				lastLapAt = state.lastLapAt,
			})
		end
		if #list == 0 then
			return
		end
		table.sort(list, function(a, b)
			-- Racing-line progress wins when the map has road nodes (it already folds in the lap count).
			if a.progress and b.progress then
				if math.abs(a.progress - b.progress) > 1e-4 then
					return a.progress > b.progress
				end
				return a.lastLapAt < b.lastLapAt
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
		-- Rubber-band assist, scaled by the gap to the leader (node progress / nodes = laps done).
		local nodes = if nodePath then #nodePath.positions else 0
		local standings = {}
		for _, e in list do
			table.insert(standings, {
				userId = e.userId,
				lapsDone = if e.progress and nodes > 0 then e.progress / nodes else nil,
			})
		end
		catchup.apply(standings, kartByOwner)
		for rank, e in list do
			local kart = kartByOwner(e.userId)
			if kart then
				-- Live scoreboard stats, stamped on the kart so they replicate to racers AND spectators
				-- (the in-match Tab board reads these off the kart attributes).
				kart:SetAttribute("Place", rank)
				kart:SetAttribute("Lap", e.lap)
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
			})
		end
		send("RacePositions", { total = #order, order = order })
	end

	function self.start()
		raceStartedAt = os.clock()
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

		nodePath = RoadPath.read(gameLogic)
		nodeSpacing = if nodePath then RoadPath.meanSpacing(nodePath) else 1
		lastAdvanceAt = raceStartedAt

		finishPos = lapPart and lapPart.Position or nil
		finishFwd, finishRight = nil, nil
		if finishPos then
			-- Finish-line forward = the racing-line tangent AT the line, not a chord to checkpoint 1: where
			-- CP1 sits past the first bend that chord is rotated tens of degrees, which skews the crossing
			-- test + lateral gate so laps never register. Falls back to the CP1 chord on node-less maps.
			local fwd = if nodePath then RoadPath.headingAt(nodePath, finishPos) else nil
			if not fwd and #checkpoints > 0 then
				local flat = Vector3.new((checkpoints[1] - finishPos).X, 0, (checkpoints[1] - finishPos).Z)
				if flat.Magnitude > 1e-3 then
					fwd = flat.Unit
				end
			end
			if fwd then
				finishFwd = fwd
				finishRight = Vector3.new(fwd.Z, 0, -fwd.X)
			end
		end

		for _, player in players do
			local kart = kartByOwner(player.UserId)
			local body = kart and kart:FindFirstChild("Body")
			local startPos = (body and body:IsA("BasePart")) and body.Position or finishPos
			-- Grid coordinate on the racing line: laps are counted as full loops travelled from here, so the
			-- start-line pass (grid sits just behind the line) is lap 0 and the first completed loop is lap 1 —
			-- consistent regardless of where the LapDetection part sits relative to the grid.
			local startIdx = if nodePath and startPos then RoadPath.nearestIndex(nodePath, startPos) else 0
			local spawnU = if nodePath and startPos then RoadPath.progress(nodePath, startPos, startIdx) else nil
			racers[player] = {
				userId = player.UserId,
				name = player.Name,
				lap = 0,
				lastLapAt = raceStartedAt,
				nextCp = 1,
				misses = 0,
				prevFwd = if startPos then signedFwd(startPos) else nil,
				lastRejectAt = 0,
				nodeIdx = startIdx,
				u = spawnU,
				spawnU = spawnU,
				prevS = spawnU,
				stepBudget = 0,
			}
		end

		lapLog("start '%s': mode=%s nodes=%d checkpoints=%d racers=%d", mapName,
			if nodePath then "node-loop" else "finish-plane(fallback)",
			if nodePath then #nodePath.positions else 0, #checkpoints, #players)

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

	function self.onLap(cb: (userId: number, lap: number) -> ())
		table.insert(lapListeners, cb)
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
				progress = state.progress,
				finished = false, -- time race: nobody "finishes" a lap goal; kept for payout compatibility
			})
		end
		-- Final standings at the buzzer: most laps + furthest along the current lap (node progress) wins.
		-- Falls back to lap count then earliest-reached when the map has no road nodes.
		table.sort(list, function(a, b)
			if a.progress and b.progress then
				if math.abs(a.progress - b.progress) > 1e-4 then
					return a.progress > b.progress
				end
				return a.lastLapAt < b.lastLapAt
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
