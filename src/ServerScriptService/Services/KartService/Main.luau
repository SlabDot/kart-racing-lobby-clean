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

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Scripts
local ModuleUtils = require(Shared.Utilities.ModuleUtils)
local MatchScene = require(Shared.MatchScene)

local DataService = require(script.Parent.Parent.DataService)

local Config = require(script.Parent.Config)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)

-- Karts every player owns for free. Only Kart5 is free now; every other kart is bought
-- in the Kart showcase shop. Backfilled on profile load so a save that never had Kart5
-- still gets it. "Default" is the spawn backup. NOTE: this only ADDS — a profile that
-- already owns extra karts (e.g. from the old all-free grant) keeps them until reset.
local BASE_KARTS = { "Kart5", "Default" }

local CollisionGroups = require(script.Parent.Physics.Groups)
local DriverMount = require(script.Parent.Lifecycle.DriverMount)
local Lifecycle = require(script.Parent.Lifecycle.Spawn)
local Unstuck = require(script.Parent.Lifecycle.Unstuck)
local Network = require(script.Parent.Net.Inbound)
local Wallcast = require(Shared.Kart.Sim.Wall.Wallcast)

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
local templatesFolder: Folder?
local spawnsFolder: Folder?

local function classifyWorkspacePart(part: BasePart)
	CollisionGroups.classifyTrackPart(part, {
		sceneRoot = workspace:FindFirstChild(MatchScene.MATCHES_ROOT),
		spawnsFolder = spawnsFolder,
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
	-- Tear down any existing kart first; spawnKart overwrites karts[player]
	-- without destroying a prior entry, which would orphan the old model.
	if karts[player] then
		lifecycle.destroyKart(player)
	end
	lifecycle.spawnKart(player, floorCFrame)
	local inst = karts[player]
	return inst and inst.kartModel or nil
end

-- The player's live kart model, or nil if they have none spawned.
function KartService:GetKartModel(player: Player): Model?
	local inst = karts[player]
	return inst and inst.kartModel or nil
end

-- Despawn the player's kart, if any.
function KartService:DespawnFor(player: Player)
	if not lifecycle then return end
	lifecycle.destroyKart(player)
end

-- Spawn a server-driven bot kart: the real rig, no Player. BotDriver runs Tick.run for it and
-- writes the pose. Returns the kart instance (.kartModel/.rootPart/.overlapProbe/.state/.world/
-- .stats) or nil. attrs are set on the Model (OwnerUserId/KartId/MatchId/TeamId).
function KartService:SpawnBotKart(kartId: string, cframe: CFrame, attrs: { [string]: any }?): any
	if not lifecycle then return nil end
	return lifecycle.spawnBotKart(kartId, cframe, attrs)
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

-- Freeze/unfreeze a kart on the start line: locked=true drops the driver's
-- pose stream and zeroes client input; locked=false releases at GO. The replicated
-- "Parked" attr also makes peers' contact resolver ignore it, so a crowded grid
-- doesn't shove neighbours around during the countdown.
function KartService:SetLockedForRound(model: Model, locked: boolean)
	model:SetAttribute("Parked", locked or nil)
	for player, inst in karts do
		if inst.kartModel == model then
			inst.lockedByRound = locked
			Network.setDriveEnabled(player, not locked)
			return
		end
	end
end

-- Recover a kart to the player's last on-road pose (keeps same kart + driver):
-- seed state there, let Unstuck find a clean slab, snap down. Returns false if
-- there's no road sample yet (caller falls back to a normal respawn).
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
		-- No clean slab under the last sample; place just above it and let the
		-- integrator settle.
		Unstuck.resetKartAt(inst, target.Position + Vector3.new(0, 3, 0), nil, nil)
	end

	-- Same post-reset sync as manual unstuck: push the new pose via Snap* so
	-- spectators retarget, and bump UnstuckTick so the driver's OwnKartView
	-- rebootstraps (else it rubber-bands back into the void).
	inst.kartModel:SetAttribute("SnapPosition", inst.state.position)
	inst.kartModel:SetAttribute("SnapYaw", inst.state.yaw)
	inst.kartModel:SetAttribute("SnapVelocity", Vector3.zero)
	inst.kartModel:SetAttribute("SnapTimestamp", workspace:GetServerTimeNow())
	inst.kartModel:SetAttribute("UnstuckTick", (inst.kartModel:GetAttribute("UnstuckTick") or 0) + 1)
	return true
end

function KartService:RespawnOnRoad(player: Player): boolean
	return respawnOnRoad(player)
end

-- Last grounded pose for a player (persists across kart destroy), or nil.
function KartService:GetLastRoadCFrame(player: Player): CFrame?
	return lastRoadCFrame[player]
end

-- Map-relative fall-rescue plane. RoundService sets this from
-- MapService:GetFallRescueY() when a race map loads (and clears it on unload)
-- so a kart that drives off the track is rescued ~1 second into the fall
-- instead of plunging all the way to FallenPartsDestroyHeight.
local customFallRescueY: number? = nil
function KartService:SetFallRescueY(y: number?)
	customFallRescueY = y
end

-- Per-match-layer fall plane: concurrent instanced matches live on their own maps at different arena
-- slots, so each match's karts need that map's rescue Y (keyed by MatchId), falling back to the global
-- one. Match sets/clears this for its layer.
local fallRescueYByLayer: { [string]: number } = {}
function KartService:SetFallRescueYForLayer(layer: string, y: number?)
	if typeof(layer) == "string" and layer ~= "" then
		fallRescueYByLayer[layer] = y
	end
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

	spawnsFolder = workspace:FindFirstChild(Config.SPAWNS_FOLDER_NAME) :: Folder?
	-- Only a concern where karts actually race; the lobby/hub (no KartTemplates) doesn't use
	-- race spawn pads, and player spawning is LobbySpawnService's job, not this one's.
	if not spawnsFolder and templatesFolder then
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

	-- Road-pose sampler: records each kart's grounded pose so the fall watchdog
	-- and death-respawn can put the player back on the track. Reads cached state,
	-- no raycasts.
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
			local baseRescueY = workspace.FallenPartsDestroyHeight + Config.FALL_RESCUE_MARGIN_STUDS
			-- Collect first: recovery mutates `karts`, which would corrupt a live walk.
			local fallen: { Player } = {}
			for player, inst in karts do
				local pos = inst.state and inst.state.position
				if pos then
					-- Map-relative plane (set during races) catches the fall far earlier — per the kart's
					-- match layer first (instanced matches), else the global one.
					local layer = inst.kartModel and inst.kartModel:GetAttribute("MatchId")
					local mapY = (typeof(layer) == "string" and fallRescueYByLayer[layer]) or customFallRescueY
					local rescueY = baseRescueY
					if mapY and mapY > rescueY then
						rescueY = mapY
					end
					if pos.Y < rescueY then
						table.insert(fallen, player)
					end
				end
			end
			for _, player in fallen do
				local character = player.Character
				local hum: Humanoid? = if character then character:FindFirstChildOfClass("Humanoid") else nil
				if character and hum and hum.Health > 0 then
					-- Alive: drop back on the track at the last on-road pose; if no road
					-- sample yet, fall back to a full respawn.
					if not respawnOnRoad(player) then
						lifecycle.respawnKart(player)
					end
				else
					-- Character already void-destroyed: drop the orphaned kart, then reload.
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
