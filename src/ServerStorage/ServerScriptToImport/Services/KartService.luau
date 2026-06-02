--!strict
--@title: KartService
--@author: wharkk
--@date: 05/09/26
--[[@description:
	Server-side kart spawner, registry, and anticheat watchdog. No
	physics simulation runs server-side; the driver client owns the
	body via NetworkOwner and runs Tick.run locally each fixedStep.
	Server enforces one rule via a Heartbeat watchdog: horizontal
	velocity above (BaseTopSpeed * (1 + MaxCoins *
	CoinTopSpeedBonusPerCoin)) * SPEED_CAP_TOLERANCE strips ownership,
	clamps velocity, restores ownership after OWNERSHIP_RESTORE_DELAY.

	Registry: spawnedKarts keyed by Model, playerKarts keyed by Player.
	Each kart Model lives under workspace.Karts and has a Body BasePart
	plus a Seat. Spawned via SpawnFor(player, kartName, floorCFrame?)
	which clones a template from ReplicatedStorage.Assets.KartModels,
	pivots it to the resolved CFrame, sets Body invariants
	(Anchored=false, CanCollide=false, Massless=true), hands NetworkOwner
	to the driver, and seats the player.

	Body invariants in detail:
	  Anchored=false      Required for NetworkOwner-driven CFrame
	                      replication.
	  CanCollide=false    v3 owns collision via Wallcast/Integrator.
	                      Engine collision off.
	  Massless=true       Engine gravity off. v3's verticalVel handling
	                      is the only Y-axis authority.
	The driver client zeros AssemblyLinearVelocity each tick to absorb
	any residual engine motion between owner CFrame writes.

	FallZone respawn: 0.5s sampling loop records body.CFrame for any
	kart with body:GetAttribute("Grounded") == true, into a 5s history
	buffer. On a body part touching a FallZone-tagged part, PivotTo a
	sample 5s old (or spawnCFrame if the buffer is empty), zero
	velocities. 2s cooldown between respawns.

	Coin delta remote: client sends 1 or -1, server clamps to
	[0, MaxCoins], writes to body's Coins attribute. Driver client
	mirrors that attribute into state.coins for top-speed bonus.

	Auto-spawn: CharacterAdded triggers DespawnFor(player) followed
	by SpawnFor(player, DEFAULT_KART_NAME). Phase 2B's RoundService
	is expected to call DespawnFor + SpawnFor at race start with the
	right kartName and floorCFrame.

	Per-kart Stats: cloned from frozen KartStats baseline, optional
	Configuration NumberValue overrides for whitelisted keys, then
	KartHalfWidth/Height/Length set from model:GetExtentsSize() / 2.
	Server and client (KartController) both call StatsOverrides so
	their per-kart Stats agree.

	Remotes:
		KartCoinDelta (client -> server, signed integer, +/- 1)
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Shared
local Kart = Shared.Kart
local KartStats = require(Kart.KartStats)
local StatsOverrides = require(Kart.StatsOverrides)
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)

local COIN_RATE = 5
local ACTION_COOLDOWN = 0.75

local SPEED_CAP_TOLERANCE = 1.5
local VIOLATION_COOLDOWN = 1
local OWNERSHIP_RESTORE_DELAY = 1.5
local OWNERSHIP_PROPAGATION_DELAY = 0.2

local FALL_ZONE_TAG = "FallZone"
local RESPAWN_SAMPLE_INTERVAL = 0.5
local RESPAWN_LOOK_BACK = 5
local RESPAWN_HISTORY_KEEP = 10
local RESPAWN_COOLDOWN = 2

local DEFAULT_JUMP_POWER = 50

type PositionSample = { time: number, cframe: CFrame }

type KartEntry = {
	model: Model,
	body: BasePart,
	seat: Seat,
	stats: KartStats.Stats,
	owner: Player,
	spawnCFrame: CFrame,
	positionHistory: { PositionSample },
	lastRespawnAt: number,
	fallZoneConnections: { RBXScriptConnection },
	watchdogLastViolation: number,
	watchdogRestoreAt: number?,
	watchdogViolationCount: number,
	lockedByRound: boolean,
}

local KartService = {}

local templatesFolder: Folder
local kartsFolder: Folder
local spawnedKarts: { [Model]: KartEntry } = {}
local playerKarts: { [Player]: Model } = {}
local lastActionAt: { [Player]: number } = {}

local function onCooldown(player: Player): boolean
	return os.clock() - (lastActionAt[player] or 0) < ACTION_COOLDOWN
end

local function markAction(player: Player)
	lastActionAt[player] = os.clock()
end

local function clampHorizontalVelocity(body: BasePart, cap: number)
	local v = body.AssemblyLinearVelocity
	local horizontal = Vector3.new(v.X, 0, v.Z)
	if horizontal.Magnitude > 0.01 then
		local clamped = horizontal.Unit * cap
		body.AssemblyLinearVelocity = Vector3.new(clamped.X, v.Y, clamped.Z)
	end
end

local function topSpeedCap(stats: KartStats.Stats): number
	return stats.BaseTopSpeed
		* (1 + stats.MaxCoins * stats.CoinTopSpeedBonusPerCoin)
		* SPEED_CAP_TOLERANCE
end

local function spawnCFrameFromCharacter(character: Model, kartHeight: number): CFrame?
	local primary = character.PrimaryPart
	if not primary then return nil end
	local hrpCF = primary.CFrame
	local _, charSize = character:GetBoundingBox()
	local floorY = hrpCF.Y - charSize.Y / 2
	local kartY = floorY + kartHeight / 2
	return CFrame.new(hrpCF.X, kartY, hrpCF.Z) * (hrpCF - hrpCF.Position)
end

local function findHistoricalSample(history: { PositionSample }, targetTime: number): PositionSample?
	for i = #history, 1, -1 do
		if history[i].time <= targetTime then
			return history[i]
		end
	end
	return history[1]
end

local function triggerRespawn(model: Model)
	local entry = spawnedKarts[model]
	if not entry or not entry.body.Parent then return end

	local now = os.clock()
	if (now - entry.lastRespawnAt) <= RESPAWN_COOLDOWN then return end
	entry.lastRespawnAt = now

	local target = findHistoricalSample(entry.positionHistory, now - RESPAWN_LOOK_BACK)
	local targetCFrame = (target and target.cframe) or entry.spawnCFrame

	entry.model:PivotTo(targetCFrame)
	entry.body.AssemblyLinearVelocity = Vector3.zero
	entry.body.AssemblyAngularVelocity = Vector3.zero
end

local function startSamplingLoop()
	task.spawn(function()
		while true do
			task.wait(RESPAWN_SAMPLE_INTERVAL)
			local now = os.clock()
			for _, entry in spawnedKarts do
				if not entry.body.Parent then continue end
				if entry.body:GetAttribute("Grounded") ~= true then continue end
				table.insert(entry.positionHistory, { time = now, cframe = entry.body.CFrame })
				while #entry.positionHistory > 0
					and entry.positionHistory[1].time < now - RESPAWN_HISTORY_KEEP
				do
					table.remove(entry.positionHistory, 1)
				end
			end
		end
	end)
end

local function startWatchdog()
	RunService.Heartbeat:Connect(function()
		local now = os.clock()
		for _, entry in spawnedKarts do
			if not entry.body.Parent then continue end
			-- Defense against PlayerRemoving racing the iteration:
			-- skip entries whose owner is no longer in the Players service.
			if not entry.owner.Parent then continue end
			-- RoundService-managed lock: server holds NetworkOwner; watchdog stays out.
			if entry.lockedByRound then continue end

			local v = entry.body.AssemblyLinearVelocity
			local observed = Vector3.new(v.X, 0, v.Z).Magnitude
			local cap = topSpeedCap(entry.stats)

			if observed > cap and (now - entry.watchdogLastViolation) >= VIOLATION_COOLDOWN then
				entry.watchdogLastViolation = now
				entry.watchdogViolationCount += 1
				entry.body:SetNetworkOwner(nil)
				clampHorizontalVelocity(entry.body, entry.stats.BaseTopSpeed)
				entry.watchdogRestoreAt = now + OWNERSHIP_RESTORE_DELAY
				warn(string.format(
					"[KartService] speed cap violation: player=%s observed=%.1f cap=%.1f count=%d",
					entry.owner.Name, observed, cap, entry.watchdogViolationCount))
			end

			if entry.watchdogRestoreAt and now >= entry.watchdogRestoreAt then
				entry.watchdogRestoreAt = nil
				entry.body:SetNetworkOwner(entry.owner)
			end
		end
	end)
end

local function applyCoinDelta(entry: KartEntry, delta: number)
	local current = entry.body:GetAttribute("Coins")
	if typeof(current) ~= "number" then current = 0 end
	local newCoins = math.clamp(current + delta, 0, entry.stats.MaxCoins)
	entry.body:SetAttribute("Coins", newCoins)
end

local function configureBodyForOwner(body: BasePart, owner: Player)
	body.Anchored = false
	body.CanCollide = false
	body.Massless = true
	body.AssemblyLinearVelocity = Vector3.zero
	body.AssemblyAngularVelocity = Vector3.zero
	body:SetNetworkOwner(owner)
end

function KartService:Spawn(kartName: string, spawnCFrame: CFrame, owner: Player): Model?
	local template = templatesFolder:FindFirstChild(kartName)
	if not template or not template:IsA("Model") then
		warn(string.format("[KartService] no kart template named '%s'", kartName))
		return nil
	end

	local model = template:Clone()
	local body = model:FindFirstChild("Body")
	if not body or not body:IsA("BasePart") then
		warn(string.format("[KartService] kart '%s' missing Body BasePart", kartName))
		model:Destroy()
		return nil
	end
	local seat = model:FindFirstChildOfClass("Seat")
	if not seat then
		warn(string.format("[KartService] kart '%s' missing Seat", kartName))
		model:Destroy()
		return nil
	end

	model.PrimaryPart = body :: BasePart
	model:PivotTo(spawnCFrame)
	body:SetAttribute("Coins", 0)

	-- Parent before configureBodyForOwner: SetNetworkOwner requires the part
	-- to be a descendant of Workspace, so the kart must land in the kartsFolder
	-- before ownership is handed to the driver.
	model.Parent = kartsFolder

	configureBodyForOwner(body :: BasePart, owner)

	local stats = StatsOverrides.parse(model)
	stats = StatsOverrides.withSizeOverrides(stats, model)

	local entry: KartEntry = {
		model = model,
		body = body :: BasePart,
		seat = seat :: Seat,
		stats = stats,
		owner = owner,
		spawnCFrame = spawnCFrame,
		positionHistory = {},
		lastRespawnAt = 0,
		fallZoneConnections = {},
		watchdogLastViolation = 0,
		watchdogRestoreAt = nil,
		watchdogViolationCount = 0,
		lockedByRound = false,
	}

	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") and part.CanCollide then
			local conn = part.Touched:Connect(function(other)
				if CollectionService:HasTag(other, FALL_ZONE_TAG) then
					triggerRespawn(model)
				end
			end)
			table.insert(entry.fallZoneConnections, conn)
		end
	end

	spawnedKarts[model] = entry
	return model
end

function KartService:SpawnFor(player: Player, kartName: string, floorCFrame: CFrame?): Model?
	KartService:DespawnFor(player)

	local template = templatesFolder:FindFirstChild(kartName)
	if not template or not template:IsA("Model") then
		warn(string.format("[KartService] no kart template named '%s'", kartName))
		return nil
	end
	local kartHeight = template:GetExtentsSize().Y

	local resolvedCFrame: CFrame
	if floorCFrame then
		resolvedCFrame = floorCFrame + Vector3.new(0, kartHeight / 2, 0)
	else
		local derived = player.Character and spawnCFrameFromCharacter(player.Character, kartHeight)
		resolvedCFrame = derived or CFrame.new(0, 10, 0)
	end

	local model = KartService:Spawn(kartName, resolvedCFrame, player)
	if not model then return nil end

	playerKarts[player] = model

	local humanoid = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
	if humanoid and humanoid:IsA("Humanoid") then
		humanoid.JumpPower = 0
		local entry = spawnedKarts[model]
		if entry then
			entry.seat:Sit(humanoid)
		end
	end

	return model
end

function KartService:Despawn(model: Model)
	local entry = spawnedKarts[model]
	if not entry then return end

	for _, conn in entry.fallZoneConnections do
		conn:Disconnect()
	end
	spawnedKarts[model] = nil
	model:Destroy()
end

function KartService:DespawnFor(player: Player)
	local model = playerKarts[player]
	if not model then return end
	playerKarts[player] = nil

	local humanoid = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
	if humanoid and humanoid:IsA("Humanoid") then
		humanoid.JumpPower = DEFAULT_JUMP_POWER
	end

	KartService:Despawn(model)
end

function KartService:DespawnAll()
	for model in spawnedKarts do
		KartService:Despawn(model)
	end
	table.clear(playerKarts)
end

function KartService:GetStats(model: Model): KartStats.Stats?
	local entry = spawnedKarts[model]
	return entry and entry.stats
end

function KartService:GetOwner(model: Model): Player?
	local entry = spawnedKarts[model]
	return entry and entry.owner
end

function KartService:SetLockedForRound(model: Model, locked: boolean)
	local entry = spawnedKarts[model]
	if not entry then return end

	if locked then
		entry.lockedByRound = true
		entry.body:SetNetworkOwner(nil)
		entry.body.AssemblyLinearVelocity = Vector3.zero
		entry.body.AssemblyAngularVelocity = Vector3.zero
		Network:FireClient("KartDriveEnable", entry.owner, false)
	else
		entry.lockedByRound = false
		entry.body:SetNetworkOwner(entry.owner)
		-- Wait for ownership to reach the client before telling it to drive.
		-- Otherwise the client starts simulating while server is still authoritative
		-- and the kart rubber-bands at race start.
		task.delay(OWNERSHIP_PROPAGATION_DELAY, function()
			local current = spawnedKarts[model]
			if not current or current.lockedByRound then return end
			Network:FireClient("KartDriveEnable", current.owner, true)
		end)
	end
end

function KartService:Init()
	Network.getRemoteEvent("KartCoinDelta")
	Network.getRemoteEvent("KartDriveEnable")
	Network.getRemoteEvent("SpawnKart")
	Network.getRemoteEvent("DespawnKart")

	templatesFolder = ReplicatedStorage.Assets.KartModels :: Folder

	local existing = workspace:FindFirstChild("Karts")
	if existing and existing:IsA("Folder") then
		kartsFolder = existing
	else
		local f = Instance.new("Folder")
		f.Name = "Karts"
		f.Parent = workspace
		kartsFolder = f
	end
end

function KartService:Start()
	local coinLimit = RateLimit.New(COIN_RATE)

	Network.OnServerEvent("KartCoinDelta"):Connect(function(player, delta)
		if not coinLimit:CheckRate(player) then return end
		if typeof(delta) ~= "number" then return end
		if delta ~= 1 and delta ~= -1 then return end
		local model = playerKarts[player]
		if not model then return end
		local entry = spawnedKarts[model]
		if not entry then return end
		applyCoinDelta(entry, delta)
	end)

	Network.OnServerEvent("SpawnKart"):Connect(function(player, kartName)
		if typeof(kartName) ~= "string" then return end
		if not templatesFolder:FindFirstChild(kartName) then return end
		if onCooldown(player) then return end
		markAction(player)
		KartService:SpawnFor(player, kartName)
	end)

	Network.OnServerEvent("DespawnKart"):Connect(function(player)
		if onCooldown(player) then return end
		markAction(player)
		KartService:DespawnFor(player)
	end)

	Players.PlayerRemoving:Connect(function(player)
		lastActionAt[player] = nil
		KartService:DespawnFor(player)
	end)

	startWatchdog()
	startSamplingLoop()
end

return KartService
