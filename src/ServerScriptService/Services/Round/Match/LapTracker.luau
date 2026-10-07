--@title: LapTracker
--[[@description:
	Per-match lap counting + live standings — the multi-match form of LapService. Each match runs on
	its OWN map instance (its own arena slot), so a LapTracker is handed THAT instance's lap-detection
	part + checkpoints (from the match's mapHandle) and only watches its own racers crossing them,
	sending lap/standings events to its match's members via `send` (not FireAllClients). Closure-table
	handle (no metatables), driven by Match.

	A lap is a forward crossing of the racer's own grid seam on the RoadNodes chain, gated on having
	visited LAP_NODE_FRACTION of the nodes since the last one. Nodes are the gate rather than the map's
	3-4 Checkpoints because four gates are far too coarse to catch a skip. Position on the chain is
	re-read every poll, never accumulated: a running distance total drifts off the racing line the
	instant anything is clipped or teleported, and it takes the lap boundary and the standings with it.
	Maps with no usable RoadNodes still fall back to the finish-plane + checkpoint path below.

	send(remoteName, payload) — fan out to this match's recipients (members + spectators).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local MapConfig = require(Config.MapConfig)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local Log = require(ReplicatedStorage.Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)
local RoadPath = Import("Scripts/RoadPath")
local Catchup = Import("Catchup")
local KartRegistry = require(game:GetService("ServerScriptService").Services.KartService.Registry)
local KartPlacement = require(game:GetService("ReplicatedStorage").Scripts.Kart.Util.KartPlacement)

-- Forward-node search window each poll (~48 studs at 4-stud spacing): wide enough to keep
-- up with a fast kart between polls, tight enough to not jump across a hairpin.
local NODE_WINDOW = 12

local LapTracker = {}

local MIN_CROSS_VELOCITY = 5
local CHECKPOINT_RADIUS = 60
local MAX_CHECKPOINT_MISS = 2
local FINISH_HALF_WIDTH = 45
local PROGRESS_INTERVAL = 1 / 12
local POSITION_INTERVAL = 0.4

-- Kart attributes replicate RELIABLY to every client in the server, with no per-match filtering, so a
-- rewrite at POSITION_INTERVAL costs everyone -- including players in another match and the lobby.
-- Write only on a real change.
local function setIfChanged(inst: Instance, name: string, value: any)
	if inst:GetAttribute(name) ~= value then
		inst:SetAttribute(name, value)
	end
end

-- Ping is the one standings stat that never settles: raw ms moves nearly every poll, so an unbucketed
-- write churned 2.5 replications/s/kart for a Tab-panel readout nobody reads to the millisecond.
local PING_BUCKET_MS = 10

-- A poll longer than this (a server hitch) is clamped, so a stall can't be read as a teleport.
local PROGRESS_MAX_DT = 0.5

-- LAP GATE. A lap is a seam crossing that the racer EARNED by actually visiting the road, measured as
-- the fraction of this map's nodes touched since the last counted lap. Nodes replaced the old 3-4
-- Checkpoints because 4 gates are too coarse to catch a real skip; a node chain is a gate every few
-- studs. Well below 1.0 on purpose -- an intended shortcut cuts a corner and legitimately misses the
-- nodes around it, so demanding every node would reject the fast line. 0.5 is set for how fat this
-- game's shortcuts are; it buys leniency at the cost of tolerating a half-track skip, so raise it if a
-- map is ever found to be cuttable in half.
local LAP_NODE_FRACTION = 0.5
-- Nodes are marked between polls, not per node, so a normally-driven gap gets filled in. Past this the
-- gap wasn't DRIVEN (a fling, a rescue, a fold-back rescan, a cut across the map) and only the landing
-- node is marked -- leaving the skipped ones unvisited, which is precisely what the gate measures.
-- Sized above one poll of honest travel: ~4.6 nodes at racing pace on 4-stud spacing at PROGRESS_INTERVAL.
local NODE_FILL_MAX = 12
-- TELEPORT DETECTION. Respawns, fall rescues, unstucks and PoseGuard snap-backs move a kart without it
-- driving there, and billing that as travel is what used to desync lap counting permanently. Detected
-- here off world displacement (NOT road progress -- a shortcut covers road fast while covering studs
-- normally, so a progress-based test punishes exactly the line we want to allow). A detected jump
-- re-seeds the tracker without marking any nodes, so it is worth nothing -- but the seam crossing is
-- still tested, because a rescue near the line lands on the node just PAST it and dropping the test
-- there costs the racer the lap they already drove.
-- Horizontal only, matching RoadPath: a void fall must not read as a teleport, its rescue must.
local TELEPORT_SLOP = 1.5
local TELEPORT_MIN_STUDS = 40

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
-- DELIBERATELY ENORMOUS. This is a party racer on Roblox, not a competitive ladder: being grabbed once
-- while doing nothing wrong loses a player, and we lose nothing by tolerating a wide line, a shove, a
-- long shortcut or a bit of desync. At these numbers only someone parked far outside the course for
-- half a minute trips it -- and the lap gate already refuses to credit a lap they did not drive, which
-- is the part that actually protects the race.
local OFF_TRACK_STUDS = 1000
-- Height ABOVE the road only. Below is a fall, which is KartService's watchdog to handle -- racing
-- this one against that one would snap a falling kart sideways mid-plunge.
local OFF_TRACK_HEIGHT = 600
-- Ramps, big air off a jump ability and a long knockback all read as off-track for a moment. Only a
-- sustained one is a cheat -- and "sustained" means seconds of it, not one bad landing.
local OFF_TRACK_SECONDS = 30
local OFF_TRACK_ATTR = "Kart_OffTrackGuard"

local offTrackArmed = workspace:GetAttribute(OFF_TRACK_ATTR) == true
workspace:GetAttributeChangedSignal(OFF_TRACK_ATTR):Connect(function()
	offTrackArmed = workspace:GetAttribute(OFF_TRACK_ATTR) == true
end)

local loopDelta = RoadPath.loopDelta

-- Live lap/checkpoint tracing to the server console (F9 -> Server while playtesting). Off unless asked
-- for: workspace:SetAttribute("LapDebug", true).
local function lapLog(fmt: string, ...)
	if workspace:GetAttribute("LapDebug") == true then
		Log.print("[LapTracker] " .. string.format(fmt, ...))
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
	progress: number?, -- lap * nodeCount + position within the lap; the ranking scalar (nil w/o nodes)
	-- Node-loop lap counting (maps with a RoadNodes path). seamS is the racer's own grid coordinate on
	-- the chain, so lap N lands at the point they started from however the LapDetection part is placed.
	-- prevS is the last wrapped coordinate; a lap is prevS -> curS crossing seamS forward with enough of
	-- `visited` filled. Deliberately NOT an accumulator: a distance total drifts off the racing line the
	-- moment anything is clipped or teleported, and takes the lap boundary with it.
	seamS: number?,
	prevS: number?,
	prevPos: Vector3?, -- last polled world position, for teleport detection
	visited: { [number]: boolean }?, -- nodes touched since the last counted lap
	visitedCount: number?,
	offTrackSince: number?,
	-- Set when a reposition drops the racer back BEHIND a seam they have already banked. The next
	-- forward crossing is that same seam a second time, so it is consumed silently rather than run
	-- through the gate, which would reject it (the lap's nodes were cleared when it was credited) and
	-- toast a skip warning at someone who just got rescued.
	seamDebt: boolean?,
	dbgSection: number?, -- last logged quarter-of-lap (0..3), so section changes print once
}

local function kartByOwner(ownerId: number): Model?
	return MatchScene.findByOwner(ownerId)
end

-- Mark the nodes between two tracked indices, walking FORWARD around the loop (fromIdx exclusive,
-- toIdx inclusive). A gap wider than NODE_FILL_MAX marks only the landing node -- see NODE_FILL_MAX.
local function markVisited(state: RacerState, fromIdx: number, toIdx: number, nodes: number)
	local visited = state.visited
	if not visited then
		return
	end
	local function mark(i: number)
		if not visited[i] then
			visited[i] = true
			state.visitedCount = (state.visitedCount or 0) + 1
		end
	end
	local gap = (toIdx - fromIdx) % nodes
	if gap == 0 or gap > NODE_FILL_MAX then
		mark(toIdx)
		return
	end
	for k = 1, gap do
		mark((fromIdx + k - 1) % nodes + 1)
	end
end

local function clearVisited(state: RacerState)
	state.visited = {}
	state.visitedCount = 0
	if state.nodeIdx > 0 then
		state.visited[state.nodeIdx] = true
		state.visitedCount = 1
	end
end

-- Lazy + cold: only ever reached by the off-track guard, and requiring KartService at load would pull
-- the whole spawn/lifecycle stack in behind a module Match already requires.
local function recoverToTrack(userId: number)
	local player = Players:GetPlayerByUserId(userId)
	if not player then
		return -- a bot: no client to be modified, so nothing to recover from
	end
	local KartService = require(game:GetService("ServerScriptService").Services.KartService.Main) :: any
	KartService:RecoverToTrack(player, "off-track guard")
end

-- mapName: drives lap/min-lap config; gameLogic + lapPart: this match's map-instance geometry;
-- players: this match's human racers; bots: its AI racers (BotDriver.roster), which are tracked
-- exactly the same way -- everything below works off userId + the kart that owns it, and a bot's
-- negative owner id resolves through both. Without them a bot side scores nothing and a 2v2 against
-- AI is decided before it starts. send: scoped fan-out.
export type BotRacer = { ownerId: number, name: string }

function LapTracker.new(mapName: string, gameLogic: Instance?, lapPart: BasePart?, players: { Player }, send: (string, any) -> (), bots: { BotRacer }?, lateFade: boolean?)
	local self = {}

	local mapConfig = MapConfig.Get(mapName)
	local catchup = Catchup.new(lateFade) -- per-match: a shared band has every concurrent match wiping the others' state
	local racers: { [number]: RacerState } = {} -- keyed by userId (negative = a bot)
	local checkpoints: { Vector3 } = {}
	local nodePath: RoadPath.Path? = nil
	-- An OPEN road chain (RoadNodes.Loop = false) is a point-to-point track: there is no seam to wrap
	-- back over, so the run is banked on the finish plane at the far end instead.
	local sprint = false
	local lastAdvanceAt = 0
	local finishPos: Vector3?, finishFwd: Vector3?, finishRight: Vector3? = nil, nil, nil
	local raceStartedAt = 0
	local firstFinishAt: number? = nil
	local running = false
	local lapListeners: { (number, number) -> () } = {}
	-- Standings listeners: the same leader-first {userId, lapsDone} list Catchup is fed. BotGovernor
	-- rides this rather than recomputing progress, so the bots pace against exactly the numbers the
	-- scoreboard is showing.
	local standingsListeners: { ({ { userId: number, lapsDone: number? } }) -> () } = {}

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
				-- Body fallback via KartPlacement, which refuses it for a parked (drawn-rider) kart: no
				-- answer beats the parking lot, and the next tick has a real pose.
				local kart = kartByOwner(state.userId)
				local body = if kart then KartPlacement.bodyOf(kart) else nil
				if body then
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

	-- A forward seam crossing on the node path, put through the earned-lap gate. `note` names the path
	-- it arrived on so the console trace distinguishes a driven crossing from a repositioned one.
	local function creditCrossing(state: RacerState, now: number, curRel: number, nodes: number, note: string)
		if state.seamDebt then
			state.seamDebt = nil
			lapLog("%s re-crossed the line they were rescued back over — lap %d already banked",
				state.name, state.lap)
			return
		end
		local needed = math.ceil(nodes * LAP_NODE_FRACTION)
		local hit = state.visitedCount or 0
		if now - state.lastLapAt < (mapConfig and mapConfig.MinLapTime or 0) then
			lapLog("%s crossed the line too soon after lap %d — ignored", state.name, state.lap)
			return
		end
		if hit < needed then
			lapLog("%s lap REJECTED: only %d/%d nodes visited (need %d)", state.name, hit, nodes, needed)
			if now - state.lastRejectAt > 2 then
				state.lastRejectAt = now
				send("LapRejected", { userId = state.userId })
			end
			return
		end
		state.lap += 1
		state.lastLapAt = now
		state.nextCp = 1 -- re-arm the checkpoint log for the new lap
		state.misses = 0
		clearVisited(state)
		state.progress = state.lap * nodes + curRel
		lapLog("%s ✓ COMPLETED lap %d (%d/%d nodes visited%s)", state.name, state.lap, hit, nodes, note)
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
			-- Primary: node-loop lap counting. A lap is a forward crossing of the racer's own grid seam,
			-- gated on having actually visited LAP_NODE_FRACTION of the chain since the last one. Position
			-- on the chain is read fresh every poll rather than accumulated, so nothing -- a clip, a fling,
			-- a respawn -- can drift the lap boundary off the line the way a distance total does.
			if nodePath and state.seamS and state.prevS and state.prevPos then
				local nodes = #nodePath.positions
				local prevIdx = state.nodeIdx
				state.nodeIdx = RoadPath.track(nodePath, p, state.nodeIdx, NODE_WINDOW)
				if offTrackArmed then
					local node = nodePath.positions[state.nodeIdx]
					local ndx, ndz = p.X - node.X, p.Z - node.Z
					local strayed = (ndx * ndx + ndz * ndz) > OFF_TRACK_STUDS * OFF_TRACK_STUDS
						or (p.Y - node.Y) > OFF_TRACK_HEIGHT
					-- ON THE ROAD, JUST NOT WHERE WE EXPECTED. The test above measures against the node
					-- our lap tracking thinks they are at; a racer who is genuinely on the track but at a
					-- different point on it (tracking briefly behind, a legal shortcut, a spin) reads as
					-- strayed and gets grabbed. Live: a tutorial racer was "rescued" EIGHT studs and quit
					-- eleven seconds later. If any node at all is close, they are on the track -- leave
					-- them alone. Off-track recovery is for someone who has genuinely left the course.
					if strayed then
						local near = nodePath.positions[RoadPath.nearestIndex(nodePath, p)]
						local nx, nz = p.X - near.X, p.Z - near.Z
						if (nx * nx + nz * nz) <= OFF_TRACK_STUDS * OFF_TRACK_STUDS
							and (p.Y - near.Y) <= OFF_TRACK_HEIGHT then
							strayed = false
						end
					end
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
				-- Absolute on an open chain: seam-relative coordinates wrap, so a sprinter who reversed
				-- behind the grid would read as one node short of the finish instead of last.
				local prevRel = if sprint then state.prevS else (state.prevS - state.seamS) % nodes
				local curRel = if sprint then curS else (curS - state.seamS) % nodes
				local step = if sprint then curS - state.prevS else loopDelta(curS, state.prevS, nodes)

				-- Moved further than the kart could have driven: something repositioned it. Re-seed and
				-- mark no nodes -- the jump bought no road.
				local dxw, dzw = p.X - state.prevPos.X, p.Z - state.prevPos.Z
				local worldStep = math.sqrt(dxw * dxw + dzw * dzw)
				local teleportStuds = math.max(
					KartRegistry.plausibleTopSpeed(state.userId) * dt * TELEPORT_SLOP,
					TELEPORT_MIN_STUDS)
				if worldStep > teleportStuds then
					lapLog("%s repositioned %.0f studs (>%.0f) — re-seeding",
						state.name, worldStep, teleportStuds)
					-- The crossing IS still tested. A rescue anchors to the nearest road node, and near the
					-- line the nearest node is often the one just PAST it, so a fall in the last few studs of
					-- a lap lands the racer over their own seam. Dropping the test there ate the lap they had
					-- already driven and made them run the whole thing again. Withholding the node marks is
					-- what keeps this honest: the gate below still demands LAP_NODE_FRACTION of the chain
					-- visited on the road, which a jump can never supply.
					local jumpedSeam = not sprint and step >= 0 and curRel < prevRel
					local fellBackOverSeam = not sprint and step < 0 and curRel > prevRel
					state.prevS = curS
					state.prevPos = p
					state.progress = state.lap * nodes + curRel
					if sprint then
						-- Re-seeded past the line by a rescue: the plane test below must not read the jump
						-- as a crossing it drove.
						state.prevFwd = signedFwd(p)
					end
					if jumpedSeam then
						creditCrossing(state, now, curRel, nodes, ", repositioned over the line")
					elseif fellBackOverSeam and state.lap > 0 then
						state.seamDebt = true
					end
					continue
				end

				markVisited(state, prevIdx, state.nodeIdx, nodes)
				state.prevS = curS
				state.prevPos = p
				-- Ranking = laps EARNED plus honest position within the current one. A skip can't buy rank
				-- because it can't buy the lap, and the within-lap term is read off a PoseGuard-clamped
				-- position, so neither half needs a second speed cap of its own.
				state.progress = state.lap * nodes + curRel

				local section = math.floor(curRel / nodes * 4) -- 0..3 quarter of the current lap
				if section ~= state.dbgSection then
					lapLog("%s at %d%% of lap %d (node %d/%d, nodes hit %d/%d)", state.name, section * 25,
						state.lap + 1, state.nodeIdx, nodes, state.visitedCount or 0, nodes)
					state.dbgSection = section
				end

				-- Forward crossing of the seam: travelling forward, the seam-relative coordinate climbs and
				-- wraps back to ~0 as it passes. Reversing over the line steps it backward and counts nothing.
				if sprint then
					-- Forward crossing of the authored LapDetection plane at the end of the chain. No
					-- lateral gate: the racer is tracked ON the chain, and creditCrossing's node-visited
					-- gate is what rejects a cut.
					local fwd = signedFwd(p)
					if state.prevFwd ~= nil and state.prevFwd < 0 and fwd >= 0 then
						creditCrossing(state, now, curRel, nodes, ", finish plane")
					end
					state.prevFwd = fwd
				elseif step >= 0 and curRel < prevRel then
					creditCrossing(state, now, curRel, nodes, "")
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
		for _, cb in standingsListeners do
			task.spawn(cb, standings)
		end
		-- The kart attributes are the SINGLE owner of a racer's live standings: they reach racers and
		-- spectators alike, survive a late join, and the spectator board already builds itself from
		-- nothing else. RacePositions below is therefore just the ORDER -- rank is the index, and name /
		-- lap are read off the kart by whoever draws the row.
		local order = {}
		for rank, e in list do
			local kart = kartByOwner(e.userId)
			if kart then
				setIfChanged(kart, "Place", rank)
				setIfChanged(kart, "Lap", e.lap)
				local p = Players:GetPlayerByUserId(e.userId)
				if p then
					local ms = p:GetNetworkPing() * 1000
					setIfChanged(kart, "Ping", math.round(ms / PING_BUCKET_MS) * PING_BUCKET_MS)
				end
			end
			table.insert(order, e.userId)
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
		sprint = nodePath ~= nil and not nodePath.loop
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

		local function seed(userId: number, name: string)
			local kart = kartByOwner(userId)
			-- The SEAM comes off this, so a wrong answer here misplaces every lap the racer drives. A
			-- drawn rider's Body is 150k studs out (KartPlacement), which put their seam nowhere near the
			-- grid and had their laps rejected for visiting too few nodes.
			local startPos = KartRegistry.positionByUserId(userId)
				or (kart and KartPlacement.position(kart))
				or finishPos
			if kart and startPos then
				kart:SetAttribute("LapStart", startPos) -- the HUD progress bar measures each lap from here
			end
			-- Grid coordinate on the racing line. It is this racer's own seam, so lap N lands where they
			-- started — consistent regardless of where the LapDetection part sits relative to the grid.
			local startIdx = if nodePath and startPos then RoadPath.nearestIndex(nodePath, startPos) else 0
			local seamS = if nodePath and startPos then RoadPath.progress(nodePath, startPos, startIdx) else nil
			local state: RacerState = {
				userId = userId,
				name = name,
				lap = 0,
				lastLapAt = raceStartedAt,
				nextCp = 1,
				misses = 0,
				prevFwd = if startPos then signedFwd(startPos) else nil,
				lastRejectAt = 0,
				nodeIdx = startIdx,
				seamS = seamS,
				prevS = seamS,
				prevPos = startPos,
				progress = if seamS then 0 else nil,
			}
			clearVisited(state)
			racers[userId] = state
		end

		for _, player in players do
			seed(player.UserId, player.Name)
		end
		for _, bot in (bots or {}) do
			seed(bot.ownerId, bot.name)
		end

		lapLog("start '%s': mode=%s nodes=%d checkpoints=%d racers=%d (+%d bots)", mapName,
			if not nodePath then "finish-plane(fallback)" elseif sprint then "point-to-point" else "node-loop",
			if nodePath then #nodePath.positions else 0, #checkpoints, #players, #(bots or {}))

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

	function self.onStandings(cb: ({ { userId: number, lapsDone: number? } }) -> ())
		table.insert(standingsListeners, cb)
	end

	-- Point-to-point map: the race is over as soon as a run is banked (Match ends it there).
	function self.isSprint(): boolean
		return sprint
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
