--!strict
--@title: KartService
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Server-side kart spawning + lifecycle. Movement is replicated via Roblox
	network ownership: on driver mount we hand Body ownership to the player
	and the engine carries CFrame updates to every other client at native
	rate. No server simulation loop, no custom snapshot protocol.

	The server still owns:
	  * Spawn/despawn lifecycle (character-added flow, free-spawn pool).
	  * Authoritative coin counter (KartCoinDelta remote, debug-only by
	    default).
	  * Unstuck: server temporarily takes ownership, raycasts a safe spot,
	    pivots the body, hands ownership back to the driver.

	No KartInput remote — driver simulates locally under its own ownership.
	No KartSnapshotBatch — engine replication replaces it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Shared
local ModuleUtils = require(Shared.Utilities.ModuleUtils)

local DataService = require(script.Parent.Parent.DataService)

local Config = require(script.Parent.Config)

local CollisionGroups = require(script.Parent.Physics.Groups)
local DriverMount = require(script.Parent.Lifecycle.DriverMount)
local Lifecycle = require(script.Parent.Lifecycle.Spawn)
local Unstuck = require(script.Parent.Lifecycle.Unstuck)
local Network = require(script.Parent.Net.Inbound)
local Wallcast = require(Shared.Kart.Wall.Wallcast)

local G = CollisionGroups.Groups

local DEBUG_COIN_REMOTE_ENABLED = RunService:IsStudio()

local KartService = {}

local karts: { [Player]: any } = {}
local counters = { nextCollisionId = 1 }

-- Last known on-road pose per player, sampled while grounded. Survives kart
-- destroy (keyed by Player, not inst) so a death/fall mid-race can put the player
-- back on the track instead of at a lobby pad. Cleared on PlayerRemoving.
local lastRoadCFrame: { [Player]: CFrame } = {}
local ROAD_SAMPLE_INTERVAL = 0.4
local collisionOctree = ModuleUtils.Octree.new()
local kartsFolder: Folder
local templatesFolder: Folder
local spawnsFolder: Folder?

local function classifyWorkspacePart(part: BasePart)
	CollisionGroups.classifyTrackPart(part, {
		kartsFolder = kartsFolder,
		spawnsFolder = spawnsFolder,
		vfxFolder = workspace:FindFirstChild("VFX") :: Folder?,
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

-- Switch the active kart for a player. Validates ownership, persists the
-- selection (so it survives respawn/rejoin), and respawns the kart in
-- place. Returns (success, errorReason?) -- errorReason is one of
-- "unknown-kart" / "not-owned" / "no-profile" / "no-character" /
-- "spawn-failed". Callers: network event handler (KartEquipRequest), the
-- monetization award flow (after granting a paid kart), debug commands.
function KartService.SetEquippedKart(player: Player, kartId: string): (boolean, string?)
	if not lifecycle then return false, "not-ready" end
	return lifecycle.setEquippedKart(player, kartId)
end

-- Destroy and respawn the player's active kart with whatever kartId is
-- currently equipped (no equip change). Useful for "reset to spawn" UX or
-- recovering from an unrecoverable stuck state.
function KartService.RespawnKart(player: Player): boolean
	if not lifecycle then return false end
	return lifecycle.respawnKart(player)
end

-- ===========================================================================
-- Round-control API (consumed by RoundService)
--
-- RoundService drives the race loop and owns kart lifecycle during a round:
-- it spawns a kart per player on the map's start line, freezes them through
-- the countdown, releases them at GO, and tears them all down at race end.
-- These four methods are the surface it calls. They delegate to the same
-- lifecycle the rest of KartService uses, so spawned race karts are
-- indistinguishable from any other kart (FX, unstuck, fall-rescue all apply).
-- ===========================================================================

-- Spawn (or respawn) player's kart sitting on floorCFrame (top face of a map
-- spawn part). kartName is accepted for call-site clarity but the actual kart
-- is resolved from the player's equipped selection inside the lifecycle, which
-- is the same value RoundService passes. Returns the kart Model or nil.
function KartService:SpawnFor(player: Player, _kartName: string?, floorCFrame: CFrame?): Model?
	if not lifecycle then return nil end
	-- Tear down any existing kart first so a re-spawn can't orphan the old model
	-- (spawnKart overwrites karts[player] without destroying a prior entry).
	if karts[player] then
		lifecycle.destroyKart(player)
	end
	lifecycle.spawnKart(player, floorCFrame)
	local inst = karts[player]
	return inst and inst.kartModel or nil
end

-- Despawn the player's kart, if any.
function KartService:DespawnFor(player: Player)
	if not lifecycle then return end
	lifecycle.destroyKart(player)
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

-- Freeze/unfreeze a kart on the start line. locked=true drops the driver's
-- pose stream server-side and tells the client to zero its input; locked=false
-- releases it at GO. Looks up the instance by its Model (RoundService iterates
-- workspace.Karts and hands us Models).
function KartService:SetLockedForRound(model: Model, locked: boolean)
	for player, inst in karts do
		if inst.kartModel == model then
			inst.lockedByRound = locked
			Network.setDriveEnabled(player, not locked)
			return
		end
	end
end

-- Recover a kart to the player's last on-road pose (track middle-ish) rather than
-- a lobby pad: seed state at that pose, then let Unstuck find a clean ground slab
-- there (lifting out of any wall/penetration) and snap the kart down. Keeps the
-- same kart + mounted driver. Returns false if we have no road sample yet (caller
-- falls back to a normal respawn). Used by the fall watchdog (2B) and the
-- death-during-race flow (2C, via RoundService).
local function respawnOnRoad(player: Player): boolean
	local inst = karts[player]
	if not inst then return false end
	local target = lastRoadCFrame[player]
	if not target then return false end

	inst.state.position = target.Position
	local _, yaw = target:ToOrientation()
	inst.state.yaw = yaw
	lifecycle.rebuildServerCastFilters(inst)

	local pos, normal, groundInst = Unstuck.findSafePosition(inst, Wallcast)
	if pos then
		Unstuck.resetKartAt(inst, pos, normal, groundInst)
	else
		-- No clean slab under the last sample; place slightly above it and let the
		-- integrator settle. Better than dropping back to the start line.
		Unstuck.resetKartAt(inst, target.Position + Vector3.new(0, 3, 0), nil, nil)
	end

	-- Same post-reset sync the manual unstuck does (Net/Inbound): push the new pose
	-- through the Snap* attribute channel so spectators retarget, and bump
	-- UnstuckTick so the DRIVER's OwnKartView rebootstraps its predicted state —
	-- without this the client keeps its old prediction and rubber-bands back into
	-- the void it just fell into.
	inst.kartModel:SetAttribute("SnapPosition", inst.state.position)
	inst.kartModel:SetAttribute("SnapYaw", inst.state.yaw)
	inst.kartModel:SetAttribute("SnapVelocity", Vector3.zero)
	inst.kartModel:SetAttribute("SnapTimestamp", workspace:GetServerTimeNow())
	inst.kartModel:SetAttribute("UnstuckTick", (inst.kartModel:GetAttribute("UnstuckTick") or 0) + 1)
	return true
end

-- Public: recover the player's kart to its last on-road pose. Returns success.
function KartService:RespawnOnRoad(player: Player): boolean
	return respawnOnRoad(player)
end

-- Public: last grounded pose for a player (persists across kart destroy), or nil.
-- RoundService reads this to respawn a fresh kart on the track after a death.
function KartService:GetLastRoadCFrame(player: Player): CFrame?
	return lastRoadCFrame[player]
end

function KartService:Init()
	CollisionGroups.setup()
	templatesFolder = ReplicatedStorage:WaitForChild("KartTemplates") :: Folder
	kartsFolder = workspace:FindFirstChild("Karts") :: Folder
	if not kartsFolder then
		kartsFolder = Instance.new("Folder")
		kartsFolder.Name = "Karts"
		kartsFolder.Parent = workspace
	end

	spawnsFolder = workspace:FindFirstChild(Config.SPAWNS_FOLDER_NAME) :: Folder?
	if not spawnsFolder then
		warn(string.format("[KartService] No %s folder in Workspace, spawn fallback to origin", Config.SPAWNS_FOLDER_NAME))
	end

	lifecycle = Lifecycle.new({
		karts = karts,
		counters = counters,
		kartsFolder = kartsFolder,
		templatesFolder = templatesFolder,
		spawnsFolder = spawnsFolder,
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
		destroyKart = destroyKart,
		rebuildServerCastFilters = lifecycle.rebuildServerCastFilters,
		setEquippedKart = lifecycle.setEquippedKart,
	})

	local function bindPlayer(player: Player)
		player.CharacterAdded:Connect(function(character)
			onCharacterAdded(player, character)
		end)
		if player.Character then
			task.defer(onCharacterAdded, player, player.Character)
		end
	end
	Players.PlayerAdded:Connect(bindPlayer)
	for _, player in Players:GetPlayers() do
		bindPlayer(player)
	end

	Players.PlayerRemoving:Connect(function(player)
		lastRoadCFrame[player] = nil
	end)

	-- Road-pose sampler. Records each kart's pose while it is grounded so the fall
	-- watchdog and death-respawn can put the player back on the track instead of a
	-- lobby pad. Cheap: reads cached state set by the pose handler, no raycasts.
	task.spawn(function()
		while true do
			task.wait(ROAD_SAMPLE_INTERVAL)
			for player, inst in karts do
				local st = inst.state
				if st and st.onGround and st.position then
					lastRoadCFrame[player] = CFrame.new(st.position) * CFrame.fromOrientation(0, st.yaw or 0, 0)
				end
			end
		end
	end)

	if Config.ADMIN_COMMANDS_ENABLED then
		local AdminCommands = require(script.Parent.AdminCommands)
		AdminCommands.attach({ KartService = KartService, DataService = DataService })
	end

	-- Fall-out-of-world watchdog. Karts are anchored on Body, so they don't
	-- get auto-destroyed by Workspace.FallenPartsDestroyHeight the way an
	-- unanchored character would — we have to detect it ourselves. The
	-- driver's client integrator keeps gravity ticking when off-ground, so
	-- the broadcast pose's Y drops past the floor; we read state.position.Y
	-- (which Inbound caches from each pose update) and recover the kart.
	--
	-- We trigger at (FallenPartsDestroyHeight + margin), NOT at the destroy
	-- height itself. At the destroy height the welded driver character is being
	-- deleted by the engine on the very same frame, so a respawn that needs
	-- player.Character loses the race: respawnKart early-returns, the kart is
	-- never torn down, and its orphaned anchored Body sits in the void where
	-- every spectator keeps rendering it ("other karts stuck down in the void").
	-- Catching the fall a check or two earlier lets us re-mount the still-alive
	-- character onto the fresh seat and yank it back up — no avatar reload.
	--
	-- Recovery is also made race-proof: if the character IS already gone, we
	-- still tear down the void kart and fall back to a full LoadCharacter (which
	-- respawns a fresh kart via onCharacterAdded). Either way the void kart dies.
	local FALL_CHECK_INTERVAL = 0.25
	task.spawn(function()
		while true do
			task.wait(FALL_CHECK_INTERVAL)
			local rescueY = workspace.FallenPartsDestroyHeight + Config.FALL_RESCUE_MARGIN_STUDS
			-- Collect first: recovery mutates `karts` (destroy + spawn), which
			-- would corrupt a live walk of the same table.
			local fallen: { Player } = {}
			for player, inst in karts do
				local pos = inst.state and inst.state.position
				if pos and pos.Y < rescueY then
					table.insert(fallen, player)
				end
			end
			for _, player in fallen do
				local character = player.Character
				local hum: Humanoid? = if character then character:FindFirstChildOfClass("Humanoid") else nil
				if character and hum and hum.Health > 0 then
					-- Character still alive: drop it back on the track at its last
					-- on-road pose (keeps the same kart + mounted driver). If we
					-- have no road sample yet (kart never grounded), fall back to a
					-- full respawn so the void still can't keep the kart.
					if not respawnOnRoad(player) then
						lifecycle.respawnKart(player)
					end
				else
					-- Character already void-destroyed (or never there): drop the
					-- orphaned kart so spectators stop seeing it, then reload.
					lifecycle.destroyKart(player)
					if player.Parent == Players then
						player:LoadCharacter()
					end
				end
			end
		end
	end)
end

return KartService
