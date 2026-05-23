--!strict
--@title: OwnKartView
--@author: wharkk
--@date: 05/10/26
--[[@description:
	Driver-side view for the local player's kart. Predicts via the
	same Tick the server runs at 60 Hz, sends input each tick,
	reconciles on snapshot via client-side rollback. Owns the
	visible kart CFrame via a RenderStep binding (Camera.Value - 2)
	that lerps between prev/curr fixedStep poses based on time-since-
	last-fixedStep. Cost: ~1 fixedStep (~16ms) of visual latency on
	input. Gain: smooth visuals at any render rate.

	Reconciliation: ring buffer of (clientTick, predicted state, input)
	with size RING_SIZE. Each fixedStep pushes post-Tick state. On
	snapshot, lookup ring[appliedClientTick]:
	  - in-window match below ROLLBACK_IGNORE_POS / _YAW: no-op.
	  - in-window above threshold: overwrite ring entry with snap
	    state, replay forward through clientTick, copy resimulated
	    state into live state, capture visual delta into renderOffset
	    (or hard-snap when above POS_HARD_SNAP / YAW_HARD_SNAP).
	  - out of ring window (stale): snap-or-blend with full field
	    adoption.

	stats are resolved at attach() from the kartId provided by the
	coordinator (read from the kart model's KartId attribute). All
	internal state lives in attach()'s closure so respawn-driven
	detach/attach produces a fresh ring, fresh accumulator, fresh
	clientTick. No lingering history.

	Sub-handles (KartCamera, ChassisTilt, WheelAnimator, KartFX) are
	all attached here and detached together. KartCamera follows the
	pivot of this kart specifically.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Tick"))
local Wallcast = require(Kart:WaitForChild("Wallcast"))
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))
local Tuning = require(Kart:WaitForChild("Tuning"))
local Types = require(Kart:WaitForChild("Types"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local ZapClient = require(ReplicatedStorage:WaitForChild("ZapClient"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))

local InputGather = require(script.Parent:WaitForChild("InputGather"))
local DebugHUD = require(script.Parent:WaitForChild("DebugHUD"))
local WheelAnimator = require(script.Parent:WaitForChild("WheelAnimator"))
local KartCamera = require(script.Parent:WaitForChild("KartCamera"))
local ChassisTilt = require(script.Parent:WaitForChild("ChassisTilt"))
local KartFX = require(script.Parent:WaitForChild("KartFX"))

local RECONCILE = Tuning.Reconcile
local INACTIVITY = Tuning.Inactivity
local POS_IGNORE = RECONCILE.SmallPositionError
local POS_HARD_SNAP = RECONCILE.LargePositionError
local YAW_IGNORE = RECONCILE.SmallYawError
local YAW_HARD_SNAP = RECONCILE.LargeYawError
local ROLLBACK_IGNORE_POS = RECONCILE.SmallPositionError
local ROLLBACK_IGNORE_YAW = RECONCILE.SmallYawError
local ROLLBACK_IGNORE_VEL = RECONCILE.SmallVelocityError
local ROLLBACK_IGNORE_VELDIR = RECONCILE.SmallVelocityDirError
local COLLISION_AFTERSHOCK_IGNORE_POS = RECONCILE.SmallPositionError * 2
local COLLISION_AFTERSHOCK_IGNORE_YAW = RECONCILE.SmallYawError * 2
local COLLISION_AFTERSHOCK_IGNORE_VEL = 4.0
local COLLISION_AFTERSHOCK_IGNORE_VELDIR = math.rad(12)
local VELDIR_ROLLBACK_MIN_SPEED = 8
local RENDER_OFFSET_TAU = RECONCILE.RenderOffsetTau
local RENDER_OFFSET_TAU_SLOW = RECONCILE.RenderOffsetTauSlow
local SLOW_DECAY_TICKS = 30
local MAX_ACCUMULATOR = 0.25
local RING_SIZE = 120
local POSE_QUEUE_MAX = 8
local FORCE_SYNC_TICKS = 30
local KART_BODY_TAG = "Kart"

local DEBUG_RENDER_LOG = false
local DEBUG_DIVERGE_LOG = false
local DEBUG_GROUND_ATTRIBUTE = "KartGroundDebug"

local function groundDebugEnabled(): boolean
	return workspace:GetAttribute(DEBUG_GROUND_ATTRIBUTE) == true
end

local function showUnstuckResult(result)
	local success = result.Success == true
	local reason = tostring(result.Reason or "Failed")
	local text = reason
	if reason == "Cooldown" then
		text = string.format("Cooldown %.1fs", tonumber(result.CooldownRemaining) or 0)
	end
	local ok = pcall(function()
		StarterGui:SetCore("SendNotification", {
			Title = if success then "Kart unstuck" else "Unstuck failed",
			Text = text,
			Duration = 2,
		})
	end)
	if not ok then
		if success then
			print("[Kart] Unstuck succeeded")
		else
			warn("[Kart] Unstuck failed: " .. text)
		end
	end
end

local nextHandleId = 0

export type Handle = {
	onSnapshot: (snap: Types.Snapshot) -> (),
	detach: () -> (),
	failed: boolean?,
}

type RingSlot = {
	tick: number,
	state: Types.KartState?,
	input: Types.Input?,
	preTickContacts: { BasePart }?,
	preTickInfoByProbe: { [BasePart]: Types.KartContactInfo }?,

}


local function inferBoostMagnitudeFallback(): number
	local maxPower = 0
	for _, inst in workspace:GetDescendants() do
		local power = inst:GetAttribute("BoostPower")
		if typeof(power) == "number" and power > maxPower then
			maxPower = power
		end
	end
	return maxPower
end
type PoseFrame = {
	simTime: number,
	pos: Vector3,
	yaw: number,
}

local OwnKartView = {}

function OwnKartView.attach(kartModel: Model, kartId: string): Handle
	nextHandleId = nextHandleId + 1
	local poseBindName = "KartInterpolatePose_" .. nextHandleId

	local rootPart = kartModel:WaitForChild("Body", 5) :: BasePart?
	if not rootPart then
		warn("[OwnKartView] Body did not replicate within timeout, attach failed")
		return { onSnapshot = function() end, detach = function() end, failed = true }
	end

	local overlapProbe = kartModel:WaitForChild("_overlapProbe", 5) :: BasePart?
	if not overlapProbe then
		warn("[OwnKartView] _overlapProbe did not replicate within timeout, attach failed")
		return { onSnapshot = function() end, detach = function() end, failed = true }
	end
	local seatPart = kartModel:FindFirstChildOfClass("Seat")

	if not kartModel.PrimaryPart then
		kartModel.PrimaryPart = rootPart
	end

	-- Sample extents from the source template, not the spawned clone.
	-- The clone's child meshes may not all have replicated yet when
	-- attach runs; the template is whole.
	local templateModel = ReplicatedStorage.KartTemplates:FindFirstChild(kartId) :: Model?
	local stats = KartConfigs.resolveForModel(kartId, templateModel or kartModel)
	local state = Tick.initialState(rootPart.CFrame, 0)
	local snapshotBoostMagnitudeFallback = inferBoostMagnitudeFallback()
	local viewTrove = ModuleUtils.Trove.new()

	local function buildIgnoreList(): { Instance }
		local ignore: { Instance } = { kartModel }
		local localPlayer = Players.LocalPlayer
		if localPlayer and localPlayer.Character then
			table.insert(ignore, localPlayer.Character)
		end
		-- Skip other karts in client prediction. Server is authoritative for
		-- kart-vs-kart bumps; including them here causes non-deterministic
		-- divergence because remote karts on the client are snapshot-interpolated
		-- (not predicted), so they don't bump back symmetrically the way they
		-- do on the server.
		for _, tagged in CollectionService:GetTagged(KART_BODY_TAG) do
			if tagged ~= rootPart then
				-- Ignore the whole kart MODEL (descendants), not just the tagged Body. Otherwise non-Body parts (wheels, fenders, decorative meshes) leak into overlap queries and trigger wallStuck rollback on side hits, freezing the kart at velocity 0 for the duration of contact.
				local model = tagged:FindFirstAncestorOfClass("Model")
				if model then
					table.insert(ignore, model)
				else
					table.insert(ignore, tagged)
				end
			end
		end
		return ignore
	end

	local function makeRaycastParams(): RaycastParams
		local rcp = RaycastParams.new()
		rcp.FilterType = Enum.RaycastFilterType.Exclude
		rcp.FilterDescendantsInstances = buildIgnoreList()
		rcp.IgnoreWater = false
		return rcp
	end

	local function makeOverlapParams(): OverlapParams
		local olp = OverlapParams.new()
		olp.FilterType = Enum.RaycastFilterType.Exclude
		olp.FilterDescendantsInstances = buildIgnoreList()
		-- Probes group is non-collidable with Ramps, so the stuck-detection
		-- GetPartBoundsInBox queries and Wallcast.overlap skip ramp geometry.
		olp.CollisionGroup = "Probes"
		return olp
	end

	local world: Types.World = {
		rcParams = makeRaycastParams(),
		overlapParams = makeOverlapParams(),
		isClient = true,
	}

	-- Self-bounce prediction. The other kart's velocity is read from the SnapVelocity attribute published by RemoteKartView each snapshot, so vRelN is computed against the same authoritative remote velocity the server used (modulo half-snap staleness). Previously this was Vector3.zero, which made vRelN diverge from the server at high speed when both karts were moving and produced visible rubber-band rollbacks. The numerical-diff that preceded zero was rejected because it ran on interpolated rendered positions and was noisy; the SnapVelocity attribute is clean because it comes straight from the snap.
	local preTickInfoByProbe: { [BasePart]: Types.KartContactInfo } = {}
	local preTickOwnContacts: { BasePart } = {}
	local remoteContactOctree = ModuleUtils.Octree.new()
	local remoteContactNodes: { [BasePart]: any } = {}
	local remoteContactModels: { [BasePart]: Model } = {}
	local remoteProbeByModel: { [Model]: BasePart } = {}
	local remoteModelTroves: { [Model]: any } = {}

	local function contactQueryPosition(position: Vector3): Vector3
		return Vector3.new(position.X, 0, position.Z)
	end

	local function remoteQueryPosition(model: Model, body: BasePart): Vector3
		local snapPosAttr = model:GetAttribute("SnapPosition")
		if typeof(snapPosAttr) == "Vector3" then
			return contactQueryPosition(snapPosAttr)
		end
		return contactQueryPosition(body.Position)
	end

	local function unregisterRemoteKart(modelInstance: Instance)
		if not modelInstance:IsA("Model") then return end
		local model = modelInstance :: Model
		local probe = remoteProbeByModel[model]
		if probe then
			local node = remoteContactNodes[probe]
			if node then
				node:Destroy()
			end
			remoteContactNodes[probe] = nil
			remoteContactModels[probe] = nil
			remoteProbeByModel[model] = nil
		end
		local modelTrove = remoteModelTroves[model]
		if modelTrove then
			remoteModelTroves[model] = nil
			modelTrove:Clean()
		end
	end

	local function registerRemoteKart(modelInstance: Instance)
		if not modelInstance:IsA("Model") or modelInstance == kartModel then return end
		local model = modelInstance :: Model
		if remoteModelTroves[model] then return end
		local modelTrove = viewTrove:Extend()
		remoteModelTroves[model] = modelTrove
		modelTrove:Add(task.spawn(function()
			local body = model:WaitForChild("Body", 5) :: BasePart?
			local probe = model:WaitForChild("_overlapProbe", 5) :: BasePart?
			if not body or not probe or not model.Parent or remoteProbeByModel[model] then return end
			remoteProbeByModel[model] = probe
			remoteContactModels[probe] = model
			remoteContactNodes[probe] = remoteContactOctree:CreateNode(remoteQueryPosition(model, body), probe)
			modelTrove:Connect(model:GetAttributeChangedSignal("SnapPosition"), function()
				local node = remoteContactNodes[probe]
				if node and body.Parent and model.Parent then
					node:SetPosition(remoteQueryPosition(model, body))
				end
			end)
		end))
	end

	local kartsFolder = workspace:FindFirstChild("Karts")
	if kartsFolder then
		for _, child in kartsFolder:GetChildren() do
			registerRemoteKart(child)
		end
		viewTrove:Connect(kartsFolder.ChildAdded, registerRemoteKart)
		viewTrove:Connect(kartsFolder.ChildRemoved, unregisterRemoteKart)
	end

	local function capturePreTickContacts()
		table.clear(preTickInfoByProbe)
		table.clear(preTickOwnContacts)
		local ownCosY = math.cos(state.yaw)
		local ownSinY = math.sin(state.yaw)
		local ownFwdX, ownFwdZ = -ownCosY, ownSinY
		local ownOffset = MathUtil.yawRotate(stats.KartCenter, state.yaw)
		local ownCenterX = state.position.X + ownOffset.X
		local ownCenterZ = state.position.Z + ownOffset.Z
		for probe, node in remoteContactNodes do
			local model = remoteContactModels[probe]
			local body = if model then model:FindFirstChild("Body") :: BasePart? else nil
			if not model or not model.Parent or not body or not probe.Parent then
				if model then unregisterRemoteKart(model) end
				continue
			end
			node:SetPosition(remoteQueryPosition(model, body))
		end
		local broadMargin = 1.0 + math.abs(state.velocity) * stats.FixedDt
		local queryRadius = math.sqrt(stats.KartHalfLength * stats.KartHalfLength + stats.KartHalfWidth * stats.KartHalfWidth) + broadMargin + 96
		local candidates = remoteContactOctree:RadiusSearch(contactQueryPosition(Vector3.new(ownCenterX, 0, ownCenterZ)), queryRadius)
		for _, probe in candidates do
			local model = remoteContactModels[probe]
			local body = if model then model:FindFirstChild("Body") :: BasePart? else nil
			if not model or not model.Parent or not body or not probe.Parent then continue end
			local kartIdAttr = model:GetAttribute("KartId")
			local rKartId = if typeof(kartIdAttr) == "string" then kartIdAttr else "Default"
			local snapTimeAttr = model:GetAttribute("SnapTimestamp")
			local dtSinceSnap = if typeof(snapTimeAttr) == "number" then math.min(math.max(0, os.clock() - snapTimeAttr), 0.1) else 0
			local snapYawAttr = model:GetAttribute("SnapYaw")
			local snapYawRateAttr = model:GetAttribute("SnapYawRate")
			local rYaw: number
			if typeof(snapYawAttr) == "number" then
				local yawRate = if typeof(snapYawRateAttr) == "number" then snapYawRateAttr else 0
				rYaw = snapYawAttr - yawRate * dtSinceSnap
			else
				local _, bodyYaw = body.CFrame:ToOrientation()
				rYaw = bodyYaw
			end
			-- Pull half-extents and OBB center from the remote model's bounding box so contact math keys off the visual envelope. ToObjectSpace gives the center in the remote body's local frame (matches stats.KartCenter convention).
			local rBBCFrame, rBBSize = model:GetBoundingBox()
			local rHalfLength = rBBSize.X * 0.5
			local rHalfWidth = rBBSize.Z * 0.5
			local rCenterLocal = body.CFrame:ToObjectSpace(rBBCFrame).Position
			local snapVelAttr = model:GetAttribute("SnapVelocity")
			local rVelocity = if typeof(snapVelAttr) == "Vector3" then snapVelAttr else Vector3.zero
			-- Extrapolate the remote kart's position from the most recent snapshot. body.Position is the snapshot-interpolated rendered position (lagged by 1 snap interval, ~33ms), which at high relative speed puts contact detection 2-3 studs behind authoritative. Extrapolated position closes that gap so the broad-phase catches the contact tick on both client and server.
			local snapPosAttr = model:GetAttribute("SnapPosition")
			local curr
			if typeof(snapPosAttr) == "Vector3" and typeof(snapTimeAttr) == "number" then
				curr = snapPosAttr + rVelocity * dtSinceSnap
			else
				curr = body.Position
			end
			preTickInfoByProbe[probe] = {
				position = curr,
				yaw = rYaw,
				velocity = rVelocity,
				mass = KartConfigs.massOf(rKartId),
				grounded = true,
				halfLength = rHalfLength,
				halfWidth = rHalfWidth,
				centerLocal = rCenterLocal,
			}
			local rOffset = MathUtil.yawRotate(rCenterLocal, rYaw)
			local dx = (curr.X + rOffset.X) - ownCenterX
			local dz = (curr.Z + rOffset.Z) - ownCenterZ
			local dist = math.sqrt(dx * dx + dz * dz)
			if dist < 1e-3 then continue end
			local nx = dx / dist
			local nz = dz / dist
			local cosRY = math.cos(rYaw)
			local sinRY = math.sin(rYaw)
			local rFwdX, rFwdZ = -cosRY, sinRY
			local rOwn = math.abs(stats.KartHalfLength * (ownFwdX * nx + ownFwdZ * nz))
				+ math.abs(stats.KartHalfWidth * (ownFwdZ * nx - ownFwdX * nz))
			local rRemote = math.abs(rHalfLength * (rFwdX * nx + rFwdZ * nz))
				+ math.abs(rHalfWidth * (rFwdZ * nx - rFwdX * nz))
			-- Broad-phase margin scales with self speed per tick so high-speed approaches are captured the tick they cross into contact, not the tick after (which would have prevPosition already inside the other kart). The narrow-phase pen>0 gate in the Integrator filters phantom contacts that don't actually overlap.
			local broadMargin = 1.0 + math.abs(state.velocity) * stats.FixedDt
			if dist < rOwn + rRemote + broadMargin then
				table.insert(preTickOwnContacts, probe)
			end
		end
	end

	world.getKartContact = function(probe: BasePart): Types.KartContactInfo?
		return preTickInfoByProbe[probe]
	end
	world.preTickContacts = preTickOwnContacts

	viewTrove:Connect(CollectionService:GetInstanceAddedSignal(KART_BODY_TAG), function(part)
		if part ~= rootPart then
			world.rcParams = makeRaycastParams()
			world.overlapParams = makeOverlapParams()
		end
	end)
	viewTrove:Connect(CollectionService:GetInstanceRemovedSignal(KART_BODY_TAG), function()
		world.rcParams = makeRaycastParams()
		world.overlapParams = makeOverlapParams()
	end)

	local serverTickAttr = kartModel:GetAttribute("ServerTick")
	local clientTick = if typeof(serverTickAttr) == "number" then serverTickAttr + Tuning.Net.ClientTickLead else 0

	if clientTick > 0 then
		ZapClient.KartInput.Fire({
			Tick = clientTick,
			Steer = 0,
			Throttle = false,
			Brake = false,
			Drift = false,
		})
	end
	local accumulator = 0
	local renderOffset = Vector3.zero
	local renderYawOffset = 0
	local serverDataReceived = false
	local latestInput: Types.Input? = nil
	local lastActivityAt = os.clock()
	local predictionInactive = false
	local rollbackFiredCount = 0
	local staleSnapshotCount = 0
	local lastProcessedServerTick = -1
	local lastProcessedAppliedClientTick = -1
	local forceSyncTicksRemaining = 0
	local slowDecayTicksRemaining = 0

	local poseQueue: { PoseFrame } = {}
	local simTime = 0
	local renderTime = 0
	local renderTimeInitialized = false
	local lastRenderClock = 0

	local ring: { RingSlot } = table.create(RING_SIZE)
	for i = 1, RING_SIZE do
		ring[i] = { tick = -1, state = nil, input = nil, preTickContacts = nil, preTickInfoByProbe = nil }
	end

	local function ringIndex(tick: number): number
		return ((tick - 1) % RING_SIZE) + 1
	end

	local function ringLookup(tick: number): RingSlot?
		local slot = ring[ringIndex(tick)]
		if slot.tick == tick then return slot end
		return nil
	end

	local function ringPush(tick: number, sourceState: Types.KartState, input: Types.Input)
		local slot = ring[ringIndex(tick)]
		slot.tick = tick
		slot.state = table.clone(sourceState)
		slot.input = input
		local contactsCopy: { BasePart } = table.create(#preTickOwnContacts)
		for i = 1, #preTickOwnContacts do
			contactsCopy[i] = preTickOwnContacts[i]
		end
		slot.preTickContacts = contactsCopy
		local infoCopy: { [BasePart]: Types.KartContactInfo } = {}
		for probe, info in preTickInfoByProbe do
			infoCopy[probe] = info
		end
		slot.preTickInfoByProbe = infoCopy
	end

	local function ringClear()
		for i = 1, RING_SIZE do
			ring[i].tick = -1
			ring[i].state = nil
			ring[i].input = nil
			ring[i].preTickContacts = nil
			ring[i].preTickInfoByProbe = nil
		end
	end

	local function copyStateInto(dst: Types.KartState, src: Types.KartState)
		dst.position = src.position
		dst.yaw = src.yaw
		dst.velDirAngle = src.velDirAngle
		dst.velocity = src.velocity
		dst.onGround = src.onGround
		dst.drift = src.drift
		dst.boostTimer = src.boostTimer
		dst.boostMagnitude = src.boostMagnitude
		dst.coins = src.coins
		dst.surfaceName = src.surfaceName
		dst.lastBoostSurface = src.lastBoostSurface
		dst.wallHitFlag = src.wallHitFlag
		dst.verticalVel = src.verticalVel
		dst.airHorizontalVel = src.airHorizontalVel
		dst.justLeftGround = src.justLeftGround
		dst.lastGroundNormal = src.lastGroundNormal
		dst.groundYBias = src.groundYBias
		dst.bounceStunTicksRemaining = src.bounceStunTicksRemaining
		dst.sustainTimer = src.sustainTimer
		dst.sustainBonus = src.sustainBonus
	end

	local function applySnapFields(s: Types.KartState, snap: Types.Snapshot)
		s.position = snap.position
		s.yaw = snap.yaw
		s.velDirAngle = snap.velDirAngle
		s.velocity = snap.velocity
		s.onGround = snap.onGround
		s.drift = snap.drift
		s.boostTimer = snap.boostRemaining
		if s.boostTimer <= 0 then
			s.boostMagnitude = 0
		elseif s.boostMagnitude <= 0 and snapshotBoostMagnitudeFallback > 0 then
			s.boostMagnitude = snapshotBoostMagnitudeFallback
		end
		s.coins = snap.coins
		s.surfaceName = snap.surfaceName
		s.verticalVel = snap.verticalVel
		s.airHorizontalVel = snap.airHorizontalVel
		s.lastGroundNormal = snap.onGround and snap.lastGroundNormal or Vector3.yAxis
		s.groundYBias = 0
		s.sustainTimer = snap.sustainTimer
		s.sustainBonus = snap.sustainBonus
	end

	local function syncLocalCharacterToSeat()
		if not seatPart or not seatPart.Parent then return end
		local character = Players.LocalPlayer.Character
		if not character then return end
		local hrp = character:FindFirstChild("HumanoidRootPart") :: BasePart?
		if not hrp then return end
		local target = seatPart.CFrame + Vector3.new(0, 1.5, 0)
		if (hrp.Position - target.Position).Magnitude > math.max(2, POS_IGNORE * 4) then
			hrp.CFrame = target
		end
	end

	local function adoptServerOnlyFields(s: Types.KartState, snap: Types.Snapshot)
		s.coins = snap.coins
	end

	local function captureVisualPose()
		simTime = simTime + stats.FixedDt
		table.insert(poseQueue, {
			simTime = simTime,
			pos = state.position + renderOffset,
			yaw = state.yaw + renderYawOffset,
		})
		while #poseQueue > POSE_QUEUE_MAX do
			table.remove(poseQueue, 1)
		end
		if DEBUG_RENDER_LOG then
			print(string.format("[RENDER] offMag=%.3f off=(%.2f,%.2f) yawOff=%.4f",
				renderOffset.Magnitude, renderOffset.X, renderOffset.Z, renderYawOffset))
		end
	end

	local function flushPoseQueue()
		table.clear(poseQueue)

		simTime = simTime + stats.FixedDt
		table.insert(poseQueue, {
			simTime = simTime,
			pos = state.position,
			yaw = state.yaw,
		})
		renderTimeInitialized = false
	end

	local function inputIsMeaningful(input: Types.Input?): boolean
		if input == nil then return false end
		return input.throttle or input.brake or input.drift or math.abs(input.steer) > INACTIVITY.InputEpsilon
	end

	-- Swap world contact sources to each replayed tick's cached lists so historical impulse passes see historical geometry, not the live tick's.
	local replayInfoTable: { [BasePart]: Types.KartContactInfo }? = nil
	local function replayGetKartContact(probe: BasePart): Types.KartContactInfo?
		local t = replayInfoTable
		if t then return t[probe] end
		return nil
	end

	local function replayForward(fromTick: number, toTick: number)
		local origGetContact = world.getKartContact
		local origPreTickContacts = world.preTickContacts
		world.getKartContact = replayGetKartContact

		for t = fromTick, toTick do
			local prev = ringLookup(t - 1)
			local curr = ringLookup(t)
			if prev == nil or curr == nil then
				warn(string.format("[ReplayBail] fromTick=%d toTick=%d bailedAt=%d", fromTick, toTick, t))
				break
			end

			local prevState = prev.state
			local currState = curr.state
			local currInput = curr.input

			if prevState == nil or currState == nil or currInput == nil then break end

			replayInfoTable = curr.preTickInfoByProbe
			world.preTickContacts = curr.preTickContacts
			copyStateInto(currState, prevState)
			Tick.run(currState, currInput, world, stats)
		end

		world.preTickContacts = origPreTickContacts
		world.getKartContact = origGetContact
		replayInfoTable = nil
	end

	local function applyStaleFallback(snap: Types.Snapshot)
		local hardSnapped = false

		local delta = snap.position - state.position
		local mag = delta.Magnitude
		if mag > POS_HARD_SNAP then
			state.position = snap.position
			renderOffset = Vector3.zero
			hardSnapped = true
		elseif mag > POS_IGNORE then
			renderOffset = (state.position + renderOffset) - snap.position
			state.position = snap.position
		end

		local yawDelta = ((snap.yaw - state.yaw + math.pi) % (math.pi * 2)) - math.pi
		if math.abs(yawDelta) > YAW_HARD_SNAP then
			state.yaw = snap.yaw
			renderYawOffset = 0
			hardSnapped = true
		elseif math.abs(yawDelta) > YAW_IGNORE then
			renderYawOffset = (state.yaw + renderYawOffset) - snap.yaw
			state.yaw = snap.yaw
		end

		if hardSnapped then flushPoseQueue() end

		state.velocity = snap.velocity
		state.onGround = snap.onGround
		state.drift = snap.drift
		state.velDirAngle = snap.velDirAngle
		state.boostTimer = snap.boostRemaining
		if state.boostTimer <= 0 then
			state.boostMagnitude = 0
		elseif state.boostMagnitude <= 0 and snapshotBoostMagnitudeFallback > 0 then
			state.boostMagnitude = snapshotBoostMagnitudeFallback
		end
		state.surfaceName = snap.surfaceName
		state.verticalVel = snap.verticalVel
		state.airHorizontalVel = snap.airHorizontalVel
		state.lastGroundNormal = snap.onGround and snap.lastGroundNormal or Vector3.yAxis
		state.groundYBias = 0
		state.sustainTimer = snap.sustainTimer
		state.sustainBonus = snap.sustainBonus
	end

	local function rollbackReason(
		collided: boolean,
		posDelta: number,
		yawDelta: number,
		velDelta: number,
		velDirDelta: number,
		driftMismatch: boolean,
		groundedMismatch: boolean,
		posLimit: number,
		yawLimit: number,
		velLimit: number,
		velDirLimit: number,
		dirMeaningful: boolean,
		collisionAftershock: boolean
	): string
		local reasons = {}
		if collided then
			table.insert(reasons, "collision")
		elseif collisionAftershock then
			table.insert(reasons, "aftershock")
		end
		if posDelta >= posLimit then table.insert(reasons, "pos") end
		if yawDelta >= yawLimit then table.insert(reasons, "yaw") end
		if velDelta >= velLimit then table.insert(reasons, "vel") end
		if dirMeaningful and velDirDelta >= velDirLimit then table.insert(reasons, "dir") end
		if driftMismatch then table.insert(reasons, "drift") end
		if groundedMismatch then table.insert(reasons, "ground") end
		if #reasons == 0 then return "none" end
		return table.concat(reasons, "+")
	end

	local function onSnapshot(snap: Types.Snapshot)
		if not serverDataReceived then
			serverDataReceived = true
			applySnapFields(state, snap)
			renderOffset = Vector3.zero
			renderYawOffset = 0
			clientTick = snap.appliedClientTick
			ringClear()
			ringPush(clientTick, state, {
				tick = clientTick, steer = 0, throttle = false, brake = false, drift = false,
			})
			flushPoseQueue()
			lastProcessedServerTick = snap.tick
			lastProcessedAppliedClientTick = snap.appliedClientTick
			DebugHUD.updateNetcode(snap.stallCount, snap.clientLagOffset)
			return
		end
		
		if snap.tick <= lastProcessedServerTick then
			DebugHUD.updateNetcode(snap.stallCount, snap.clientLagOffset)
			return
		end
		
		if snap.appliedClientTick > clientTick then
			-- Snapshot from a tick we haven't simulated yet. Discard rather than
			-- corrupt the ring via stale fallback. Next snapshot or the one after
			-- will land in window.
			DebugHUD.updateNetcode(snap.stallCount, snap.clientLagOffset)
			return
		end

		lastProcessedServerTick = snap.tick
		lastProcessedAppliedClientTick = math.max(lastProcessedAppliedClientTick, snap.appliedClientTick)

		adoptServerOnlyFields(state, snap)

		if snap.stalled then
			DebugHUD.updateNetcode(snap.stallCount, snap.clientLagOffset)
			return
		end
		
		local entry = ringLookup(snap.appliedClientTick)
		if entry == nil or entry.state == nil then
			staleSnapshotCount = staleSnapshotCount + 1
			warn(string.format("[Rollback] stale snapshot: appliedClientTick=%d clientTick=%d gap=%d totalStale=%d",
				snap.appliedClientTick, clientTick, clientTick - snap.appliedClientTick, staleSnapshotCount))
			applyStaleFallback(snap)
			DebugHUD.updateStale(staleSnapshotCount)
			DebugHUD.updateNetcode(snap.stallCount, snap.clientLagOffset)
			return
		end

		local entryState = entry.state :: Types.KartState
		local posDelta = (entryState.position - snap.position).Magnitude
		local yawDelta = math.abs(((entryState.yaw - snap.yaw + math.pi) % (math.pi * 2)) - math.pi)
		local velDelta = math.abs(entryState.velocity - snap.velocity)
		local velDirDelta = math.abs(((entryState.velDirAngle - snap.velDirAngle + math.pi) % (math.pi * 2)) - math.pi)
		local driftMismatch = entryState.drift ~= snap.drift
		local groundedMismatch = entryState.onGround ~= snap.onGround
		local collisionAftershock = snap.collidedThisTick or slowDecayTicksRemaining > 0
		local posLimit = if collisionAftershock then COLLISION_AFTERSHOCK_IGNORE_POS else ROLLBACK_IGNORE_POS
		local yawLimit = if collisionAftershock then COLLISION_AFTERSHOCK_IGNORE_YAW else ROLLBACK_IGNORE_YAW
		local velLimit = if collisionAftershock then COLLISION_AFTERSHOCK_IGNORE_VEL else ROLLBACK_IGNORE_VEL
		local velDirLimit = if collisionAftershock then COLLISION_AFTERSHOCK_IGNORE_VELDIR else ROLLBACK_IGNORE_VELDIR
		local dirSpeed = math.max(math.abs(entryState.velocity), math.abs(snap.velocity))
		local dirMeaningful = dirSpeed >= VELDIR_ROLLBACK_MIN_SPEED
		local transformMismatch = posDelta >= posLimit or yawDelta >= yawLimit
		local simStateMismatch = driftMismatch or groundedMismatch
		local velocityMismatch = velDelta >= velLimit or (dirMeaningful and velDirDelta >= velDirLimit)
		local needsRollback = transformMismatch or simStateMismatch or velocityMismatch
		local replayDepth = clientTick - snap.appliedClientTick
		local rbReason = rollbackReason(snap.collidedThisTick, posDelta, yawDelta, velDelta, velDirDelta, driftMismatch, groundedMismatch, posLimit, yawLimit, velLimit, velDirLimit, dirMeaningful, collisionAftershock)

		if snap.collidedThisTick then
			slowDecayTicksRemaining = FORCE_SYNC_TICKS + math.max(SLOW_DECAY_TICKS, stats.BounceStunTicks + 60)
			if needsRollback then
				forceSyncTicksRemaining = FORCE_SYNC_TICKS
			end
		end

		if DEBUG_DIVERGE_LOG then
			print(string.format("[DIVERGE] posDelta=%.3f yawDelta=%.4f velDelta=%.2f velDirDelta=%.4f driftMismatch=%s groundedMismatch=%s collided=%s cTick=%d sTick=%d appT=%d off=%d stalls=%d",
				posDelta, yawDelta, velDelta, velDirDelta, tostring(driftMismatch), tostring(groundedMismatch), tostring(snap.collidedThisTick),
				clientTick, snap.tick, snap.appliedClientTick, snap.clientLagOffset, snap.stallCount))
		end
		
		if forceSyncTicksRemaining > 0 then
			local priorPos = state.position
			local priorYaw = state.yaw

			applySnapFields(entryState, snap)
			replayForward(snap.appliedClientTick + 1, clientTick)

			local final = ringLookup(clientTick)
			if final ~= nil and final.state ~= nil then
				copyStateInto(state, final.state :: Types.KartState)
			end

			local hardSnapped = posDelta >= POS_HARD_SNAP or yawDelta >= YAW_HARD_SNAP
			local visibleDelta = priorPos - state.position
			if hardSnapped or visibleDelta.Magnitude > POS_HARD_SNAP then
				renderOffset = Vector3.zero
				hardSnapped = true
			else
				renderOffset = renderOffset + visibleDelta
			end

			local visibleYawDelta = ((priorYaw - state.yaw + math.pi) % (math.pi * 2)) - math.pi
			if hardSnapped or math.abs(visibleYawDelta) > YAW_HARD_SNAP then
				renderYawOffset = 0
				hardSnapped = true
			else
				renderYawOffset = renderYawOffset + visibleYawDelta
			end
			if hardSnapped then flushPoseQueue() end

			forceSyncTicksRemaining = 0
			rollbackFiredCount = rollbackFiredCount + 1
			DebugHUD.updateRollbacks(rollbackFiredCount)
			DebugHUD.updateRollbackInfo(rbReason, replayDepth, posDelta, velDelta, velDirDelta)
			DebugHUD.updateNetcode(snap.stallCount, snap.clientLagOffset)
			return
		end

		if not needsRollback then
			DebugHUD.updateNetcode(snap.stallCount, snap.clientLagOffset)
			return
		end

		local priorPos = state.position
		local priorYaw = state.yaw

		applySnapFields(entryState, snap)
		replayForward(snap.appliedClientTick + 1, clientTick)

		local final = ringLookup(clientTick)
		if final ~= nil and final.state ~= nil then
			copyStateInto(state, final.state :: Types.KartState)
		end

		local hardSnapped = posDelta >= POS_HARD_SNAP or yawDelta >= YAW_HARD_SNAP

		local visibleDelta = priorPos - state.position
		if hardSnapped or visibleDelta.Magnitude > POS_HARD_SNAP then
			renderOffset = Vector3.zero
			hardSnapped = true
		else
			renderOffset = renderOffset + visibleDelta
		end

		local visibleYawDelta = ((priorYaw - state.yaw + math.pi) % (math.pi * 2)) - math.pi
		if hardSnapped or math.abs(visibleYawDelta) > YAW_HARD_SNAP then
			renderYawOffset = 0
			hardSnapped = true
		else
			renderYawOffset = renderYawOffset + visibleYawDelta
		end

		if hardSnapped then flushPoseQueue() end

		rollbackFiredCount = rollbackFiredCount + 1
		DebugHUD.updateRollbacks(rollbackFiredCount)
		DebugHUD.updateRollbackInfo(rbReason, replayDepth, posDelta, velDelta, velDirDelta)
		DebugHUD.updateNetcode(snap.stallCount, snap.clientLagOffset)
	end

	local function fixedStep()
		clientTick = clientTick + 1
		local input = InputGather.snapshot()
		input.tick = clientTick
		latestInput = input

		local now = os.clock()
		local meaningfulInput = inputIsMeaningful(input)
		if meaningfulInput or math.abs(state.velocity) > INACTIVITY.LowSpeed then
			lastActivityAt = now
			if predictionInactive then
				predictionInactive = false
				renderOffset = Vector3.zero
				renderYawOffset = 0
				ringClear()
				flushPoseQueue()
			end
		elseif not predictionInactive and now - lastActivityAt >= INACTIVITY.TimeoutSeconds then
			predictionInactive = true
			renderOffset = Vector3.zero
			renderYawOffset = 0
			ringClear()
			flushPoseQueue()
		end

		if serverDataReceived and (not predictionInactive or meaningfulInput) then
			ZapClient.KartInput.Fire({
				Tick = input.tick,
				Steer = input.steer,
				Throttle = input.throttle,
				Brake = input.brake,
				Drift = input.drift,
			})
		end

		if predictionInactive then
			DebugHUD.update(state)
			return
		end

		Wallcast.setCurrentKart(rootPart, overlapProbe)
		capturePreTickContacts()
		Tick.run(state, input, world, stats)

		if groundDebugEnabled() and clientTick % 15 == 0 then
			local pivot = kartModel:GetPivot()
			print(string.format(
				"[KART-VIS] tick=%d stateY=%.3f rootY=%.3f pivotY=%.3f renderOffsetY=%.3f bias=%.3f onGround=%s vY=%.3f normalY=%.3f",
				clientTick,
				state.position.Y,
				rootPart.Position.Y,
				pivot.Position.Y,
				renderOffset.Y,
				state.groundYBias,
				tostring(state.onGround),
				state.verticalVel,
				state.lastGroundNormal.Y
			))
		end

		if forceSyncTicksRemaining > 0 then
			forceSyncTicksRemaining -= 1
		end
		if slowDecayTicksRemaining > 0 then
			slowDecayTicksRemaining -= 1
		end
		
		ringPush(clientTick, state, input)

		if renderOffset.Magnitude > 1e-3 or math.abs(renderYawOffset) > 1e-4 then
			local tau = if slowDecayTicksRemaining > 0 then RENDER_OFFSET_TAU_SLOW else RENDER_OFFSET_TAU
			local alpha = 1 - math.exp(-stats.FixedDt / tau)
			renderOffset = renderOffset * (1 - alpha)
			renderYawOffset = renderYawOffset * (1 - alpha)
			if renderOffset.Magnitude < 1e-3 then renderOffset = Vector3.zero end
			if math.abs(renderYawOffset) < 1e-4 then renderYawOffset = 0 end
		end

		captureVisualPose()
		DebugHUD.update(state)
		
		--if clientTick % 60 == 0 then
		--	print(string.format("[CLIENT-SIM] tick=%d pos=(%.2f,%.2f,%.2f) yaw=%.3f vel=%.1f drift=%s onGround=%s",
		--		clientTick, state.position.X, state.position.Y, state.position.Z,
		--		state.yaw, state.velocity, tostring(state.drift), tostring(state.onGround)))
		--end
	end

	flushPoseQueue()

	viewTrove:BindToRenderStep(poseBindName, Enum.RenderPriority.Camera.Value - 2, function()
		if not kartModel.Parent then return end
		if #poseQueue < 2 then return end

		local INTERP_LATENCY = stats.FixedDt

		local now = os.clock()
		if not renderTimeInitialized then
			renderTime = poseQueue[#poseQueue].simTime - INTERP_LATENCY
			lastRenderClock = now
			renderTimeInitialized = true
		end

		renderTime = renderTime + (now - lastRenderClock)
		lastRenderClock = now

		local maxRenderTime = poseQueue[#poseQueue].simTime - INTERP_LATENCY
		if renderTime > maxRenderTime then renderTime = maxRenderTime end

		local before, after = poseQueue[1], poseQueue[2]
		for i = 1, #poseQueue - 1 do
			if poseQueue[i].simTime <= renderTime and renderTime <= poseQueue[i + 1].simTime then
				before, after = poseQueue[i], poseQueue[i + 1]
				break
			end
		end

		local span = after.simTime - before.simTime
		local alpha = if span > 0 then math.clamp((renderTime - before.simTime) / span, 0, 1) else 0
		local pos = before.pos:Lerp(after.pos, alpha)
		local yaw = before.yaw + MathUtil.shortestArcDelta(after.yaw, before.yaw) * alpha
		kartModel:PivotTo(CFrame.new(pos) * CFrame.fromOrientation(0, yaw, 0))
		syncLocalCharacterToSeat()
	end)

	local getInput = function() return latestInput end
	local wheelHandle = WheelAnimator.attach(kartModel, state, getInput, stats)
	local tiltHandle = ChassisTilt.attach(kartModel, state)
	local fxHandle = KartFX.attach(kartModel, state, getInput)
	KartCamera.start(kartModel, state, stats)
	viewTrove:Add(function() wheelHandle.detach() end)
	viewTrove:Add(function() tiltHandle.detach() end)
	viewTrove:Add(function() fxHandle.detach() end)
	viewTrove:Add(function() KartCamera.stop() end)

	InputGather.coinDeltaCallback = function(delta)
		ZapClient.KartCoinDelta.Fire(delta)
	end
	viewTrove:Add(function() InputGather.coinDeltaCallback = nil end)

	InputGather.unstuckCallback = function()
		ZapClient.KartUnstuckRequest.Fire(true)
	end
	viewTrove:Add(function() InputGather.unstuckCallback = nil end)
	viewTrove:Add(ZapClient.KartUnstuckResult.SetCallback(showUnstuckResult))

	viewTrove:Connect(RunService.Heartbeat, function(dt)
		accumulator = accumulator + dt
		if accumulator > MAX_ACCUMULATOR then accumulator = MAX_ACCUMULATOR end
		while accumulator >= stats.FixedDt do
			accumulator = accumulator - stats.FixedDt
			fixedStep()
		end
	end)

	local detached = false
	local function detach()
		if detached then return end
		detached = true
		viewTrove:Clean()
	end

	return { onSnapshot = onSnapshot, detach = detach }
end

return OwnKartView
