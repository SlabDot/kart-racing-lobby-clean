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
local CastParams = require(script.Parent.Physics.CastParams)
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
		UNSTUCK_COOLDOWN_SECONDS = Config.UNSTUCK_COOLDOWN_SECONDS,
		DEBUG_COIN_REMOTE_ENABLED = DEBUG_COIN_REMOTE_ENABLED,
		Unstuck = Unstuck,
		CollisionGroups = CollisionGroups,
		applyCoinDelta = applyCoinDelta,
		isDriverMounted = isDriverMounted,
		destroyKart = destroyKart,
		rebuildServerCastFilters = lifecycle.rebuildServerCastFilters,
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
end

-- Dummy karts are not supported in the network-ownership rebuild — they
-- needed a server-side simulation loop to drive their behavior, and that
-- loop no longer exists. Stubs left so KartDebug.luau loads without errors;
-- they warn and return nil/empty.
function KartService.SpawnDummy(_kartId: string, _cframe: CFrame, _behaviorFn: any): number?
	warn("[KartService] SpawnDummy is not supported in the network-ownership build")
	return nil
end

function KartService.DespawnDummy(_id: number): boolean
	return false
end

function KartService.ListDummies(): { number }
	return {}
end

-- CastParams kept reachable for external callers (e.g. unstuck after
-- ownership swap may want refreshed filters). Server filters are kept in
-- inst.world directly now; this is a no-op shim.
function KartService.RebuildCastParams(inst: any)
	if lifecycle and inst then lifecycle.rebuildServerCastFilters(inst) end
end

-- Reference CastParams so the require stays live for any future helper that
-- needs the shared filter-building helpers.
local _CastParams = CastParams

return KartService
