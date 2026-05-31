--!strict
--@title: KartService
--@author: wharkk
--@date: 05/23/26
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

local G = CollisionGroups.Groups

local DEBUG_COIN_REMOTE_ENABLED = RunService:IsStudio()

local KartService = {}

local karts: { [Player]: any } = {}
local counters = { nextCollisionId = 1 }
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
					-- Character still alive: respawnKart re-mounts it onto the
					-- new seat, rescuing it from the fall before the void claims it.
					lifecycle.respawnKart(player)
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
