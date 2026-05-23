--!strict
--@title: KartService
--@author: wharkk
--@date: 05/13/26
--[[@description:
	Server-authoritative kart runner for N concurrent drivers. Each
	player owns one kart instance cloned from
	ReplicatedStorage.KartTemplates[kartId] on character spawn,
	parented under Workspace.Karts, destroyed on respawn or leave.

	Per-driver KartInstance carries: model, rootPart, seat, stats,
	state, world (per-driver Raycast/OverlapParams that filter only
	that driver's kart + character), input buffer keyed by
	clientTick, lastAppliedClientTick and lastInput. The simulation
	clock (serverTick, accumulator) is one per-server set, not
	per-kart.

	kartId source is the player's profile.EquippedKart via DataService.
	Unknown ids fall back to "Default" with a warning. The clone has
	its OwnerUserId and KartId attributes set explicitly after cloning;
	the template's baked attribute is treated as a default only.

	Spawn lifecycle hangs on CharacterAdded so first-spawn and respawn
	share one path: destroy any existing kart, ensure profile loaded,
	clone fresh template, mount the character via Seat:Sit.

	Wire format: one batched KartSnapshot event per dispatch tick
	carrying { ServerTick, Entries = { { OwnerUserId, Snap }, ... } }.

	Netcode: server runs at its own fixed pace and never adjusts to
	clients. Client tags each input with its clientTick. Server
	buffers inputs keyed by clientTick. On the first input we ever
	consume, lastAppliedClientTick is bootstrapped to (min buffered
	tick) - 1, so the first consumed input is the first one the
	client sent. Each fixedStep advances lastAppliedClientTick by
	one and consumes inputBuffer[lastAppliedClientTick + 1]. If the
	client's input for that tick hasn't arrived yet, the previously
	applied input is reused and the tick still advances so the server
	never stalls the authoritative simulation on a missing packet.

	Inputs at or below lastAppliedClientTick are rejected (would
	rewind the simulation). Inputs above lastAppliedClientTick +
	MAX_BUFFER_AHEAD are rejected (client clock skewed or malicious).
	Buffer cleanup runs once per snapshot dispatch, dropping entries
	more than PRUNE_KEEP_BEHIND ticks behind lastAppliedClientTick.

	Remotes:
		KartInput      (client -> server, per-tick input struct)
		KartSnapshot   (server -> all clients, batched, ~60 Hz)
		KartCoinDelta  (client -> server, signed integer, +/- 1)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local PhysicsService = game:GetService("PhysicsService")

local Shared = ReplicatedStorage.Shared
local Kart = Shared.Kart
local ModuleUtils = require(Shared.Utilities.ModuleUtils)
local Tick = require(Kart.Tick)
local Wallcast = require(Kart.Wallcast)
local KartConfigs = require(Kart.KartConfigs)
local Tuning = require(Kart.Tuning)
local Types = require(Kart.Types)
local RateLimit = require(Shared.RateLimit)
local ZapServer = require(game.ServerScriptService.ZapServer)

local DataService = require(script.Parent.DataService)

local INPUT_RATE = 90
local COIN_RATE = 5
local UNSTUCK_RATE = 2
local UNSTUCK_COOLDOWN_SECONDS = 8
local UNSTUCK_STUCK_SECONDS = 0.75
local UNSTUCK_LOW_SPEED = 2
local UNSTUCK_STEER_EPSILON = 0.1
local UNSTUCK_UPRIGHT_MIN_Y = 0.25
local UNSTUCK_LIFT = 4
local UNSTUCK_MAX_LIFT = 10
local UNSTUCK_LIFT_STEP = 2
local UNSTUCK_RAY_UP = 80
local UNSTUCK_RAY_DOWN = 220
local COLLISION_VFX_COOLDOWN = 0.2
local COLLISION_VFX_FALLBACK_LIFETIME = 5
local DUMMY_REPLICATE_EVERY_N_TICKS = 3
local DUMMY_REPLICATE_POS_EPSILON = 0.05
local DUMMY_REPLICATE_YAW_EPSILON = math.rad(0.5)
local MAX_ACCUMULATOR = 0.25
local MAX_BUFFER_AHEAD = 30
local PRUNE_KEEP_BEHIND = 10
local DEFAULT_KART_ID = "Default"
local PROFILE_WAIT_TIMEOUT = 10
local KART_BODY_TAG = "Kart"
local KART_PROBE_TAG = "KartProbe"
local SPAWNS_FOLDER_NAME = "KartSpawns"
local KART_GROUP = "Probes"
local KART_VISUAL_GROUP = "KartGhost"
local PLAYER_CHARACTER_GROUP = "PlayerCharacter"
local TRACK_GROUP = "Track"
local PICKUP_TRIGGER_GROUP = "PickupTrigger"

local DEBUG_COIN_REMOTE_ENABLED = RunService:IsStudio()
local DEBUG_KART_NET = Tuning.DEBUG_KART_NET == true
local DEBUG_KART_NET_INTERVAL = 2
local INACTIVE_TIMEOUT = Tuning.Inactivity.TimeoutSeconds
local INACTIVE_LOW_SPEED = Tuning.Inactivity.LowSpeed
local INACTIVE_INPUT_EPSILON = Tuning.Inactivity.InputEpsilon
type KartInstance = {
	player: Player?,
	kartId: string,
	kartModel: Model,
	rootPart: BasePart,
	seatPart: Seat?,
	overlapProbe: BasePart,
	octreeNode: any?,
	collisionId: number,
	stats: KartConfigs.Stats,
	state: Types.KartState,
	world: Types.World,
	spawnPart: BasePart?,

	inputBuffer: { [number]: Types.Input },
	lastAppliedClientTick: number?,
	lastInput: Types.Input?,
	lastInputPacketAt: number,
	lastMeaningfulInputAt: number,
	lastMovementAt: number,
	inactive: boolean,

	stallCount: number,
	stalledSinceLastSnap: boolean,
	unstuckCandidateSince: number?,
	lastUnstuckAt: number?,

	dummyId: number?,
	behaviorFn: ((state: Types.KartState, serverTick: number) -> Types.Input)?,
	lastReplicatedPosition: Vector3?,
	lastReplicatedYaw: number?,
	lastReplicatedTick: number,
}

local KartService = {}

local karts: { [Player]: KartInstance } = {}
local dummies: { [number]: KartInstance } = {}
local nextDummyId = 1
local nextCollisionId = 1
local collisionCooldowns: { [string]: number } = {}
local preTickInfoByProbe: { [BasePart]: Types.KartContactInfo } = {}
local preTickContactsByProbe: { [BasePart]: { BasePart } } = {}
local serverTick = 0
local accumulator = 0
local kartsFolder: Folder
local templatesFolder: Folder
local spawnsFolder: Folder?
local lastServerNetDebugAt = 0

local function debugKartNet(message: string)
	if DEBUG_KART_NET then
		print("[KartNet][Server] " .. message)
	end
end

local function debugKartNetThrottled(now: number, message: string)
	if not DEBUG_KART_NET then return end
	if now - lastServerNetDebugAt < DEBUG_KART_NET_INTERVAL then return end
	lastServerNetDebugAt = now
	debugKartNet(message)
end

local function neutralInput(tick: number): Types.Input
	return { tick = tick, steer = 0, throttle = false, brake = false, drift = false }
end

local function isMeaningfulInput(input: Types.Input?): boolean
	if input == nil then return false end
	return input.throttle or input.brake or input.drift or math.abs(input.steer) > INACTIVE_INPUT_EPSILON
end
local collisionOctree = ModuleUtils.Octree.new()
local characterCollisionConnections: { [Player]: RBXScriptConnection } = {}

local function ensureCollisionGroup(name: string)
	if not PhysicsService:IsCollisionGroupRegistered(name) then
		PhysicsService:RegisterCollisionGroup(name)
	end
end

local function setCollidable(groupA: string, groupB: string, collidable: boolean)
	PhysicsService:CollisionGroupSetCollidable(groupA, groupB, collidable)
end

local function setupCollisionGroups()
	ensureCollisionGroup(KART_VISUAL_GROUP)
	ensureCollisionGroup(KART_GROUP)
	ensureCollisionGroup(PLAYER_CHARACTER_GROUP)
	ensureCollisionGroup(TRACK_GROUP)
	ensureCollisionGroup(PICKUP_TRIGGER_GROUP)
	ensureCollisionGroup("Ramps")

	setCollidable(KART_VISUAL_GROUP, KART_VISUAL_GROUP, false)
	setCollidable(KART_VISUAL_GROUP, PLAYER_CHARACTER_GROUP, false)
	setCollidable(KART_VISUAL_GROUP, KART_GROUP, false)
	setCollidable(KART_VISUAL_GROUP, TRACK_GROUP, false)
	setCollidable(KART_VISUAL_GROUP, "Default", false)

	setCollidable(PLAYER_CHARACTER_GROUP, KART_GROUP, false)
	setCollidable(PLAYER_CHARACTER_GROUP, TRACK_GROUP, true)
	setCollidable(PLAYER_CHARACTER_GROUP, "Default", true)

	setCollidable(KART_GROUP, KART_GROUP, true)
	setCollidable(KART_GROUP, TRACK_GROUP, true)
	setCollidable(KART_GROUP, "Default", true)
	setCollidable(KART_GROUP, "Ramps", true)

	setCollidable(PICKUP_TRIGGER_GROUP, KART_VISUAL_GROUP, false)
	setCollidable(PICKUP_TRIGGER_GROUP, PLAYER_CHARACTER_GROUP, false)
end

local function setPartCollisionGroup(part: BasePart, groupName: string)
	part.CollisionGroup = groupName
end

local function prepareKartVisualPart(part: BasePart)
	setPartCollisionGroup(part, KART_VISUAL_GROUP)
	part.CanCollide = false
	part.CanTouch = false
	part.CanQuery = false
	part.Massless = true
end

local function prepareKartModelCollision(kartModel: Model, body: BasePart)
	for _, descendant in kartModel:GetDescendants() do
		if descendant:IsA("BasePart") then
			prepareKartVisualPart(descendant)
		end
	end
	body.Anchored = true
	body.Massless = false
end

local function applyCharacterCollisionGroup(character: Model)
	for _, descendant in character:GetDescendants() do
		if descendant:IsA("BasePart") then
			setPartCollisionGroup(descendant, PLAYER_CHARACTER_GROUP)
			descendant.CanCollide = false
		end
	end
end

local function bindCharacterCollision(player: Player, character: Model)
	local existing = characterCollisionConnections[player]
	if existing then
		existing:Disconnect()
		characterCollisionConnections[player] = nil
	end
	applyCharacterCollisionGroup(character)
	characterCollisionConnections[player] = character.DescendantAdded:Connect(function(descendant)
		if descendant:IsA("BasePart") then
			setPartCollisionGroup(descendant, PLAYER_CHARACTER_GROUP)
			descendant.CanCollide = false
		end
	end)
end

local function classifyWorkspacePart(part: BasePart)
	if part:IsDescendantOf(kartsFolder) then return end
	if spawnsFolder and part:IsDescendantOf(spawnsFolder) then return end
	local vfx = workspace:FindFirstChild("VFX")
	if vfx and part:IsDescendantOf(vfx) then return end
	if part.Name == "_overlapProbe" then return end
	if CollectionService:HasTag(part, "Ramp") then
		setPartCollisionGroup(part, "Ramps")
	elseif part.Anchored and part.CanCollide then
		setPartCollisionGroup(part, TRACK_GROUP)
	end
end

local function classifyWorkspaceCollisionParts()
	for _, descendant in workspace:GetDescendants() do
		if descendant:IsA("BasePart") then
			classifyWorkspacePart(descendant)
		end
	end
end

local function collisionQueryPosition(position: Vector3): Vector3
	return Vector3.new(position.X, 0, position.Z)
end

local function collisionPairKey(a: number, b: number): string
	if a < b then
		return tostring(a) .. "_" .. tostring(b)
	end
	return tostring(b) .. "_" .. tostring(a)
end

local function clearCollisionCooldowns(collisionId: number)
	local id = tostring(collisionId)
	for key in collisionCooldowns do
		local split = string.find(key, "_", 1, true)
		if split then
			if string.sub(key, 1, split - 1) == id or string.sub(key, split + 1) == id then
				collisionCooldowns[key] = nil
			end
		end
	end
end

local function emitAll(parent: Instance)
	for _, particleEmitter: ParticleEmitter in parent:QueryDescendants("ParticleEmitter") do
		local emitCount = particleEmitter:GetAttribute("EmitCount")
		if typeof(emitCount) ~= "number" or emitCount <= 0 then
			emitCount = 1
		end
		particleEmitter:Emit(emitCount)
	end
end

local function getVFXFolder(): Folder
	local existing = workspace:FindFirstChild("VFX")
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = "VFX"
	folder.Parent = workspace
	return folder
end

local function getCollisionTemplate(): Instance?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local vfx = assets and assets:FindFirstChild("VFX")
	return vfx and vfx:FindFirstChild("Collision") or nil
end

local function getKartRoot(inst: KartInstance?): BasePart?
	if not inst then return nil end
	local root = inst.rootPart
	if root and root.Parent then
		return root
	end
	return nil
end

local function getCollisionVFXCFrame(position: Vector3, kartA: KartInstance?, kartB: KartInstance?, normal: Vector3?): CFrame?
	if typeof(position) ~= "Vector3" then
		return nil
	end
	if typeof(normal) == "Vector3" and normal.Magnitude > 0.001 then
		return CFrame.lookAt(position, position + normal.Unit)
	end
	local rootA = getKartRoot(kartA)
	local rootB = getKartRoot(kartB)
	if rootA and rootB then
		local direction = rootB.Position - rootA.Position
		if direction.Magnitude > 0.001 then
			return CFrame.lookAt(position, position + direction.Unit)
		end
	end
	return CFrame.new(position)
end

local function spawnCollisionVFX(position: Vector3, kartA: KartInstance?, kartB: KartInstance?, normal: Vector3?)
	local template = getCollisionTemplate()
	if not template then
		warn("[KartService] Missing collision VFX asset")
		return
	end
	local cframe = getCollisionVFXCFrame(position, kartA, kartB, normal)
	if not cframe then return end
	local clone = template:Clone()
	if clone:IsA("BasePart") then
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanTouch = false
		clone.CanQuery = false
		clone.CFrame = cframe
	elseif clone:IsA("Model") then
		clone:PivotTo(cframe)
	else
		clone:Destroy()
		return
	end
	clone.Parent = getVFXFolder()
	task.delay(0.05, function()
		emitAll(clone)
	end)
	Debris:AddItem(clone, 3)
end

local function trySpawnCollisionVFXForContact(inst: KartInstance, otherProbe: BasePart, now: number)
	if not inst.rootPart.Parent or not inst.overlapProbe.Parent or not otherProbe.Parent then return end
	local otherInfo = preTickInfoByProbe[otherProbe]
	if not otherInfo then return end
	local otherInst = otherProbe:FindFirstAncestorOfClass("Model")
	if not otherInst or not otherInst.Parent then return end
	local otherKart: KartInstance? = nil
	for _, candidate in karts do
		if candidate.overlapProbe == otherProbe then
			otherKart = candidate
			break
		end
	end
	if otherKart == nil then
		for _, candidate in dummies do
			if candidate.overlapProbe == otherProbe then
				otherKart = candidate
				break
			end
		end
	end
	if otherKart == nil then return end
	local key = collisionPairKey(inst.collisionId, otherKart.collisionId)
	local last = collisionCooldowns[key]
	if last ~= nil and now - last < COLLISION_VFX_COOLDOWN then return end
	collisionCooldowns[key] = now
	local direction = otherInfo.position - inst.state.position
	local normal = if direction.Magnitude > 0.001 then direction else nil
	spawnCollisionVFX((inst.state.position + otherInfo.position) * 0.5, inst, otherKart, normal)
end

local function spawnCollisionVFXForKart(inst: KartInstance)
	if not inst.state.collidedThisTick then return end
	local contacts = inst.world.preTickContacts
	if not contacts then return end
	local now = os.clock()
	for _, otherProbe in contacts do
		trySpawnCollisionVFXForContact(inst, otherProbe, now)
	end
end

local function rebuildCastParams(inst: KartInstance)
	local ignore: { Instance } = { inst.kartModel }
	if inst.player and inst.player.Character then
		table.insert(ignore, inst.player.Character)
	end
	-- Exclude every other kart's tagged Body. Mirrors the client's
	-- buildIgnoreList in OwnKartView: without this, server's wall and
	-- ground raycasts can hit another kart's Body when the client's
	-- cannot, producing dead-stops that the client never predicted.
	-- Kart-vs-kart bumps are handled separately via the integrator's
	-- kartBumpedThisTick path, not via wall raycast.
	for _, tagged in CollectionService:GetTagged(KART_BODY_TAG) do
		if tagged ~= inst.rootPart then
			-- Ignore the whole kart MODEL so non-Body parts (wheels, fenders, decorative meshes) don't leak into overlap queries and trigger wallStuck on side hits.
			local model = tagged:FindFirstAncestorOfClass("Model")
			if model then
				table.insert(ignore, model)
			else
				table.insert(ignore, tagged)
			end
		end
	end

	local rcp = RaycastParams.new()
	rcp.FilterType = Enum.RaycastFilterType.Exclude
	rcp.FilterDescendantsInstances = ignore
	rcp.IgnoreWater = false
	inst.world.rcParams = rcp

	local olp = OverlapParams.new()
	olp.FilterType = Enum.RaycastFilterType.Exclude
	olp.FilterDescendantsInstances = ignore
	-- Probes see Ramps so Integrator.isWallPart can distinguish rideable
	-- top surfaces from side/back faces instead of globally ignoring ramps.
	olp.CollisionGroup = KART_GROUP
	inst.world.overlapParams = olp
end

local function unmountDriver(inst: KartInstance)
	if not inst.player then return end
	local character = inst.player.Character
	if not character then return end
	local hrp = character:FindFirstChild("HumanoidRootPart") :: BasePart?
	if hrp then
		local weld = hrp:FindFirstChild("KartWeld")
		if weld then weld:Destroy() end
	end
	local hum = character:FindFirstChildOfClass("Humanoid")
	if hum then
		hum.PlatformStand = false
		hum.Sit = false
	end
end

local function mountDriver(inst: KartInstance)
	if not inst.player then return end
	if not inst.seatPart then
		warn(string.format("[KartService] No Seat under kart for %s, cannot mount driver", inst.player.Name))
		return
	end
	local character = inst.player.Character
	if not character then return end
	local hum = character:FindFirstChildOfClass("Humanoid")
	local hrp = character:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hum or not hrp then return end

	unmountDriver(inst)

	hum.PlatformStand = true
	hum.Sit = true
	hum.JumpPower = 0

	hrp.CFrame = inst.seatPart.CFrame + Vector3.new(0, 1.5, 0)

	local weld = Instance.new("WeldConstraint")
	weld.Name = "KartWeld"
	weld.Part0 = hrp
	weld.Part1 = inst.seatPart
	weld.Parent = hrp

	rebuildCastParams(inst)
end

local function applyCoinDelta(inst: KartInstance, delta: number)
	local newCoins = math.clamp(inst.state.coins + delta, 0, inst.stats.MaxCoins)
	inst.state.coins = newCoins
	inst.kartModel:SetAttribute("Coins", newCoins)
end

local function sendUnstuckResult(player: Player, success: boolean, reason: string, cooldownRemaining: number?)
	ZapServer.KartUnstuckResult.Fire(player, {
		Success = success,
		Reason = reason,
		CooldownRemaining = math.max(0, cooldownRemaining or 0),
	})
end

local function inputIsTryingToMove(input: Types.Input?): boolean
	if input == nil then return false end
	return input.throttle or input.brake or math.abs(input.steer) > UNSTUCK_STEER_EPSILON
end

local function isDriverMounted(player: Player, inst: KartInstance): boolean
	if inst.player ~= player then return false end
	if not inst.kartModel.Parent or not inst.rootPart.Parent then return false end
	local seat = inst.seatPart
	if not seat or not seat.Parent then return false end
	local character = player.Character
	if not character then return false end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then return false end
	local hrp = character:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hrp then return false end
	local weld = hrp:FindFirstChild("KartWeld")
	if not weld or not weld:IsA("WeldConstraint") then return false end
	return weld.Part0 == hrp and weld.Part1 == seat
end

local function updateUnstuckCandidate(inst: KartInstance, now: number)
	local flipped = inst.rootPart.CFrame.UpVector.Y < UNSTUCK_UPRIGHT_MIN_Y
	local lowSpeed = math.abs(inst.state.velocity) <= UNSTUCK_LOW_SPEED
	local trying = inputIsTryingToMove(inst.lastInput)
	local blockedByWall = inst.state.wallHitFlag or inst.state.collidedThisTick
	if flipped or (trying and lowSpeed and blockedByWall) then
		inst.unstuckCandidateSince = inst.unstuckCandidateSince or now
	else
		inst.unstuckCandidateSince = nil
	end
end

local function canUnstuckNow(inst: KartInstance, now: number): boolean
	if inst.rootPart.CFrame.UpVector.Y < UNSTUCK_UPRIGHT_MIN_Y then
		return true
	end
	local since = inst.unstuckCandidateSince
	return since ~= nil and now - since >= UNSTUCK_STUCK_SECONDS
end

local function findUnstuckPosition(inst: KartInstance): (Vector3?, Vector3?, Instance?, string?)
	local origin = inst.state.position + Vector3.new(0, UNSTUCK_RAY_UP, 0)
	local direction = Vector3.new(0, -(UNSTUCK_RAY_UP + UNSTUCK_RAY_DOWN), 0)
	local result = workspace:Raycast(origin, direction, inst.world.rcParams)
	if not result then
		return nil, nil, nil, "NoGround"
	end

	Wallcast.setCurrentKart(inst.rootPart, inst.overlapProbe)
	local oldPivot = inst.kartModel:GetPivot()
	local groundY = result.Position.Y
	for lift = UNSTUCK_LIFT, UNSTUCK_MAX_LIFT, UNSTUCK_LIFT_STEP do
		local position = Vector3.new(inst.state.position.X, groundY + inst.stats.RestingYOffset + lift, inst.state.position.Z)
		local overlaps = Wallcast.overlap(position, inst.state.yaw, inst.stats, inst.world.overlapParams, result.Instance)
		if #overlaps == 0 then
			return position, result.Normal, result.Instance, nil
		end
	end
	inst.kartModel:PivotTo(oldPivot)
	return nil, nil, nil, "UnsafePosition"
end

local function resetKartAt(inst: KartInstance, position: Vector3, groundNormal: Vector3?, groundInstance: Instance?)
	local state = inst.state
	state.position = position
	state.velDirAngle = state.yaw
	state.velocity = 0
	state.onGround = false
	state.drift = false
	state.lastBoostSurface = nil
	state.wallHitFlag = false
	state.pendingImpulse = Vector3.zero
	state.pendingSeparation = Vector3.zero
	state.collidedThisTick = false
	state.verticalVel = 0
	state.airHorizontalVel = nil
	state.justLeftGround = false
	state.lastGroundNormal = groundNormal or Vector3.yAxis
	state.groundYBias = 0
	state.bounceStunTicksRemaining = 0
	state.sustainTimer = 0
	state.sustainBonus = 0
	inst.unstuckCandidateSince = nil
	inst.stalledSinceLastSnap = false
	inst.kartModel:PivotTo(CFrame.new(state.position) * CFrame.fromOrientation(0, state.yaw, 0))
	inst.kartModel:SetAttribute("SnapPosition", state.position)
	if inst.octreeNode then
		inst.octreeNode:SetPosition(collisionQueryPosition(state.position))
	end
	state.surfaceName = if groundInstance then groundInstance.Name else nil
end

local function pruneInputBuffer(inst: KartInstance)
	local cutoff = (inst.lastAppliedClientTick or 0) - PRUNE_KEEP_BEHIND
	for t in inst.inputBuffer do
		if t < cutoff then
			inst.inputBuffer[t] = nil
		end
	end
end

local function dispatchSnapshot()
	if next(karts) == nil then return end
	local entries = {}
	for player, inst in karts do
		local appliedClientTick = inst.lastAppliedClientTick or 0
		local appliedSteer = if inst.lastInput then inst.lastInput.steer else 0

		-- Buffer depth in ticks: how far ahead the client has sent past
		-- what's been applied. 0 when the server has caught up to (or is
		-- holding on a stall at) the latest received tick. Higher values
		-- mean the client has slack inputs queued. Surfaced to clients via
		-- snap.clientLagOffset for the netcode HUD and DIVERGE log.
		local maxBufferedTick = appliedClientTick
		for t in inst.inputBuffer do
			if t > maxBufferedTick then maxBufferedTick = t end
		end
		local lagOffset = maxBufferedTick - appliedClientTick

		local snap = Tick.toSnapshot(
			inst.state,
			serverTick,
			appliedClientTick,
			inst.stalledSinceLastSnap,
			inst.stallCount,
			lagOffset,
			inst.kartId,
			appliedSteer
		)
		table.insert(entries, {
			OwnerUserId = player.UserId,
			Snap = {
				Tick = snap.tick,
				KartId = snap.kartId,
				Position = snap.position,
				Yaw = snap.yaw,
				VelDirAngle = snap.velDirAngle,
				Velocity = snap.velocity,
				Drift = snap.drift,
				BoostRemaining = snap.boostRemaining,
				Coins = snap.coins,
				SurfaceName = snap.surfaceName,
				OnGround = snap.onGround,
				VerticalVel = snap.verticalVel,
				AirHorizontalVel = snap.airHorizontalVel,
				Steer = snap.steer,
				LastGroundNormal = snap.lastGroundNormal,
				AppliedClientTick = snap.appliedClientTick,
				Stalled = snap.stalled,
				StallCount = snap.stallCount,
				ClientLagOffset = snap.clientLagOffset,
				CollidedThisTick = snap.collidedThisTick,
				SustainTimer = snap.sustainTimer,
				SustainBonus = snap.sustainBonus,
			},
		})
		pruneInputBuffer(inst)
		inst.stalledSinceLastSnap = false
	end
	if DEBUG_KART_NET then
		local now = os.clock()
		local parts = {}
		for player, inst in karts do
			table.insert(parts, string.format("%s/%d app=%d input=%d inactive=%s pos=(%.1f,%.1f,%.1f)", player.Name, player.UserId, inst.lastAppliedClientTick or 0, inst.lastInput and inst.lastInput.tick or 0, tostring(inst.inactive), inst.state.position.X, inst.state.position.Y, inst.state.position.Z))
		end
		debugKartNetThrottled(now, string.format("snapshot tick=%d recipients=%d entries=%d [%s]", serverTick, #Players:GetPlayers(), #entries, table.concat(parts, " | ")))
	end

	for i = 1, #entries, 12 do
		local chunk = {}
		for j = i, math.min(i + 11, #entries) do
			table.insert(chunk, entries[j])
		end
		ZapServer.KartSnapshotBatch.FireAll({

			ServerTick = serverTick,
			Entries = chunk,
		})
	end
end

local function yawDeltaAbs(a: number, b: number): number
	return math.abs(((a - b + math.pi) % (math.pi * 2)) - math.pi)
end

local function replicateKartTransform(inst: KartInstance, force: boolean)
	local pos = inst.state.position
	local yaw = inst.state.yaw
	if not force then
		local lastPos = inst.lastReplicatedPosition
		local lastYaw = inst.lastReplicatedYaw
		if lastPos and lastYaw ~= nil
			and (pos - lastPos).Magnitude < DUMMY_REPLICATE_POS_EPSILON
			and yawDeltaAbs(yaw, lastYaw) < DUMMY_REPLICATE_YAW_EPSILON
		then
			return
		end
	end
	inst.kartModel:PivotTo(CFrame.new(pos) * CFrame.fromOrientation(0, yaw, 0))
	inst.lastReplicatedPosition = pos
	inst.lastReplicatedYaw = yaw
	inst.lastReplicatedTick = serverTick
end

local function updateInactiveState(inst: KartInstance, now: number)
	if math.abs(inst.state.velocity) > INACTIVE_LOW_SPEED or inst.state.collidedThisTick then
		inst.lastMovementAt = now
		if inst.inactive then
			inst.inactive = false
		end
		return
	end

	local lastActivityAt = math.max(inst.lastMeaningfulInputAt, inst.lastMovementAt)
	if not inst.inactive and now - lastActivityAt >= INACTIVE_TIMEOUT then
		inst.inactive = true
		inst.inputBuffer = {}
		inst.lastInput = neutralInput(inst.lastAppliedClientTick or serverTick)
		inst.stalledSinceLastSnap = false
		debugKartNet(string.format("inactive owner=%s tick=%d pos=(%.1f,%.1f,%.1f)", inst.player and inst.player.Name or "dummy", serverTick, inst.state.position.X, inst.state.position.Y, inst.state.position.Z))
	end
end
local function stepDriver(inst: KartInstance)
	if inst.inactive then return end
	local lastApplied = inst.lastAppliedClientTick

	if lastApplied == nil then
		local minTick: number? = nil
		for t in inst.inputBuffer do
			if minTick == nil or t < minTick then minTick = t end
		end
		if minTick == nil then return end
		lastApplied = minTick - 1
		inst.lastAppliedClientTick = lastApplied
	end

	local nextTick = lastApplied + 1
	local input = inst.inputBuffer[nextTick]

	if input ~= nil then
		inst.inputBuffer[nextTick] = nil
		inst.lastInput = input
		inst.lastAppliedClientTick = nextTick
	else
		input = inst.lastInput
		if input == nil then return end
		inst.stallCount = inst.stallCount + 1
		inst.stalledSinceLastSnap = true
		inst.lastAppliedClientTick = nextTick
	end

	Tick.run(inst.state, input, inst.world, inst.stats)
	updateInactiveState(inst, os.clock())
end

local function populatePreTickInfo(inst: KartInstance)
	local cosA = math.cos(inst.state.velDirAngle)
	local sinA = math.sin(inst.state.velDirAngle)
	if inst.octreeNode then
		inst.octreeNode:SetPosition(collisionQueryPosition(inst.state.position))
	end
	preTickInfoByProbe[inst.overlapProbe] = {
		position = inst.state.position,
		yaw = inst.state.yaw,
		velocity = Vector3.new(-cosA * inst.state.velocity, 0, sinA * inst.state.velocity),
		mass = inst.stats.Mass,
		grounded = inst.state.onGround,
		halfLength = inst.stats.KartHalfLength,
		halfWidth = inst.stats.KartHalfWidth,
		centerLocal = inst.stats.KartCenter,
	}
end

local function fixedStep()
	serverTick = serverTick + 1
	table.clear(preTickInfoByProbe)
	for _, inst in karts do populatePreTickInfo(inst) end
	for _, inst in dummies do populatePreTickInfo(inst) end
	table.clear(preTickContactsByProbe)
	for _, inst in karts do
		preTickContactsByProbe[inst.overlapProbe] = {}
	end
	for _, inst in dummies do
		preTickContactsByProbe[inst.overlapProbe] = {}
	end
	do
		local probes: { BasePart } = {}
		local probeIndex: { [BasePart]: number } = {}
		local maxReach = 0
		local maxSpeed = 0
		for probe, info in preTickInfoByProbe do
			local index = #probes + 1
			probes[index] = probe
			probeIndex[probe] = index
			maxReach = math.max(maxReach, info.halfLength, info.halfWidth)
			maxSpeed = math.max(maxSpeed, info.velocity.Magnitude)
		end
		local baseQueryPadding = maxReach + 1.0 + maxSpeed * Tuning.Net.FixedDt
		for i = 1, #probes do
			local probeA = probes[i]
			local infoA = preTickInfoByProbe[probeA]
			local reachA = math.max(infoA.halfLength, infoA.halfWidth)
			local queryRadius = reachA + baseQueryPadding + infoA.velocity.Magnitude * Tuning.Net.FixedDt
			local candidates = collisionOctree:RadiusSearch(collisionQueryPosition(infoA.position), queryRadius)
			for _, probeB in candidates do
				local j = probeIndex[probeB]
				if j == nil or j <= i then continue end
				local infoB = preTickInfoByProbe[probeB]
				if not infoB then continue end
				local dx = infoB.position.X - infoA.position.X
				local dz = infoB.position.Z - infoA.position.Z
				local dist = math.sqrt(dx * dx + dz * dz)
				if dist < 1e-3 then continue end
				local nx = dx / dist
				local nz = dz / dist
				local cosAY = math.cos(infoA.yaw)
				local sinAY = math.sin(infoA.yaw)
				local fwdAX, fwdAZ = -cosAY, sinAY
				local cosBY = math.cos(infoB.yaw)
				local sinBY = math.sin(infoB.yaw)
				local fwdBX, fwdBZ = -cosBY, sinBY
				local rA = math.abs(infoA.halfLength * (fwdAX * nx + fwdAZ * nz))
					+ math.abs(infoA.halfWidth * (fwdAZ * nx - fwdAX * nz))
				local rB = math.abs(infoB.halfLength * (fwdBX * nx + fwdBZ * nz))
					+ math.abs(infoB.halfWidth * (fwdBZ * nx - fwdBX * nz))
				-- Broad-phase margin scales with sum of both karts' speeds per tick so a high-speed approach (either side or both) gets captured the tick they cross into contact, not the tick after. Narrow-phase pen>0 gate in the Integrator filters phantom contacts.
				local vA = infoA.velocity.Magnitude
				local vB = infoB.velocity.Magnitude
				local broadMargin = 1.0 + (vA + vB) * Tuning.Net.FixedDt
				if dist < rA + rB + broadMargin then
					table.insert(preTickContactsByProbe[probeA], probeB)
					table.insert(preTickContactsByProbe[probeB], probeA)
				end
			end
		end
	end
	for _, inst in karts do
		Wallcast.setCurrentKart(inst.rootPart, inst.overlapProbe)
		inst.world.preTickContacts = preTickContactsByProbe[inst.overlapProbe]
		stepDriver(inst)
		local now = os.clock()
		updateInactiveState(inst, now)
		spawnCollisionVFXForKart(inst)
		updateUnstuckCandidate(inst, now)
		-- Authoritative transform write. Anchored-part replication
		-- broadcasts this CFrame to all clients automatically; without
		-- it the server's body never moves and spectators see frozen
		-- karts even though snapshots arrive. OwnKartView's render-rate
		-- PivotTo still wins on the driver's screen for smooth feel.
		replicateKartTransform(inst, true)
	end
	for _, inst in dummies do
		Wallcast.setCurrentKart(inst.rootPart, inst.overlapProbe)
		inst.world.preTickContacts = preTickContactsByProbe[inst.overlapProbe]
		if inst.behaviorFn then
			local input = inst.behaviorFn(inst.state, serverTick)
			inst.lastInput = input
			Tick.run(inst.state, input, inst.world, inst.stats)
			spawnCollisionVFXForKart(inst)
		end
		local forceReplicate = inst.state.collidedThisTick or (serverTick % DUMMY_REPLICATE_EVERY_N_TICKS == 0)
		replicateKartTransform(inst, forceReplicate)
	end

	--if serverTick % 60 == 0 then
	--	for _, inst in karts do
	--		print(string.format("[SERVER-SIM] %s tick=%d pos=(%.2f,%.2f,%.2f) yaw=%.3f vel=%.1f drift=%s onGround=%s",
	--			inst.player.Name, inst.lastAppliedClientTick or 0,
	--			inst.state.position.X, inst.state.position.Y, inst.state.position.Z,
	--			inst.state.yaw, inst.state.velocity, tostring(inst.state.drift), tostring(inst.state.onGround)))
	--	end
	--end

	if serverTick % Tuning.Net.SnapshotEveryNTicks == 0 then
		dispatchSnapshot()
	end
end

local function ensureProfile(player: Player): boolean
	if DataService:GetProfile(player) then
		return true
	end
	local resolved = false
	local sig = DataService.ProfileLoaded:Connect(function(p)
		if p == player then resolved = true end
	end)
	local elapsed = 0
	while not resolved and elapsed < PROFILE_WAIT_TIMEOUT do
		task.wait(0.1)
		elapsed = elapsed + 0.1
		if DataService:GetProfile(player) then
			resolved = true
		end
		if player.Parent ~= Players then
			break
		end
	end
	sig:Disconnect()
	return resolved
end

local function resolveKartIdForPlayer(player: Player): string
	local equipped = DataService:Get(player, "EquippedKart")
	local owned = DataService:Get(player, "OwnedKarts")
	if typeof(equipped) == "string" and KartConfigs.exists(equipped) and type(owned) == "table" and table.find(owned, equipped) then
		return equipped
	end
	if typeof(equipped) == "string" then
		warn(string.format("[KartService] Unavailable EquippedKart %q for %s, falling back to %s",
			equipped, player.Name, DEFAULT_KART_ID))
	end
	DataService:Set(player, "EquippedKart", DEFAULT_KART_ID)
	return DEFAULT_KART_ID
end

local function claimSpawn(): BasePart?
	if not spawnsFolder then return nil end
	for _, child in spawnsFolder:QueryDescendants("BasePart") do
		if child:GetAttribute("Busy") ~= true then
			child:SetAttribute("Busy", true)
			return child
		end
	end
	return nil
end

local function releaseSpawn(spawnPart: BasePart?)
	if spawnPart and spawnPart.Parent then
		spawnPart:SetAttribute("Busy", false)
	end
end

local function refreshAllCastParams(except: KartInstance?)
	for _, other in karts do
		if other ~= except then rebuildCastParams(other) end
	end
	for _, other in dummies do
		if other ~= except then rebuildCastParams(other) end
	end
end

local function destroyKart(player: Player)
	local inst = karts[player]
	if not inst then return end
	karts[player] = nil
	releaseSpawn(inst.spawnPart)
	if inst.octreeNode then
		inst.octreeNode:Destroy()
		inst.octreeNode = nil
	end
	clearCollisionCooldowns(inst.collisionId)
	if inst.kartModel and inst.kartModel.Parent then
		inst.kartModel:Destroy()
	end
	-- This kart's Body is gone. Refresh remaining drivers' filters so
	-- their FilterDescendantsInstances drop the destroyed reference.
	refreshAllCastParams(nil)
end

local function destroyDummy(id: number): boolean
	local inst = dummies[id]
	if not inst then return false end
	dummies[id] = nil
	if inst.octreeNode then
		inst.octreeNode:Destroy()
		inst.octreeNode = nil
	end
	clearCollisionCooldowns(inst.collisionId)
	if inst.kartModel and inst.kartModel.Parent then
		inst.kartModel:Destroy()
	end
	refreshAllCastParams(nil)
	return true
end

-- Build a fully-formed KartInstance from a template and place it at
-- spawnCFrame. Does NOT parent the model and does NOT register the
-- instance in karts or dummies; the caller owns those steps so it can
-- set caller-specific attributes (OwnerUserId, DummyId) before the
-- model becomes visible to clients.
local function buildKartInstance(kartId: string, spawnCFrame: CFrame): KartInstance?
	local template = templatesFolder:FindFirstChild(kartId)
	if not template or not template:IsA("Model") then
		if kartId ~= DEFAULT_KART_ID then
			warn(string.format("[KartService] No template for kartId %q, falling back to %s",
				kartId, DEFAULT_KART_ID))
			kartId = DEFAULT_KART_ID
			template = templatesFolder:FindFirstChild(DEFAULT_KART_ID)
		end
		if not template or not template:IsA("Model") then
			warn(string.format("[KartService] No %s template available, cannot build kart instance",
				DEFAULT_KART_ID))
			return nil
		end
	end

	local kartModel = template:Clone()
	kartModel:SetAttribute("KartId", kartId)
	kartModel:SetAttribute("Coins", 0)

	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		warn(string.format("[KartService] %s template has no Body, aborting build", kartId))
		kartModel:Destroy()
		return nil
	end
	if not kartModel.PrimaryPart then
		kartModel.PrimaryPart = body
	end
	prepareKartModelCollision(kartModel, body)
	CollectionService:AddTag(body, KART_BODY_TAG)

	kartModel:PivotTo(spawnCFrame)

	local seatPart = kartModel:FindFirstChildOfClass("Seat")
	local stats = KartConfigs.resolveForModel(kartId, kartModel)
	local state = Tick.initialState(body.CFrame, 0)

	-- Per-kart overlap probe parented under the kart model and welded
	-- permanently to the body. The WeldConstraint is set ONCE here and
	-- never retargeted, so no per-step weld replication storm. Wallcast
	-- moves the whole kart model on overlap tests; the welded probe
	-- rides along with the body.
	-- Probe shape derived live from the kart model. X and Z follow
	-- the visual bounding box. Y spans from the Body part's bottom
	-- up to the OBB top, leaving a gap below the probe equal to the
	-- distance from the ground to the Body's floor (so the kart's
	-- wheel zone stays uncovered and ramp leading edges slide under
	-- the probe without registering as walls). Everything above the
	-- Body's bottom -- chassis, canopy, spoiler, decorative parts --
	-- is covered up to the visual envelope. The weld below captures
	-- this offset once and rides it through every subsequent PivotTo
	-- without retargeting.
	local bbCFrame, bbSize = kartModel:GetBoundingBox()
	local bodyBottomY = body.Position.Y - body.Size.Y / 2
	local obbTopY = bbCFrame.Position.Y + bbSize.Y / 2
	local probeSizeY = obbTopY - bodyBottomY
	local probeCenterWorld = Vector3.new(bbCFrame.Position.X, (bodyBottomY + obbTopY) / 2, bbCFrame.Position.Z)
	local overlapProbe = Instance.new("Part")
	overlapProbe.Name = "_overlapProbe"
	overlapProbe.CollisionGroup = KART_GROUP
	overlapProbe.Shape = Enum.PartType.Block
	overlapProbe.Size = Vector3.new(bbSize.X, probeSizeY, bbSize.Z)
	overlapProbe.Anchored = false
	overlapProbe.CanCollide = false
	overlapProbe.CanTouch = false
	overlapProbe.CanQuery = true
	overlapProbe.Massless = true
	overlapProbe.Transparency = 1
	overlapProbe.CFrame = (bbCFrame - bbCFrame.Position) + probeCenterWorld
	overlapProbe.Parent = kartModel
	CollectionService:AddTag(overlapProbe, KART_PROBE_TAG)

	local probeWeld = Instance.new("WeldConstraint")
	probeWeld.Name = "_overlapProbeWeld"
	probeWeld.Part0 = body
	probeWeld.Part1 = overlapProbe
	probeWeld.Parent = overlapProbe

	local world: Types.World = {
		rcParams = RaycastParams.new(),
		overlapParams = OverlapParams.new(),
		isClient = false,
		getKartContact = function(probe: BasePart): Types.KartContactInfo?
			return preTickInfoByProbe[probe]
		end,
	}

	local inst: KartInstance = {
		player = nil,
		kartId = kartId,
		kartModel = kartModel,
		rootPart = body,
		seatPart = seatPart,
		overlapProbe = overlapProbe,
		octreeNode = nil,
		collisionId = nextCollisionId,
		stats = stats,
		state = state,
		world = world,
		spawnPart = nil,

		inputBuffer = {},
		lastAppliedClientTick = nil,
		lastInput = nil,
		lastInputPacketAt = os.clock(),
		lastMeaningfulInputAt = os.clock(),
		lastMovementAt = os.clock(),
		inactive = false,

		stallCount = 0,
		stalledSinceLastSnap = false,
		unstuckCandidateSince = nil,
		lastUnstuckAt = nil,

		dummyId = nil,
		behaviorFn = nil,
		lastReplicatedPosition = state.position,
		lastReplicatedYaw = state.yaw,
		lastReplicatedTick = serverTick,
	}
	nextCollisionId += 1
	inst.octreeNode = collisionOctree:CreateNode(collisionQueryPosition(state.position), overlapProbe)
	return inst
end

local function spawnKart(player: Player)
	local character = player.Character
	if not character then return end

	local hrp = character:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hrp then
		warn(string.format("[KartService] %s has no HumanoidRootPart at spawn, aborting kart spawn", player.Name))
		return
	end

	local kartId = resolveKartIdForPlayer(player)
	local spawnPart = claimSpawn()
	local spawnCFrame: CFrame
	if spawnPart then
		spawnCFrame = spawnPart.CFrame
	elseif not spawnsFolder then
		spawnCFrame = CFrame.new(0, 5, 0)
	else
		warn(string.format("[KartService] No free spawn for %s", player.Name))
		return
	end

	local inst = buildKartInstance(kartId, spawnCFrame)
	if not inst then
		releaseSpawn(spawnPart)
		return
	end

	inst.player = player
	inst.kartModel:SetAttribute("OwnerUserId", player.UserId)
	-- Clock anchor for the driver's OwnKartView. Without this, the client
	-- starts clientTick at 0 and bursts up through the accumulator, landing
	-- at whatever offset the bootstrap produced (spawn-time dependent, ~16-20
	-- ticks in practice). Writing the live serverTick lets the client anchor
	-- to it plus Tuning.Net.ClientTickLead, getting a stable small lead.
	inst.kartModel:SetAttribute("ServerTick", serverTick)
	inst.kartModel.Parent = kartsFolder

	karts[player] = inst

	rebuildCastParams(inst)
	-- New tagged Body just appeared. Refresh every other driver's filter
	-- so their raycasts also exclude this new kart's Body.
	refreshAllCastParams(inst)
	mountDriver(inst)
end

local function onCharacterAdded(player: Player, character: Model)
	-- Unify first-spawn and respawn: destroy any existing kart, wait for
	-- profile if not yet loaded, clone fresh, mount.
	destroyKart(player)
	bindCharacterCollision(player, character)
	if not character:WaitForChild("HumanoidRootPart", 5) then
		warn(string.format("[KartService] HumanoidRootPart timed out for %s, skipping kart spawn", player.Name))
		return
	end

	-- Driver-side reset fallback. The mounted character runs with
	-- PlatformStand + Sit, which leaves the Humanoid in a state where the
	-- built-in reset action (Esc menu / R) damages HP to 0 but Died never
	-- fires, so the engine's auto-respawn never runs and HP just regens
	-- back to 100. Watch HealthChanged directly and force LoadCharacter
	-- ourselves on a single zero-cross. The new CharacterAdded re-enters
	-- this function and rebuilds the kart from scratch.
	local hum = character:FindFirstChildOfClass("Humanoid")
	if hum then
		local conn: RBXScriptConnection?
		conn = hum.HealthChanged:Connect(function(health)
			if health > 0 then return end
			if conn then
				conn:Disconnect()
				conn = nil
			end
			if player.Parent == Players then
				player:LoadCharacter()
			end
		end)
	end

	local ready = ensureProfile(player)
	if not ready then
		warn(string.format("[KartService] Profile timed out for %s, skipping kart spawn", player.Name))
		return
	end
	if player.Parent ~= Players or player.Character ~= character then
		return
	end
	spawnKart(player)
end

function KartService:Init()
	setupCollisionGroups()
	templatesFolder = ReplicatedStorage:WaitForChild("KartTemplates") :: Folder
	kartsFolder = workspace:FindFirstChild("Karts") :: Folder
	if not kartsFolder then
		kartsFolder = Instance.new("Folder")
		kartsFolder.Name = "Karts"
		kartsFolder.Parent = workspace
	end

	spawnsFolder = workspace:FindFirstChild(SPAWNS_FOLDER_NAME) :: Folder?
	if not spawnsFolder then
		warn(string.format("[KartService] No %s folder in Workspace, spawn fallback to origin", SPAWNS_FOLDER_NAME))
	end
	classifyWorkspaceCollisionParts()
	workspace.DescendantAdded:Connect(function(descendant)
		if descendant:IsA("BasePart") then
			classifyWorkspacePart(descendant)
		end
	end)
end

function KartService:Start()
	local inputLimits: { [Player]: any } = {}
	local coinLimits: { [Player]: any } = {}
	local unstuckLimits: { [Player]: any } = {}
	ZapServer.KartInput.SetCallback(function(player, payload)
		local limit = inputLimits[player]
		if not limit then
			limit = RateLimit.New(INPUT_RATE)
			inputLimits[player] = limit
		end
		if not limit:CheckRate(player) then return end

		local inst = karts[player]
		if not inst then return end

		local incomingTick = payload.Tick
		if type(incomingTick) ~= "number" or incomingTick < 1 then return end

		local input: Types.Input = {
			tick = incomingTick,
			steer = math.clamp(tonumber(payload.Steer) or 0, -1, 1),
			throttle = payload.Throttle == true,
			brake = payload.Brake == true,
			drift = payload.Drift == true,
		}
		local now = os.clock()
		inst.lastInputPacketAt = now
		if isMeaningfulInput(input) then
			inst.lastMeaningfulInputAt = now
			if inst.inactive then
				inst.inactive = false
				inst.inputBuffer = {}
				inst.lastAppliedClientTick = incomingTick - 1
				inst.lastInput = neutralInput(incomingTick - 1)
				debugKartNet(string.format("reactivate owner=%s tick=%d", player.Name, incomingTick))
			end
		elseif inst.inactive then
			inst.inputBuffer = {}
			inst.lastAppliedClientTick = incomingTick
			inst.lastInput = neutralInput(incomingTick)
			return
		end

		-- Reject inputs that would rewind the simulation.
		if inst.lastAppliedClientTick ~= nil and incomingTick <= inst.lastAppliedClientTick then
			return
		end

		-- Client clock drifted ahead of server by more than the buffer.
		-- Heartbeat is per-VM wall-clock; a server stutter past MAX_ACCUMULATOR
		-- or accumulated 60 Hz drift over long sessions pushes us here. Without
		-- a resync the simulation deadlocks: server burns through buffered
		-- inputs in 30 ticks, then permanently holds lastAppliedClientTick
		-- because every subsequent input is also > lastApplied + bound.
		-- Drop the stale buffer and rebootstrap lastAppliedClientTick so
		-- the incoming tick lands as the next applied one. State stays
		-- authoritative; the client's rollback absorbs the one-time jolt.
		if inst.lastAppliedClientTick ~= nil and incomingTick > inst.lastAppliedClientTick + MAX_BUFFER_AHEAD then
			inst.inputBuffer = {}
			inst.lastAppliedClientTick = incomingTick - 1
		end

		inst.inputBuffer[incomingTick] = input
	end)

	ZapServer.KartCoinDelta.SetCallback(function(player, delta)
		if not DEBUG_COIN_REMOTE_ENABLED then return end
		local limit = coinLimits[player]
		if not limit then
			limit = RateLimit.New(COIN_RATE)
			coinLimits[player] = limit
		end
		if not limit:CheckRate(player) then return end

		local inst = karts[player]
		if not inst then return end
		if delta ~= 1 and delta ~= -1 then return end
		applyCoinDelta(inst, delta)
	end)

	ZapServer.KartUnstuckRequest.SetCallback(function(player, _request)
		local limit = unstuckLimits[player]
		if not limit then
			limit = RateLimit.New(UNSTUCK_RATE)
			unstuckLimits[player] = limit
		end
		if not limit:CheckRate(player) then return end

		local inst = karts[player]
		if not inst then
			sendUnstuckResult(player, false, "NotDriving", 0)
			return
		end
		if not isDriverMounted(player, inst) then
			sendUnstuckResult(player, false, "NotDriving", 0)
			return
		end

		local now = os.clock()
		local lastUnstuckAt = inst.lastUnstuckAt
		if lastUnstuckAt ~= nil then
			local cooldownRemaining = UNSTUCK_COOLDOWN_SECONDS - (now - lastUnstuckAt)
			if cooldownRemaining > 0 then
				sendUnstuckResult(player, false, "Cooldown", cooldownRemaining)
				return
			end
		end

		updateUnstuckCandidate(inst, now)
		if not canUnstuckNow(inst, now) then
			sendUnstuckResult(player, false, "NotStuck", 0)
			return
		end

		local position, groundNormal, groundInstance, failureReason = findUnstuckPosition(inst)
		if not position then
			sendUnstuckResult(player, false, failureReason or "UnsafePosition", 0)
			return
		end

		resetKartAt(inst, position, groundNormal, groundInstance)
		inst.lastUnstuckAt = now
		sendUnstuckResult(player, true, "Ok", 0)
	end)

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
		destroyKart(player)
		local characterConnection = characterCollisionConnections[player]
		if characterConnection then characterConnection:Disconnect() end
		characterCollisionConnections[player] = nil
		local inputLimit = inputLimits[player]
		if inputLimit then inputLimit:Destroy() end
		local coinLimit = coinLimits[player]
		if coinLimit then coinLimit:Destroy() end
		local unstuckLimit = unstuckLimits[player]
		if unstuckLimit then unstuckLimit:Destroy() end
		inputLimits[player] = nil
		coinLimits[player] = nil
		unstuckLimits[player] = nil
	end)

	RunService.Heartbeat:Connect(function(dt)
		accumulator = accumulator + dt
		if accumulator > MAX_ACCUMULATOR then accumulator = MAX_ACCUMULATOR end
		while accumulator >= Tuning.Net.FixedDt do
			accumulator = accumulator - Tuning.Net.FixedDt
			fixedStep()
		end
	end)
end

function KartService.SpawnDummy(
	kartId: string,
	cframe: CFrame,
	behaviorFn: (state: Types.KartState, serverTick: number) -> Types.Input
): number?
	if not kartsFolder then
		warn("[KartService] SpawnDummy called before Init")
		return nil
	end
	local inst = buildKartInstance(kartId, cframe)
	if not inst then return nil end
	local id = nextDummyId
	nextDummyId = nextDummyId + 1
	inst.dummyId = id
	inst.behaviorFn = behaviorFn
	inst.kartModel:SetAttribute("DummyId", id)
	inst.kartModel.Parent = kartsFolder
	dummies[id] = inst
	rebuildCastParams(inst)
	refreshAllCastParams(inst)
	return id
end

function KartService.DespawnDummy(id: number): boolean
	return destroyDummy(id)
end

function KartService.ListDummies(): { number }
	local out = {}
	for id in dummies do
		table.insert(out, id)
	end
	table.sort(out)
	return out
end

return KartService
