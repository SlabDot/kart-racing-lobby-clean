--@title: KartService
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Server side authority for spawning and despawning karts. Produces a
	minimal clone of a kart template (chassis + wheels only) via
	ChassisBuilder.CreateMinimalClone, hands it to ChassisBuilder.Build
	to assemble the physics rig, and transfers network ownership to the
	driver so throttle and steer feel responsive on the client.

	Cosmetic meshes never exist on the server. Clients clone the full
	template locally and weld cosmetic meshes to the server's Body via
	local WeldConstraints (see KartVisualsController).

	Also wires the SpawnKart / DespawnKart remotes through the Network
	module, plays cartoonish cloud puffs on spawn and despawn, and
	enforces a per player cooldown so quick taps can't race the seat
	transition. The spawn puff is emitted inside SpawnFor itself, so
	every path that ends up spawning a kart (user click, race-start
	auto spawn) triggers the effect uniformly.

	SpawnFor accepts an optional floorCFrame argument so a caller
	(RoundService at race start) can place the kart on a specific
	floor - the top face of a SpawnX part for example. When omitted,
	the kart stacks onto the character's current standing surface,
	computed from the character's bounding box bottom. Either way the
	kart is lifted by half its own extents so its bottom meets the
	floor, which keeps placement correct regardless of kart model
	size.

	API:
		KartService:Spawn(statsKey, spawnCFrame, owner?): rig
		KartService:SpawnFor(player, statsKey, floorCFrame?): rig
		KartService:DespawnFor(player)
		KartService:Despawn(kartModel)
		KartService:DespawnAll()
		KartService:GetStats(kartModel): stats table or nil
		KartService:GetOwner(kartModel): Player or nil
]]

local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Shared
local KartSystem = Shared.KartSystem
local Config = ReplicatedStorage.Config

local ChassisBuilder = require(KartSystem.ChassisBuilder)
local KartPhysics = require(KartSystem.KartPhysics)
local KartStats = require(Config.KartStats)
local Defaults = require(Config.Defaults)
local Network = require(Shared.Network)

local ACTION_COOLDOWN = 0.75
local EFFECT_NAMES = { "CartoonishCloudBack", "CartoonishCloudBottom" }
local EFFECT_BURST = 20
local EFFECT_CLEANUP_DELAY = 2
local SPAWN_CLOUD_DELAY = 0.2
local RESPAWN_LOOK_BACK = 5
local FALL_ZONE_TAG = "FallZone"
local RESPAWN_SAMPLE_INTERVAL = 0.5
local RESPAWN_COOLDOWN = 2
local RESPAWN_HISTORY_KEEP = 10

local KartService = {}

local templatesFolder: Instance
local spawnedFolder: Instance
local effectsFolder: Instance
local spawnedKarts: { [Model]: { rig: any, physicsHandle: any, stats: any } } = {}
local playerKarts: { [Player]: Model } = {}
local lastActionAt: { [Player]: number } = {}

local DEFAULT_JUMP_POWER = 50

local function resolveStats(statsKey: string)
	local merged = {}
	for k, v in Defaults do
		merged[k] = v
	end

	local override = KartStats[statsKey]
	if override then
		for k, v in override do
			merged[k] = v
		end
	end

	merged.StatsKey = statsKey
	return merged
end

local function onCooldown(player: Player): boolean
	return os.clock() - (lastActionAt[player] or 0) < ACTION_COOLDOWN
end

local function markAction(player: Player)
	lastActionAt[player] = os.clock()
end

local function playCloudEffectsOn(target: BasePart?)
	if not target then
		return
	end

	for _, name in EFFECT_NAMES do
		local template = effectsFolder:FindFirstChild(name)
		if not template then
			continue
		end

		local effect = template:Clone() :: ParticleEmitter
		effect.Enabled = false
		effect.Parent = target
		effect:Emit(EFFECT_BURST)
		Debris:AddItem(effect, EFFECT_CLEANUP_DELAY)
	end
end

local function playCloudEffects(player: Player)
	local character = player.Character
	local hrp = character and character:FindFirstChild("HumanoidRootPart")
	playCloudEffectsOn(hrp :: BasePart?)
end

local function spawnCFrameFromCharacter(character: Model, kartHeight: number): CFrame?
	if not character.PrimaryPart then
		return nil
	end
	local hrpCF = character.PrimaryPart.CFrame
	local charCF, charSize = character:GetBoundingBox()
	local floorY = charCF.Y - charSize.Y / 2
	local kartY = floorY + kartHeight / 2
	return CFrame.new(hrpCF.X, kartY, hrpCF.Z) * (hrpCF - hrpCF.Position)
end

local function emitCloudAt(position: Vector3)
	local anchor = Instance.new("Part")
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.Transparency = 1
	anchor.Size = Vector3.new(1, 1, 1)
	anchor.Position = position
	anchor.Parent = workspace
	playCloudEffectsOn(anchor)
	Debris:AddItem(anchor, EFFECT_CLEANUP_DELAY + 1)
end

local function findHistoricalSample(history, targetTime)
	for i = #history, 1, -1 do
		if history[i].time <= targetTime then
			return history[i]
		end
	end
	return history[1]
end

local function triggerRespawn(kartModel: Model)
	local entry = spawnedKarts[kartModel]
	if not entry then
		return
	end

	local body = entry.rig and entry.rig.Body
	if not body or not body.Parent then
		return
	end

	local now = os.clock()
	if (now - entry.lastRespawnAt) <= RESPAWN_COOLDOWN then
		return
	end

	local target = findHistoricalSample(entry.positionHistory, now - RESPAWN_LOOK_BACK)
	local targetCFrame = target and target.cframe or entry.spawnCFrame
	if not targetCFrame then
		return
	end

	entry.lastRespawnAt = now

	local lastValid = entry.positionHistory[#entry.positionHistory]
	if lastValid then
		emitCloudAt(lastValid.cframe.Position)
	end

	entry.rig.Model:PivotTo(targetCFrame)
	body.AssemblyLinearVelocity = Vector3.zero
	body.AssemblyAngularVelocity = Vector3.zero

	task.delay(0.05, function()
		if body.Parent then
			playCloudEffectsOn(body)
		end
	end)
end

local function startSamplingLoop()
	task.spawn(function()
		while true do
			task.wait(RESPAWN_SAMPLE_INTERVAL)
			local now = os.clock()
			for _, entry in spawnedKarts do
				local body = entry.rig and entry.rig.Body
				if not body or not body.Parent then
					continue
				end
				if body:GetAttribute("Grounded") == true then
					table.insert(entry.positionHistory, { time = now, cframe = body.CFrame })
					while #entry.positionHistory > 0 and entry.positionHistory[1].time < now - RESPAWN_HISTORY_KEEP do
						table.remove(entry.positionHistory, 1)
					end
				end
			end
		end
	end)
end

function KartService:Init()
	templatesFolder = ReplicatedStorage.Assets.KartModels
	effectsFolder = ReplicatedStorage.Assets.Effects
	spawnedFolder = workspace:WaitForChild("Karts")

	Network.getRemoteEvent("SpawnKart")
	Network.getRemoteEvent("DespawnKart")
end

function KartService:Start()
	Network.OnServerEvent("SpawnKart"):Connect(function(player, statsKey)
		if typeof(statsKey) ~= "string" or not KartStats[statsKey] then
			return
		end

		if onCooldown(player) then
			return
		end

		markAction(player)

		KartService:SpawnFor(player, statsKey)
	end)

	Network.OnServerEvent("DespawnKart"):Connect(function(player)
		if onCooldown(player) then
			return
		end

		markAction(player)
		playCloudEffects(player)

		KartService:DespawnFor(player)
	end)

	Players.PlayerRemoving:Connect(function(player)
		lastActionAt[player] = nil
		KartService:DespawnFor(player)
	end)

	startSamplingLoop()
end

function KartService:Spawn(statsKey: string, spawnCFrame: CFrame, owner: Player?): any
	local stats = resolveStats(statsKey)
	local modelName = stats.Model or statsKey
	local template = templatesFolder:FindFirstChild(modelName)
	if not template then
		warn(`[{script.Name}]: no kart model named '{modelName}' in {templatesFolder:GetFullName()}`)
		return
	end

	local minimal = ChassisBuilder.CreateMinimalClone(template)
	if not minimal then
		return
	end

	minimal:SetAttribute("StatsKey", statsKey)

	local rig = ChassisBuilder.Build(minimal, stats, spawnCFrame)
	if not rig then
		minimal:Destroy()
		return
	end

	minimal.Parent = spawnedFolder

	local physicsHandle = KartPhysics.AttachServer(rig, stats)

	if owner then
		rig.Body:SetNetworkOwner(owner)
	end

	local fallZoneConnections = {}
	for _, part in minimal:GetDescendants() do
		if part:IsA("BasePart") and part.CanCollide then
			table.insert(fallZoneConnections, part.Touched:Connect(function(otherPart)
				if CollectionService:HasTag(otherPart, FALL_ZONE_TAG) then
					triggerRespawn(minimal)
				end
			end))
		end
	end

	spawnedKarts[minimal] = {
		rig = rig,
		physicsHandle = physicsHandle,
		stats = stats,
		owner = owner,
		spawnCFrame = spawnCFrame,
		positionHistory = {},
		lastRespawnAt = 0,
		lastSampleAt = 0,
		fallZoneConnections = fallZoneConnections,
	}
	return rig
end

function KartService:SpawnFor(player: Player, statsKey: string, floorCFrame: CFrame?): any
	KartService:DespawnFor(player)

	local stats = resolveStats(statsKey)
	local modelName = stats.Model or statsKey
	local template = templatesFolder:FindFirstChild(modelName)
	if not template then
		warn(`[{script.Name}]: no kart model named '{modelName}' in {templatesFolder:GetFullName()}`)
		return nil
	end
	local kartHeight = template:GetExtentsSize().Y

	local spawnCFrame: CFrame
	if floorCFrame then
		spawnCFrame = floorCFrame + Vector3.new(0, kartHeight / 2, 0)
	else
		local derived = player.Character and spawnCFrameFromCharacter(player.Character, kartHeight)
		spawnCFrame = derived or CFrame.new(0, 10, 0)
	end

	local rig = KartService:Spawn(statsKey, spawnCFrame, player)
	if not rig then
		return nil
	end

	playerKarts[player] = rig.Model

	local humanoid = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.JumpPower = 0
		rig.Seat:Sit(humanoid)
	end

	Network:FireClient("KartDriveEnable", player, true)

	task.delay(SPAWN_CLOUD_DELAY, function()
		if rig.Body and rig.Body.Parent then
			playCloudEffectsOn(rig.Body)
		end
	end)

	return rig
end

function KartService:DespawnFor(player: Player)
	local kartModel = playerKarts[player]
	if not kartModel then
		return
	end

	playerKarts[player] = nil

	local humanoid = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.JumpPower = DEFAULT_JUMP_POWER
	end

	KartService:Despawn(kartModel)
end

function KartService:Despawn(kartModel: Model)
	local entry = spawnedKarts[kartModel]
	if not entry then
		return
	end

	if entry.fallZoneConnections then
		for _, conn in entry.fallZoneConnections do
			conn:Disconnect()
		end
	end

	entry.physicsHandle:Stop()

	spawnedKarts[kartModel] = nil
	kartModel:Destroy()
end

function KartService:DespawnAll()
	for kartModel in spawnedKarts do
		KartService:Despawn(kartModel)
	end
end

function KartService:GetStats(kartModel: Model): any
	local entry = spawnedKarts[kartModel]
	return entry and entry.stats
end

function KartService:GetOwner(kartModel: Model): Player?
	local entry = spawnedKarts[kartModel]
	return entry and entry.owner
end

return KartService
