--!strict
--@title: KartService
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
Server-side kart spawning + lifecycle. The driver simulates locally and
streams pose; the server writes the anchored Body.CFrame and that replicates
to peers. Server owns: spawn/despawn lifecycle, the authoritative coin
counter (debug-only), and unstuck (raycast a safe spot, pivot the body).
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Scripts
local Log = require(Shared.Log)
local MatchLayer = require(Shared.MatchLayer)
local Zones = require(Shared.Zones)
local ModuleUtils = require(Shared.Utilities.ModuleUtils)
local MatchScene = require(Shared.MatchScene)
local Karts = require(Shared.Abilities.Util.Karts)

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")

local Config = require(script.Parent.Config)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)
local RoundConfig = require(ReplicatedStorage.Config.RoundConfig)

-- Karts every player owns for free. Only Kart5 is free now; every other kart is bought
-- in the Kart showcase shop. Backfilled on profile load so a save that never had Kart5
-- still gets it. "Default" is the spawn backup. NOTE: this only ADDS — a profile that
-- already owns extra karts (e.g. from the old all-free grant) keeps them until reset.
local BASE_KARTS = { "Kart5", "Default" }

local CollisionGroups = require(script.Parent.Physics.Groups)
local DriverMount = require(script.Parent.Lifecycle.DriverMount)
local PlayerRider = require(script.Parent.Lifecycle.PlayerRider)
local Lifecycle = require(script.Parent.Lifecycle.Spawn)
local Unstuck = require(script.Parent.Lifecycle.Unstuck)
local Network = require(script.Parent.Net.Inbound)
local KartRegistry = require(script.Parent.Registry)
local KartPlacement = require(Shared.Kart.Util.KartPlacement)
local RoadPath = require(Shared.RoadPath)
local PoseBatcher = require(script.Parent.Net.PoseBatcher)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local G = CollisionGroups.Groups

local DEBUG_COIN_REMOTE_ENABLED = RunService:IsStudio()

local KartService = {}

local karts: { [Player]: any } = {}
local counters = { nextCollisionId = 1 }

-- Last known on-road pose per player, sampled while grounded. Survives kart
-- destroy (keyed by Player, not inst) so a death/fall mid-race can put the player
-- back on the track instead of at a lobby pad. Cleared on PlayerRemoving.
local lastRoadCFrame: { [Player]: CFrame } = {}
-- When each player last got a free reposition, by ANY route. Keyed by Player, not inst, because the
-- thing it exists to stop is laundering the cooldown through a kart rebuild: Humanoid health is
-- client-writable for your own character, so dying was an unstuck that skipped the wait
-- (docs/anticheat.md). Unstuck and death-respawn share one clock so neither refills the other.
local lastRecoveryAt: { [Player]: number } = {}
-- Per-match-layer RoadNodes folder (the map instance's GameLogic.RoadNodes), keyed by MatchId. Concurrent
-- instanced matches each load their own map at a different arena slot, so a kart's respawn must resolve
-- to ITS match's nodes — a global tag scan could snap a fallen kart onto another match's track. Match
-- sets/clears this per layer; the lobby/legacy single-map path registers nothing and uses the tag scan.
local roadNodesByLayer: { [string]: Instance } = {}
-- How often the last-grounded pose (respawn anchor) is captured. Kept tight: at race speed a slow
-- cadence lags tens of studs behind where the kart actually left the road, so a respawn snaps to a node
-- well before the takeoff point. Just a grounded-check + CFrame write per kart, so it's cheap to poll.
local ROAD_SAMPLE_INTERVAL = 0.15
-- After a respawn, ignore the driver's pose stream and skip fall/water re-detection for this long, so
-- the placement sticks while the client rebootstraps (Inbound reads inst.respawnGuardUntil). Long enough
-- to cover a round-trip; short enough that real re-falls recover quickly.
local RESPAWN_GUARD_SECONDS = 0.5
-- Ceiling on the void-pose hold below (see respawnAt). A driver that never acknowledges the snap
-- must not be frozen out of the pose stream forever, so authority returns to it after this.
local RESPAWN_HOLD_MAX_SECONDS = 4

-- Players mid water-plunge (see the water-hazard loop in Start). Blocks re-trigger and the fall
-- watchdog while the drown sequence owns the recovery.
local drowning: { [Player]: boolean } = {}
local collisionOctree = ModuleUtils.Octree.new()
local kartsFolder: Folder
local templatesFolder: Folder?

local function classifyWorkspacePart(part: BasePart)
	CollisionGroups.classifyTrackPart(part, {
		sceneRoot = workspace:FindFirstChild(MatchScene.MATCHES_ROOT),
	})
end

local function classifyWorkspaceCollisionParts()
	for _, descendant in workspace:GetDescendants() do
		if descendant:IsA("BasePart") then
			classifyWorkspacePart(descendant)
		end
	end
end

local function applyCoinDelta(inst: any, delta: number)
	local newCoins = math.clamp(inst.state.coins + delta, 0, inst.stats.MaxCoins)
	inst.state.coins = newCoins
	inst.kartModel:SetAttribute("Coins", newCoins)
end

local function isDriverMounted(player: Player, inst: any): boolean
	if inst.player ~= player then return false end
	if not inst.kartModel.Parent or not inst.rootPart.Parent then return false end
	if not inst.seatPart or not inst.seatPart.Parent then return false end
	local character = player.Character
	if not character then return false end
	return DriverMount.isMounted(character)
end

local lifecycle: any = nil
local function destroyKart(player: Player) lifecycle.destroyKart(player) end
local function spawnKart(player: Player) lifecycle.spawnKart(player) end
local function onCharacterAdded(player: Player, character: Model) lifecycle.onCharacterAdded(player, character) end

-- Switch the active kart (validates ownership, persists, respawns in place).
-- Returns (false, reason) on failure: "unknown-kart" / "not-owned" /
-- "no-profile" / "spawn-failed".
function KartService.SetEquippedKart(player: Player, kartId: string): (boolean, string?)
	if not lifecycle then return false, "not-ready" end
	return lifecycle.setEquippedKart(player, kartId)
end

-- Destroy and respawn the player's active kart (no equip change).
function KartService.RespawnKart(player: Player): boolean
	if not lifecycle then return false end
	return lifecycle.respawnKart(player)
end

-- Flip the per-driver client drive gate (KartDriveEnable). enabled=false puts the
-- player in non-drivable mode (input ignored); true restores it. Same remote the
-- round start-line lock uses; exposed for admin sabotage (deleteCar/restoreCar).
function KartService.SetDriveEnabled(player: Player, enabled: boolean)
	Network.setDriveEnabled(player, enabled)
end

-- Round-control API (RoundService): spawn/despawn/lock karts during a race.

-- Spawn (or respawn) player's kart sitting on floorCFrame (top face of a map
-- spawn part). kartName is accepted for call-site clarity but the actual kart
-- is resolved from the player's equipped selection inside the lifecycle, which
-- is the same value RoundService passes. Returns the kart Model or nil.
function KartService:SpawnFor(player: Player, _kartName: string?, floorCFrame: CFrame?): Model?
	if not lifecycle then return nil end
	lifecycle.spawnKart(player, floorCFrame)
	local inst = karts[player]
	return inst and inst.kartModel or nil
end

-- The player's live kart model, or nil if they have none spawned.
function KartService:GetKartModel(player: Player): Model?
	local inst = karts[player]
	return inst and inst.kartModel or nil
end

-- Live authoritative world position of a kart (human or bot), from the sim state -- the single
-- source of truth now that the server no longer moves the physical Body. See KartRegistry.
function KartService:LivePositionByModel(model: Instance): Vector3?
	return KartRegistry.positionByModel(model)
end

function KartService:LivePositionByUserId(userId: number): Vector3?
	return KartRegistry.positionByUserId(userId)
end

function KartService:LiveStateByModel(model: Instance): any?
	return KartRegistry.stateByModel(model)
end

-- Despawn the player's kart, if any.
function KartService:DespawnFor(player: Player)
	if not lifecycle then return end
	lifecycle.destroyKart(player)
end

-- Spawn a server-driven bot kart: the real rig, no Player. BotDriver runs Tick.run for it and
-- writes the pose. Returns the kart instance (.kartModel/.rootPart/.overlapProbe/.state/.world/
-- .stats) or nil. attrs are set on the Model (OwnerUserId/KartId/MatchId/TeamId); modelName swaps the
-- DISPLAYED model to a kart skin, exactly as an equipped skin does for a player.
function KartService:SpawnBotKart(kartId: string, cframe: CFrame, attrs: { [string]: any }?, modelName: string?): any
	if not lifecycle then return nil end
	return lifecycle.spawnBotKart(kartId, cframe, attrs, modelName)
end

function KartService:DestroyBotKart(inst: any)
	if lifecycle then lifecycle.destroyBotKart(inst) end
end

-- Despawn every kart in the world (race end / map unload).
function KartService:DespawnAll()
	if not lifecycle then return end
	-- Collect first: destroyKart mutates `karts` while we iterate.
	local players: { Player } = {}
	for player in karts do
		table.insert(players, player)
	end
	for _, player in players do
		lifecycle.destroyKart(player)
	end
end

-- Freeze/unfreeze a kart on the start line: locked=true pins the driver's pose to the grid slot
-- and zeroes client input; locked=false releases at GO. The replicated "Parked" attr also makes
-- peers' contact resolver ignore it, so a crowded grid doesn't shove neighbours around during the
-- countdown. lockAnchor is the slot Net/Inbound pins to: the kart is spawned at the pad's face and
-- the client integrator is what settles it to ride height, so the gate has to pass vertical motion.
function KartService:SetLockedForRound(model: Model, locked: boolean)
	model:SetAttribute("Parked", locked or nil)
	-- Release = GO, so this is where the no-bump grace starts (see RoundConfig.StartNoBumpTime).
	-- Server clock: the driver's sim reads it off the mirrored attribute.
	local grace = RoundConfig.StartNoBumpTime or 0
	model:SetAttribute("NoBumpUntil", if locked or grace <= 0 then nil else workspace:GetServerTimeNow() + grace)
	for player, inst in karts do
		if inst.kartModel == model then
			inst.lockedByRound = locked
			inst.lockAnchor = if locked
				then (inst.state.position or (inst.rootPart and inst.rootPart.Position))
				else nil
			Network.setDriveEnabled(player, not locked)
			return
		end
	end
end

-- Map-relative fall-rescue plane. RoundService sets this from MapService:GetFallRescueY() when a race
-- map loads (and clears it on unload) so a kart that drives off the track is rescued ~1 second into
-- the fall instead of plunging all the way to FallenPartsDestroyHeight.
local customFallRescueY: number? = nil
-- Per-match-layer fall plane: concurrent instanced matches live on their own maps at different arena
-- slots, so each match's karts need that map's rescue Y (keyed by MatchId), falling back to the global
-- one. Match sets/clears this for its layer.
local fallRescueYByLayer: { [string]: number } = {}

-- Authored no-drive volumes (GameLogic.KillVolumes/*). A single rescue plane can only ask "how low
-- is this kart", which on a map whose off-road scenery sits ABOVE the plane (Studs' town floor is
-- ~5 studs under the road, the plane another ~5 under that) is never true -- so a player who leaves
-- the road just drives around out there. A volume answers "is this kart somewhere it shouldn't be"
-- instead: a box that catches a kart inside it OR anywhere below its top face within its footprint,
-- i.e. the bottom is infinite. One slab laid over an off-road area covers everything under it,
-- including the fall off its edge, and a tilted slab tilts its "below" with it.
--
-- Purely additive: the KillPlane / bounds plane above still runs, so a kart flung outside every
-- volume's footprint is still caught by it.
local killVolumesByLayer: { [string]: { BasePart } } = {}
local globalKillVolumes: { BasePart } = {}

local function readKillVolumes(gameLogic: Instance?): { BasePart }
	local folder = gameLogic and gameLogic:FindFirstChild("KillVolumes")
	if not folder then
		return {}
	end
	local parts: { BasePart } = {}
	for _, p in folder:GetDescendants() do
		if p:IsA("BasePart") then
			table.insert(parts, p)
		end
	end
	return parts
end

local EMPTY_VOLUMES: { BasePart } = {}

local function killVolumesFor(inst: any): { BasePart }
	local layer = inst.kartModel and inst.kartModel:GetAttribute("MatchId")
	return MatchLayer.scopedFor(layer, killVolumesByLayer, globalKillVolumes, EMPTY_VOLUMES)
end

local function inKillVolume(inst: any, pos: Vector3): boolean
	for _, v in killVolumesFor(inst) do
		if v.Parent then
			local p = v.CFrame:PointToObjectSpace(pos)
			local half = v.Size * 0.5
			if p.Y <= half.Y and math.abs(p.X) <= half.X and math.abs(p.Z) <= half.Z then
				return true
			end
		end
	end
	return false
end

-- The Y below which this kart counts as fallen.
local function rescueYFor(inst: any): number
	local y = workspace.FallenPartsDestroyHeight + Config.FALL_RESCUE_MARGIN_STUDS
	local layer = inst.kartModel and inst.kartModel:GetAttribute("MatchId")
	-- The global plane belongs to the shared map (MatchManager latches it for the server's life) and
	-- means nothing off it. scopedFor keeps it to the lobby: a layer with its own world and no plane
	-- registered falls back to the destroy-height baseline above, never to another map's floor.
	local mapY = MatchLayer.scopedFor(layer, fallRescueYByLayer, customFallRescueY, nil)
	if mapY and mapY > y then
		y = mapY
	end
	return y
end

-- Place the kart at a known-good pose (a road node or a last-grounded sample) and let the sim settle.
-- Deliberately NO upward safe-spot search (the old findSafePosition): raycasting from ~80 studs above
-- the target hits an overpass/tunnel ceiling and strands the kart on top of it. Both target kinds are
-- already on the road, so we drop the kart a hair above the target at ride height and the integrator
-- ground-snaps it within a tick.
local function respawnAt(player: Player, target: CFrame, speed: number?): boolean
	local inst = karts[player]
	if not inst then return false end

	local _, yaw = target:ToOrientation()
	inst.state.yaw = yaw
	lifecycle.rebuildServerCastFilters(inst)

	local lift = (inst.stats and inst.stats.RestingYOffset or 2) + 2
	Unstuck.resetKartAt(inst, target.Position + Vector3.new(0, lift, 0), nil, nil)
	local launch = speed or 0
	inst.state.velocity = launch
	inst.respawnGuardUntil = os.clock() + RESPAWN_GUARD_SECONDS
	-- The timed guard alone loses the race whenever the client takes longer than it to rebootstrap
	-- (ping spike, streaming pause): the first packet past the deadline is STILL the falling pose,
	-- the server adopts it, the watchdog re-fires, and the player falls over and over. So also refuse
	-- any pose that is itself below the fall plane until the driver sends one that isn't — i.e. hold
	-- until the client demonstrably applied the snap, not until a clock says it should have. Same
	-- test the watchdog uses, kill volumes included: a volume catch happens nowhere near the fall
	-- plane, so a plane-only hold would let the stale in-volume pose straight back in.
	local voidY = rescueYFor(inst)
	inst.respawnRejectPose = function(p: Vector3): boolean
		return p.Y < voidY or inKillVolume(inst, p)
	end
	inst.respawnHoldUntil = os.clock() + RESPAWN_HOLD_MAX_SECONDS

	-- Same post-reset sync as manual unstuck: push the new pose via Snap* so
	-- spectators retarget, and bump UnstuckTick so the driver's OwnKartView
	-- rebootstraps (else it rubber-bands back into the void).
	inst.kartModel:SetAttribute("SnapPosition", inst.state.position)
	inst.kartModel:SetAttribute("SnapYaw", inst.state.yaw)
	inst.kartModel:SetAttribute("SnapVelocity", Vector3.new(-math.cos(yaw), 0, math.sin(yaw)) * launch)
	inst.kartModel:SetAttribute("SnapTimestamp", workspace:GetServerTimeNow())
	inst.kartModel:SetAttribute("UnstuckTick", (inst.kartModel:GetAttribute("UnstuckTick") or 0) + 1)
	return true
end

local function respawnOnRoad(player: Player, speed: number?): boolean
	local target = lastRoadCFrame[player]
	if not target then return false end
	return respawnAt(player, target, speed)
end

function KartService:RespawnOnRoad(player: Player): boolean
	return respawnOnRoad(player)
end

-- A road node's kart-facing CFrame. Kart forward is local -X, so the node's LookVector (the baked
-- down-track tangent) maps to yaw via atan2(z, -x) — the same convention the start grid uses.
local ROAD_NODE_TAG = "RoadNode"
local function nodeCFrame(node: BasePart): CFrame
	local look = node.CFrame.LookVector
	return CFrame.new(node.Position) * CFrame.fromOrientation(0, math.atan2(look.Z, -look.X), 0)
end

-- THE ROAD NODE A PLAYER WAS LAST ACTUALLY ON, walked along the chain instead of asked for by
-- proximity. "Nearest node" is an XZ question, and on a track that runs back alongside (or over)
-- itself the closest node can belong to a section most of a lap ahead: on Underwater players were
-- jumping into the water on purpose, and the rescue handed them the parallel leg. Following the
-- chain from where they were means a rescue can only ever return road they had already driven.
-- Most road distance one grounded sample may move the anchor forward along the chain.
local ROAD_ADVANCE_STUDS = 400
local ROAD_BACK_NODES = 3
-- Grounded on the road beyond the anchor's reach for this long re-seeds it (see noteRoadNode).
local RESEED_SECONDS = 2
-- Grounded further than this from every node is grounded off the road (the seabed under a water
-- map, scenery, a roof), so it does not move the anchor.
local ON_ROAD_STUDS = 200

local lastRoadNode: { [Player]: BasePart } = {}
local lastRoadNodeIdx: { [Player]: number } = {}
local offRoadSince: { [Player]: number } = {}

local function nodeIndex(node: BasePart): number
	local idx = node:GetAttribute("Index")
	if typeof(idx) == "number" then
		return idx
	end
	return tonumber(node.Name:match("^Node(%d+)$")) or math.huge
end

type Chain = { nodes: { BasePart }, loop: boolean, path: RoadPath.Path }

local function buildChain(candidates: { Instance }): Chain?
	local nodes: { BasePart } = {}
	for _, node in candidates do
		-- IN THE WORLD only, same rule as nearestNodeIn: the map library in ServerStorage is fully
		-- tagged, and its nodes are not places a kart can be put.
		if node:IsA("BasePart") and node:IsDescendantOf(workspace) then
			table.insert(nodes, node)
		end
	end
	if #nodes < 2 then
		return nil
	end
	table.sort(nodes, function(a, b)
		return nodeIndex(a) < nodeIndex(b)
	end)
	local folder = nodes[1].Parent
	local loop = folder ~= nil and folder:GetAttribute("Loop") == true
	local positions: { Vector3 } = {}
	for i, node in nodes do
		positions[i] = node.Position
	end
	return { nodes = nodes, loop = loop, path = { positions = positions, loop = loop } }
end

-- The ordered chain for a kart's layer, scoped exactly like nearestTrackNode below. Cached per source
-- (a match layer's folder, or the tag scan) and refreshed on a timer rather than per call: the pose
-- sampler asks for this several times a second per kart, and the tag scan walks every map's nodes.
-- Nodes do not move mid-race, so a few stale seconds after a map swap cost at most a rescue that
-- falls back to the search below. SetRoadNodesForLayer drops a layer's entry when its map goes away.
local GLOBAL_CHAIN_KEY = {}
local CHAIN_REFRESH_SECONDS = 5
local chainCache: { [any]: { chain: Chain?, at: number } } = {}

local function roadChain(player: Player): Chain?
	local inst = karts[player]
	local layer = inst and inst.kartModel and inst.kartModel:GetAttribute("MatchId")
	local key: any = GLOBAL_CHAIN_KEY
	if MatchLayer.hasOwnWorld(layer) then
		local folder = roadNodesByLayer[layer :: string]
		if not folder then
			return nil
		end
		key = folder
	end
	local now = os.clock()
	local entry = chainCache[key]
	if entry and now - entry.at < CHAIN_REFRESH_SECONDS then
		local chain = entry.chain
		if not chain or chain.nodes[1].Parent then
			return chain
		end
	end
	local candidates = if key == GLOBAL_CHAIN_KEY
		then CollectionService:GetTagged(ROAD_NODE_TAG)
		else (key :: Instance):GetChildren()
	local chain = buildChain(candidates)
	chainCache[key] = { chain = chain, at = now }
	return chain
end

local function dist3Sq(a: Vector3, b: Vector3): number
	local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
	return dx * dx + dy * dy + dz * dz
end

-- Move the player's road anchor toward a grounded pose. The anchor only ever creeps along the chain:
-- each sample may advance it at most ROAD_ADVANCE_STUDS of road, which is far more than a kart can
-- drive in one sample and far less than the gap to a neighbouring leg of the track. Being grounded
-- ON the road well away from the anchor for RESEED_SECONDS re-seeds it outright (a fling, an ability,
-- a big jump legitimately lands people down the course) -- a plunge into water never can, because it
-- is neither grounded nor near a node.
local function noteRoadNode(player: Player, pos: Vector3)
	local chain = roadChain(player)
	if not chain then
		return
	end
	local nodes = chain.nodes
	local n = #nodes
	local from = lastRoadNodeIdx[player]
	if from and nodes[from] ~= lastRoadNode[player] then
		from = nil
	end

	local function accept(idx: number)
		lastRoadNodeIdx[player] = idx
		lastRoadNode[player] = nodes[idx]
		offRoadSince[player] = nil
	end

	local function scanAll(): (number?, number)
		local best, bestD = nil, math.huge
		for i, node in nodes do
			local d = dist3Sq(node.Position, pos)
			if d < bestD then
				bestD, best = d, i
			end
		end
		return best, bestD
	end

	local maxDistSq = ON_ROAD_STUDS * ON_ROAD_STUDS
	if not from then
		local best, bestD = scanAll()
		if best and bestD <= maxDistSq then
			accept(best)
		end
		return
	end

	local best, bestD = from, dist3Sq(nodes[from].Position, pos)
	local walked = 0
	local i = from
	while walked < ROAD_ADVANCE_STUDS do
		local nextI = i + 1
		if nextI > n then
			if not chain.loop then break end
			nextI = 1
		end
		walked += (nodes[nextI].Position - nodes[i].Position).Magnitude
		i = nextI
		if i == from then break end
		local d = dist3Sq(nodes[i].Position, pos)
		if d < bestD then
			bestD, best = d, i
		end
	end
	for off = 1, ROAD_BACK_NODES do
		local k = from - off
		if k < 1 then
			if not chain.loop then break end
			k = n + k
		end
		local d = dist3Sq(nodes[k].Position, pos)
		if d < bestD then
			bestD, best = d, k
		end
	end

	if bestD <= maxDistSq then
		accept(best)
		return
	end
	-- Out of the anchor's reach. Hold it until they have been on the road out there long enough that
	-- they cannot have got there by falling.
	local since = offRoadSince[player]
	if not since then
		offRoadSince[player] = os.clock()
		return
	end
	if os.clock() - since < RESEED_SECONDS then
		return
	end
	local far, farD = scanAll()
	if far and farD <= maxDistSq then
		accept(far)
	end
end

-- The anchor, but only if it still belongs to the chain this player is racing on. A node from the
-- map they were on a moment ago is somewhere in another arena; ForgetRecovery clears the anchor on
-- every zone change, and this covers whatever that misses.
local function anchorNodeFor(player: Player): BasePart?
	local node = lastRoadNode[player]
	if not node or not node:IsDescendantOf(workspace) then
		return nil
	end
	local chain = roadChain(player)
	local idx = lastRoadNodeIdx[player]
	if not chain or not idx or chain.nodes[idx] ~= node then
		return nil
	end
	return node
end

-- Nearest RoadNode to `pos` among `candidates`, as a kart-facing CFrame. Distance is horizontal (XZ)
-- so a kart that fell into a void / water still resolves to the closest point on the track above it.
-- nil when there are no node parts.
local function nearestNodeIn(candidates: { Instance }, pos: Vector3): CFrame?
	local best: BasePart? = nil
	local bestDistSq = math.huge
	for _, node in candidates do
		-- IN THE WORLD, or it is not a place a kart can be put. CollectionService tags do not care where
		-- an instance lives, and the map LIBRARY sits in ServerStorage fully tagged -- so the global scan
		-- below offered every node of every map that was never loaded. That is not theoretical: a training
		-- kart was being rescued onto Node59 of the Underwater map, 1100 studs above the lobby in empty
		-- space, where it hung pinned while its sim free-fell away underneath it.
		if node:IsA("BasePart") and node:IsDescendantOf(workspace) then
			local dx = node.Position.X - pos.X
			local dz = node.Position.Z - pos.Z
			local distSq = dx * dx + dz * dz
			if distSq < bestDistSq then
				bestDistSq = distSq
				best = node
			end
		end
	end
	return if best then nodeCFrame(best) else nil
end

-- Nearest track node for a kart, SCOPED to its own match instance. A kart on an instanced match layer
-- (non-empty MatchId) resolves only against that layer's registered RoadNodes — never the global tagged
-- set, which spans every concurrent arena and could snap a fallen kart onto another match's track. If
-- that layer has no nodes registered (map without a racing line), the caller falls back to last-grounded.
-- The lobby/legacy single-map path has no layer registered, so it scans the global tagged set.
local function nearestTrackNode(player: Player, pos: Vector3): CFrame?
	local inst = karts[player]
	local layer = inst and inst.kartModel and inst.kartModel:GetAttribute("MatchId")
	-- hasOwnWorld, not isMatch: this is a DATA question. Under isMatch, training fell to the global scan
	-- below -- every RoadNode tagged anywhere, which includes the whole map LIBRARY in ServerStorage, and
	-- is how a training kart was rescued onto Node59 of a map that was never loaded. A layer with its own
	-- world and no nodes registered correctly resolves to nil, and the caller falls back to last-grounded.
	if MatchLayer.hasOwnWorld(layer) then
		local folder = roadNodesByLayer[layer :: string]
		return if folder then nearestNodeIn(folder:GetChildren(), pos) else nil
	end
	return nearestNodeIn(CollectionService:GetTagged(ROAD_NODE_TAG), pos)
end

-- Recover a kart to the track: nearest road node (track centre, facing down-track), else the last
-- grounded pose, else a fresh spawn.
--
-- Anchor the node search to where the kart was LAST GROUNDED (lastRoadCFrame), NOT where it ended up
-- (`fallbackPos`). Otherwise a player can ramp-fling forward, fall, and respawn at a node further along
-- the lap — skipping track. The grounded sample is the last place they were legitimately on the road
-- before takeoff; `fallbackPos` is only used until the first grounded sample exists.
-- `why` names what decided they needed rescuing (the fall plane, a kill volume, the off-track guard).
-- Every branch below says where they ended up: a rescue that lands somewhere wrong is invisible
-- otherwise, which is exactly how karts were being put on a road node inside an unloaded map.
-- Drowning is ordinary gameplay on a water map rather than a fault, so it is not worth a line per
-- lap per player. A rescue that could place them nowhere still speaks whatever caused it.
local QUIET_REASONS = { drowned = true, wrecked = true }

-- A RESCUE STORM IS NOT A FALL. One rescue is a player who drove off the road; several in a few
-- seconds, from the same place, means the kart is being put back somewhere its OWNER cannot stand --
-- and the usual cause is that the track never streamed to that client, so their integrator finds no
-- floor. The per-rescue lines alone never said this: each one looks reasonable on its own.
local RESCUE_STORM_COUNT = 3
local RESCUE_STORM_WINDOW = 20
type RescueMark = { at: number, why: string, from: Vector3 }
local rescueTimes: { [Player]: { RescueMark } } = {}
local rescueStormed: { [Player]: boolean } = {}

local function noteRescue(player: Player, why: string?, from: Vector3)
	local now = os.clock()
	local times = rescueTimes[player]
	if not times then
		times = {}
		rescueTimes[player] = times
	end
	for i = #times, 1, -1 do
		if now - times[i].at > RESCUE_STORM_WINDOW then
			table.remove(times, i)
		end
	end
	table.insert(times, { at = now, why = why or "unknown", from = from })
	if #times < RESCUE_STORM_COUNT then
		rescueStormed[player] = nil
		return
	end
	if rescueStormed[player] then
		return
	end
	rescueStormed[player] = true
	-- The per-rescue lines are Log.print, i.e. silent in production, so the storm has to carry its own
	-- evidence: what fired each one, where, and the streaming state that is the usual cause.
	local detail: { string } = {}
	for _, m in times do
		table.insert(detail, string.format("%s @ (%.0f, %.0f, %.0f)", m.why, m.from.X, m.from.Y, m.from.Z))
	end
	local ok, streaming = pcall(function()
		return Import("MatchStreaming").describe(player)
	end)
	warn(string.format("[KartService] %s has been rescued %d times in %.0fs - this is not a fall."
		.. " Their client is most likely missing the track (no floor under the kart)."
		.. "\n  falls: %s\n  streaming: %s",
		player.Name, #times, RESCUE_STORM_WINDOW, table.concat(detail, " | "),
		if ok then streaming else "unavailable"))
end

local function rescueLog(player: Player, why: string?, from: Vector3, to: Vector3?, how: string, failed: boolean?)
	noteRescue(player, why, from)
	if not failed and QUIET_REASONS[why or ""] then
		return
	end
	-- ONE rescue is a player who drove off the road -- ordinary play, and the highest-volume line this
	-- service has. A rescue that could not PLACE them still speaks, and so does the storm detector
	-- above, which is the shape that actually means something is wrong.
	local say = if failed then warn else Log.print
	say(string.format("[KartService] rescued %s (%s) from (%.0f, %.0f, %.0f) -> %s [%s]",
		player.Name, why or "unknown", from.X, from.Y, from.Z,
		if to then string.format("(%.0f, %.0f, %.0f)", to.X, to.Y, to.Z) else "no placement", how))
end

local function respawnNearestTrack(player: Player, fallbackPos: Vector3?, why: string?, speed: number?)
	-- TRAINING HAS NO RACING LINE, so "nearest road node" is meaningless there -- the nearest one is
	-- always some race map's, which is how a training kart ended up on the Underwater map's Node59.
	-- Their own area is the answer, and if that cannot be done they belong in the lobby rather than
	-- wherever the fallbacks below happen to land.
	if player:GetAttribute(Zones.TRAINING_ATTR) == true then
		-- Both halves matter: pcall's first value only says it did not throw, and respawnInPlace returns
		-- false when it found nowhere to put them. Lazy Import -- TrainingService requires this module.
		local ok, placed = pcall(function()
			return Import("TrainingService").respawnInPlace(player)
		end)
		if ok and placed then
			rescueLog(player, why, fallbackPos or Vector3.zero, nil, "rebuilt in the training area")
			return
		end
		warn(string.format("[KartService] %s could not be recovered inside training (%s); returning them to the lobby",
			player.Name, why or "unknown"))
		pcall(function()
			Import("TrainingService").leaveTraining(player)
		end)
		return
	end
	local grounded = lastRoadCFrame[player]
	-- The MAP's start, never the world origin, when we have nothing better: callers reach here with no
	-- position at all for a racer whose kart is parked and whose rider is drawn, and the origin is
	-- ~100k studs from every arena -- so "nearest road node to (0,0,0)" answered with whichever map
	-- happens to sit closest to nothing.
	local searchPos = if grounded then grounded.Position else (fallbackPos or KartPlacement.matchStart(player))
	-- The last node they were GROUNDED on wins over any proximity search: see noteRoadNode. Only if
	-- they have no anchor yet (nothing driven since they spawned) does the nearest-node search run.
	local anchorNode = anchorNodeFor(player)
	if anchorNode then
		local anchorCF = nodeCFrame(anchorNode)
		if respawnAt(player, anchorCF, speed) then
			rescueLog(player, why, searchPos or Vector3.zero, anchorCF.Position, "last road node they drove")
			return
		end
	end
	local node = if searchPos then nearestTrackNode(player, searchPos) else nil
	if node and respawnAt(player, node, speed) then
		rescueLog(player, why, searchPos or Vector3.zero, node.Position, "nearest road node")
		return
	end
	if respawnOnRoad(player, speed) then
		rescueLog(player, why, searchPos or Vector3.zero, if grounded then grounded.Position else nil, "last grounded pose")
		return
	end
	-- The kart's own spawn point (its grid slot) before a full respawn: respawnKart resolves a LOBBY
	-- pad, and a match place has none, so mid-race it lands the player at world origin — under the map,
	-- which just falls again. Losing track position beats an unrecoverable fall loop.
	local inst = karts[player]
	local origin = inst and inst.poseOrigin
	if typeof(origin) == "Vector3" and origin.Y > rescueYFor(inst) then
		if respawnAt(player, CFrame.new(origin) * CFrame.fromOrientation(0, inst.state.yaw or 0, 0), speed) then
			rescueLog(player, why, searchPos or Vector3.zero, origin, "their own spawn point")
			return
		end
	end
	rescueLog(player, why, searchPos or Vector3.zero, nil, "full respawn -- every placement above failed", true)
	lifecycle.respawnKart(player)
end

-- Put a kart back on the track. Same recovery the fall watchdog and the drown sequence use, so it
-- inherits the anchor-to-last-grounded rule above: a player can never gain track position from it.
--
-- `why` is the CALLER's, and naming it is not optional dressing: two callers mean opposite things by
-- this function -- LapTracker's off-track guard (docs/anticheat.md), which fires 1000+ studs off the
-- course, and the tutorial's stall watchdog, which fires on someone wedged against a wall beside it.
-- Baked in as "off-track guard" for both, the log read as the guard hauling people 8 studs across a
-- road it had no quarrel with, and the guard's own (already fixed) false-positive bug looked live again.
function KartService:RecoverToTrack(player: Player, why: string?): boolean
	local inst = karts[player]
	if not inst then return false end
	respawnNearestTrack(player, inst.state and inst.state.position, why or "off-track guard")
	return true
end

-- The racing line and this player's anchor index on it; read at wreck time, before the fling moves it.
function KartService:RoadAnchor(player: Player): (RoadPath.Path?, number?)
	local chain = if anchorNodeFor(player) then roadChain(player) else nil
	if not chain then
		return nil, nil
	end
	return chain.path, lastRoadNodeIdx[player]
end

-- `target` is the on-road wreck point (KartHealthService); without one, the RecoverToTrack anchor rule.
function KartService:RespawnAfterWreck(player: Player, speed: number, target: CFrame?): boolean
	local inst = karts[player]
	if not inst then return false end
	local from = inst.state and inst.state.position
	if target and target.Position.Y > rescueYFor(inst) and not inKillVolume(inst, target.Position)
		and respawnAt(player, target, speed) then
		rescueLog(player, "wrecked", from or target.Position, target.Position, "where they wrecked")
		return true
	end
	respawnNearestTrack(player, from, "wrecked", speed)
	return true
end

-- Last grounded pose for a player (persists across kart destroy), or nil.
function KartService:GetLastRoadCFrame(player: Player): CFrame?
	return lastRoadCFrame[player]
end

-- Seconds still owed before this player may be repositioned again, 0 if they are clear.
function KartService:RecoveryCooldownRemaining(player: Player): number
	local last = lastRecoveryAt[player]
	if not last then
		return 0
	end
	return math.max(0, Config.UNSTUCK_COOLDOWN_SECONDS - (os.clock() - last))
end

function KartService:StampRecovery(player: Player)
	lastRecoveryAt[player] = os.clock()
end

--- Forget where this player was last recovered from. Both of these describe a place in ONE context and
--- mean nothing in the next: a lobby pose is not a rescue point for a race, and a training arena's is
--- ~1900 studs from the lobby and ~100k from any grid. Held only per player until now, they survived
--- every transition -- see the workaround comment in Match.promoteGunner, which orders spawnFloors ahead
--- of GetLastRoadCFrame precisely because this one lies. Called from the zone chokepoint
--- (PlayerReset.onZoneChanged), which fires on exactly the transitions that invalidate them.
function KartService:ForgetRecovery(player: Player)
	lastRoadCFrame[player] = nil
	lastRoadNode[player] = nil
	lastRoadNodeIdx[player] = nil
	offRoadSince[player] = nil
	lastRecoveryAt[player] = nil
end

function KartService:SetFallRescueY(y: number?)
	customFallRescueY = y
end

function KartService:SetFallRescueYForLayer(layer: string, y: number?)
	if typeof(layer) == "string" and layer ~= "" then
		fallRescueYByLayer[layer] = y
	end
end

-- Register/clear this match layer's RoadNodes so a fallen kart on it respawns against its own arena's
-- track (see roadNodesByLayer). Match passes the map instance's GameLogic; pass nil GameLogic on teardown.
function KartService:SetRoadNodesForLayer(layer: string, gameLogic: Instance?)
	if typeof(layer) ~= "string" or layer == "" then return end
	local previous = roadNodesByLayer[layer]
	if previous then
		chainCache[previous] = nil
	end
	local nodes = gameLogic and gameLogic:FindFirstChild("RoadNodes")
	if nodes then
		roadNodesByLayer[layer] = nodes
	else
		roadNodesByLayer[layer] = nil
	end
end

-- The RoadNodes folder registered for a match layer, for anything reading that arena's racing line.
function KartService:RoadNodesForLayer(layer: string): Instance?
	return roadNodesByLayer[layer]
end

-- Register/clear this match layer's KillVolumes, alongside its RoadNodes. Same arena-clone scoping:
-- the volumes are read off THIS layer's map instance, so they carry its slot offset.
function KartService:SetKillVolumesForLayer(layer: string, gameLogic: Instance?)
	if typeof(layer) ~= "string" or layer == "" then return end
	killVolumesByLayer[layer] = if gameLogic then readKillVolumes(gameLogic) else nil
end

-- The lobby/legacy single-map path, which has no layer.
function KartService:SetKillVolumes(gameLogic: Instance?)
	globalKillVolumes = readKillVolumes(gameLogic)
end

function KartService:Init()
	CollisionGroups.setup()
	-- KartTemplates may be absent in a lobby/hub-only place. Wait briefly (the full game
	-- place creates it at boot), then move on without karts rather than yielding forever.
	templatesFolder = ReplicatedStorage:WaitForChild("KartTemplates", 5) :: Folder?
	if not templatesFolder then
		warn("[KartService] no KartTemplates found — karts disabled for this place")
	end
	kartsFolder = workspace:FindFirstChild("Karts") :: Folder
	if not kartsFolder then
		kartsFolder = Instance.new("Folder")
		kartsFolder.Name = "Karts"
		kartsFolder.Parent = workspace
	end

	-- Ensure the free-roam Lobby scene (+ its VFX/SFX/Props folders) exists at boot so it replicates
	-- before any effect spawns — clients route VFX into it as a fallback (MatchScene.localVfxParent).
	MatchScene.scene("")

	lifecycle = Lifecycle.new({
		karts = karts,
		counters = counters,
		kartsFolder = kartsFolder,
		templatesFolder = templatesFolder,
		collisionOctree = collisionOctree,
		kartGroup = G.Kart,
		CollisionGroups = CollisionGroups,
		DriverMount = DriverMount,
		DataService = DataService,
		autoSpawnOnCharacter = Config.AUTO_SPAWN_ON_CHARACTER,
	})

	classifyWorkspaceCollisionParts()
	workspace.DescendantAdded:Connect(function(descendant)
		if descendant:IsA("BasePart") then
			classifyWorkspacePart(descendant)
		end
	end)
end

function KartService:Start()
	-- Feed shared ability targeting (Karts.getPos/getCFrame) from the authoritative sim state, since
	-- the server no longer moves the physical Body. Yaw-only CFrame matches how the Body was written.
	-- Client-side the provider stays nil (Karts falls back to the live rendered Body).
	Karts.setPositionProvider(function(model: Model): (Vector3?, CFrame?, number?)
		local inst = KartRegistry.instByModel(model)
		if not inst or not inst.state then return nil, nil, nil end
		local s = inst.state
		return s.position, CFrame.new(s.position) * CFrame.fromOrientation(0, s.yaw, 0), s.velocity
	end)

	-- Lag compensation for ability targeting: resolve a cast against the world as of the instant the
	-- caster aimed, reconstructed from the pose history KartRegistry records. nil for a kart with no
	-- history yet, which leaves that read on the live position.
	Karts.setRewindProvider(function(model: Model, t: number): (Vector3?, CFrame?)
		local pos, yaw = KartRegistry.poseAt(model, t)
		if not pos then return nil, nil end
		return pos, CFrame.new(pos) * CFrame.fromOrientation(0, yaw or 0, 0)
	end)

	-- One packed KartPoseBatch per match layer at the rebroadcast rate (Kart_PoseHz, default 30 -- must
	-- stay >= the 20Hz upload rate or airborne arcs alias/snap). Inbound + BotDriver enqueue into it.
	PoseBatcher.start()

	-- Published so the knob is visible (and flippable) in the Studio explorer without a deploy. Off
	-- disables the pose guard and the seat watchdog together; see docs/anticheat.md.
	if workspace:GetAttribute("Kart_AntiCheat") == nil then
		workspace:SetAttribute("Kart_AntiCheat", true)
	end

	Network.attach({
		karts = karts,
		COIN_RATE = Config.COIN_RATE,
		UNSTUCK_RATE = Config.UNSTUCK_RATE,
		EQUIP_RATE = Config.EQUIP_RATE,
		UNSTUCK_COOLDOWN_SECONDS = Config.UNSTUCK_COOLDOWN_SECONDS,
		DEBUG_COIN_REMOTE_ENABLED = DEBUG_COIN_REMOTE_ENABLED,
		DataService = DataService,
		Unstuck = Unstuck,
		CollisionGroups = CollisionGroups,
		applyCoinDelta = applyCoinDelta,
		isDriverMounted = isDriverMounted,
		recoveryRemaining = function(player: Player)
			return KartService:RecoveryCooldownRemaining(player)
		end,
		stampRecovery = function(player: Player)
			KartService:StampRecovery(player)
		end,
		destroyKart = destroyKart,
		rebuildServerCastFilters = lifecycle.rebuildServerCastFilters,
		setEquippedKart = lifecycle.setEquippedKart,
	})

	-- Backfill the free base roster into a profile's OwnedKarts and repair a stale
	-- EquippedKart (e.g. an old "Default"-only save, or an id whose config was
	-- removed). Idempotent; safe to run on every load.
	local function ensureBaseKarts(player: Player)
		if not DataService:GetProfile(player) then return end
		local owned = DataService:Get(player, "OwnedKarts")
		if type(owned) ~= "table" then owned = {} end
		-- One-time reset: the old build granted every kart free. Strip a legacy profile back to the base
		-- set ONCE (marked by KartOwnershipResetV1) so only Kart5 is owned; purchases after this persist.
		if DataService:Get(player, "KartOwnershipResetV1") ~= true then
			DataService:Set(player, "OwnedKarts", table.clone(BASE_KARTS))
			DataService:Set(player, "EquippedKart", "Kart5")
			DataService:Set(player, "KartOwnershipResetV1", true)
			return
		end
		local changed = false
		for _, id in BASE_KARTS do
			if not table.find(owned, id) then
				table.insert(owned, id)
				changed = true
			end
		end
		if changed then
			DataService:Set(player, "OwnedKarts", owned)
		end
		local equipped = DataService:Get(player, "EquippedKart")
		if type(equipped) ~= "string" or not KartConfigs.exists(equipped) or not table.find(owned, equipped) then
			DataService:Set(player, "EquippedKart", "Kart5")
		end
	end
	DataService.ProfileLoaded:Connect(ensureBaseKarts)
	for _, player in Players:GetPlayers() do
		ensureBaseKarts(player)
	end

	local function bindPlayer(player: Player)
		-- Their avatar, built and published once so the grid does not pay for it (Kart_LocalRiders; a
		-- no-op while the flag is off).
		PlayerRider.warm(player)
		PlayerRider.watch(player) -- hands a stowed body back on any route out of a match
		PlayerConns.track(player, player.CharacterAdded:Connect(function(character)
			onCharacterAdded(player, character)
		end))
		if player.Character then
			task.defer(onCharacterAdded, player, player.Character)
		end
	end
	Players.PlayerAdded:Connect(bindPlayer)
	for _, player in Players:GetPlayers() do
		bindPlayer(player)
	end

	Players.PlayerRemoving:Connect(function(player)
		-- Despawn the leaver's kart NOW instead of letting it (and its Effect_* attributes / welded
		-- ability props) sit in the scene until match teardown. Idempotent — teardown's DespawnAll
		-- just finds nothing left.
		-- BEFORE the despawn: destroyKart hands a stowed body back, and LoadCharacter THROWS for a player
		-- already on their way out ("player not in world") -- taking the rest of this handler, and every
		-- per-player table below, with it. release() drops the stow record, so the restore no-ops.
		PlayerRider.release(player)
		KartService:DespawnFor(player)
		lastRoadCFrame[player] = nil
		lastRoadNode[player] = nil
		lastRoadNodeIdx[player] = nil
		offRoadSince[player] = nil
		lastRecoveryAt[player] = nil
		drowning[player] = nil
		rescueTimes[player] = nil
		rescueStormed[player] = nil
	end)

	-- Road-pose sampler: records each kart's grounded pose so the fall watchdog
	-- and death-respawn can put the player back on the track. Reads cached state,
	-- no raycasts.
	task.spawn(function()
		while true do
			task.wait(ROAD_SAMPLE_INTERVAL)
			for player, inst in karts do
				-- Don't sample while drowning: a kart sinking in water grounds on the seabed under
				-- the (non-colliding) surface, and recording that pose would respawn them underwater.
				if drowning[player] then continue end
				local st = inst.state
				-- Grounded INSIDE a kill volume is grounded off the road, and recording it would
				-- anchor the recovery there -- handing back the track position that driving through
				-- the no-drive area bought. Hold the last on-road sample instead.
				if st and st.onGround and st.position and not inKillVolume(inst, st.position) then
					lastRoadCFrame[player] = CFrame.new(st.position) * CFrame.fromOrientation(0, st.yaw or 0, 0)
					noteRoadNode(player, st.position)
				end
			end
		end
	end)

	if Config.ADMIN_COMMANDS_ENABLED then
		local AdminCommands = require(script.Parent.AdminCommands)
		AdminCommands.attach({ KartService = KartService, DataService = DataService })
	end

	-- Fall-out-of-world watchdog. Anchored karts aren't auto-destroyed by
	-- FallenPartsDestroyHeight, so we detect it: read state.position.Y (cached by
	-- Inbound) and recover. Trigger at (destroy height + margin), NOT at the
	-- height itself, so we catch the fall while the welded driver character is
	-- still alive and can be re-mounted. If it's already gone, tear down the void
	-- kart and LoadCharacter. Either way the void kart dies.
	local FALL_CHECK_INTERVAL = 0.25
	task.spawn(function()
		while true do
			task.wait(FALL_CHECK_INTERVAL)
			-- Collect first: recovery mutates `karts`, which would corrupt a live walk.
			local fallen: { [Player]: string } = {}
			for player, inst in karts do
				if drowning[player] then continue end
				if inst.respawnGuardUntil and os.clock() < inst.respawnGuardUntil then continue end
				local pos = inst.state and inst.state.position
				if pos then
					-- Which of the two it was, carried through to the rescue warning: "below the fall
					-- plane at Y=168" is the line that would have named the training bug on day one.
					if pos.Y < rescueYFor(inst) then
						fallen[player] = string.format("below the fall plane (y %.0f < %.0f)", pos.Y, rescueYFor(inst))
					elseif inKillVolume(inst, pos) then
						fallen[player] = "inside a kill volume"
					end
				end
			end
			for player, why in fallen do
				local character = player.Character
				local hum: Humanoid? = if character then character:FindFirstChildOfClass("Humanoid") else nil
				-- "No character" stopped meaning "died in the void" the day Kart_LocalRiders shipped: a
				-- racer whose rider is DRAWN never has one, all race long. Without this every fall and
				-- every kill volume took the death branch below -- kart destroyed, LoadCharacter, race
				-- over -- where a welded driver would simply have been put back on the track.
				local fallenInst = karts[player]
				local drawn = fallenInst ~= nil and PlayerRider.isDrawn(fallenInst.kartModel)
				if drawn or (character and hum and hum.Health > 0) then
					-- Alive: drop back on the track at the nearest road node (else last on-road
					-- pose, else a full respawn).
					local inst = karts[player]
					local pos = inst and inst.state and inst.state.position
					respawnNearestTrack(player, pos, why)
				else
					-- Character already void-destroyed: drop the orphaned kart, then reload.
					lifecycle.destroyKart(player)
					-- Reloading while still flagged InTraining respawns a body the lobby refuses to
					-- place and training never rebuilds a kart for -- stranded wearing the training
					-- HUD until they find Leave. End training first so the reload lands as an
					-- ordinary lobby arrival. Lazy Import: TrainingService requires KartService.
					if player:GetAttribute(Zones.TRAINING_ATTR) == true then
						pcall(function()
							Import("TrainingService").leaveTraining(player)
						end)
					end
					if player.Parent == Players then
						player:LoadCharacter()
					end
				end
			end
		end
	end)

	-- Driver seat watchdog. The mount is a Weld plus WalkSpeed/JumpPower = 0 -- all of which is
	-- client-side state for your own character, so a modified client can delete it and walk off while
	-- its kart keeps driving. Nothing else re-checks it: isDriverMounted was only ever consulted by
	-- the unstuck remote. Re-mount on the first miss (that also covers an engine hiccup or a mount
	-- that raced a respawn); a driver still unseated after SEAT_STRIKES consecutive checks is having
	-- the weld actively removed, so drop the kart and reload them into a fresh one on the track via
	-- the CharacterAdded path the match already runs for mid-race deaths. See docs/anticheat.md.
	local SEAT_CHECK_INTERVAL = 0.5
	local SEAT_STRIKES = 40
	local seatStrikes: { [Player]: number } = {}
	task.spawn(function()
		while true do
			task.wait(SEAT_CHECK_INTERVAL)
			if workspace:GetAttribute("Kart_AntiCheat") == false then continue end
			local reset: { Player } = {}
			for player, inst in karts do
				if drowning[player] then continue end
				if inst.respawnGuardUntil and os.clock() < inst.respawnGuardUntil then continue end
				-- A DRAWN rider (Kart_LocalRiders) has no seat weld to find, so every poll here would
				-- strike and the strikes would reset a player who is sitting perfectly well.
				if PlayerRider.isDrawn(inst.kartModel) then
					seatStrikes[player] = nil
					continue
				end
				local character = player.Character
				local hum: Humanoid? = if character then character:FindFirstChildOfClass("Humanoid") else nil
				-- A dead or absent character is the death path's business, not ours.
				if not character or not hum or hum.Health <= 0 then
					seatStrikes[player] = nil
					continue
				end
				if isDriverMounted(player, inst) then
					seatStrikes[player] = nil
					continue
				end
				local strikes = (seatStrikes[player] or 0) + 1
				seatStrikes[player] = strikes
				if strikes < SEAT_STRIKES then
					if inst.seatPart then
						DriverMount.mount(inst.seatPart, character)
					end
				else
					table.insert(reset, player)
				end
			end
			-- Collected first: destroyKart mutates `karts`, which would corrupt a live walk.
			for _, player in reset do
				seatStrikes[player] = nil
				warn(string.format("[KartService] %s left the seat repeatedly; reloading into a fresh kart", player.Name))
				Import("Honeypot").flag(player, "kart-seat-escape")
				lifecycle.destroyKart(player)
				if player.Parent == Players then
					player:LoadCharacter()
				end
			end
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		seatStrikes[player] = nil
	end)

	-- Water hazard. A kart that overlaps a part tagged WATER_TAG plunges through it (Water is
	-- non-collidable with the kart group, so the sim never reads the surface as ground) and is
	-- dropped back on the track after DROWN_FALL_SECONDS. Setting Drowning freezes the driver's
	-- camera for the fall (KartCamera reads it); the respawn clears it. Cheap when no map has
	-- water: GetTagged is empty and the loop bails before touching any kart.
	local WATER_TAG = "Water"
	local WATER_CHECK_INTERVAL = 0.1
	local DROWN_FALL_SECONDS = 0.5

	local function beginDrown(player: Player)
		if drowning[player] then return end
		local inst = karts[player]
		if not inst or not inst.kartModel then return end
		drowning[player] = true
		inst.kartModel:SetAttribute("Drowning", true)
		local dropPos = inst.state and inst.state.position or inst.kartModel:GetPivot().Position
		task.delay(DROWN_FALL_SECONDS, function()
			drowning[player] = nil
			local live = karts[player]
			if not live then return end
			if live.kartModel then live.kartModel:SetAttribute("Drowning", nil) end
			respawnNearestTrack(player, dropPos, "drowned")
		end)
	end

	task.spawn(function()
		-- Include-filtered to the tagged water parts, refreshed each pass; group filtering stays off
		-- so the overlap still sees water despite it being non-collidable with the kart group.
		local waterOverlap = OverlapParams.new()
		waterOverlap.FilterType = Enum.RaycastFilterType.Include
		while true do
			task.wait(WATER_CHECK_INTERVAL)
			local waterParts = CollectionService:GetTagged(WATER_TAG)
			if #waterParts == 0 then continue end
			waterOverlap.FilterDescendantsInstances = waterParts
			for player, inst in karts do
				if drowning[player] then continue end
				if inst.respawnGuardUntil and os.clock() < inst.respawnGuardUntil then continue end
				-- Overlap a virtual box at the live sim position (the welded probe rides the Body,
				-- which the server no longer moves). Probe size = the water-hitbox volume.
				local pos = inst.state and inst.state.position
				local probe = inst.overlapProbe
				if pos and probe and #workspace:GetPartBoundsInBox(CFrame.new(pos), probe.Size, waterOverlap) > 0 then
					beginDrown(player)
				end
			end
		end
	end)
end

return KartService
