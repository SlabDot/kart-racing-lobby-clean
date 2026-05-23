--!strict
--@title: RemoteKartView
--@author: wharkk
--@date: 05/10/26
--[[@description:
	Spectator-side view for someone else's kart. Snapshot driven,
	no prediction, no input gathering, no camera. Maintains a pose
	queue from the snapshot stream (~60 Hz arrivals) and lerps the
	rendered model across that queue at render-frame rate.

	State (a partial Types.KartState) is updated from every snapshot
	so the cosmetic modules (ChassisTilt, WheelAnimator, KartFX) can
	read it just like they do for the own-kart. Fields not in the
	snapshot get sane defaults at attach() and are otherwise unused.

	Steer arrives via snap.steer. We synthesize an Input struct each
	snapshot so WheelAnimator's countersteer math and KartFX's
	SideTurns gating both work without a real input gather. throttle/
	brake/drift are unknown for spectators; we leave them false. The
	cosmetic modules don't need them (they gate on state.drift, which
	is in the snapshot, not on input.drift).

	Pose queue sized to 5 frames (~250ms) with INTERP_LATENCY of
	1.5 snapshot intervals so rendering always has a future frame to
	lerp toward. Hard-snap on first snapshot or after a TELEPORT
	threshold (server moved the kart by an amount that can't be
	smoothed without obvious lag).

	No state-mutating Tick.run runs here; the rendered pose comes
	straight from the pose queue, not from a simulation. This keeps
	remote karts cheap (no per-tick raycasts, no integrator).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Tick"))
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))
local Steering = require(Kart:WaitForChild("Steering"))
local Tuning = require(Kart:WaitForChild("Tuning"))
local Types = require(Kart:WaitForChild("Types"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))

local WheelAnimator = require(script.Parent:WaitForChild("WheelAnimator"))
local ChassisTilt = require(script.Parent:WaitForChild("ChassisTilt"))
local KartFX = require(script.Parent:WaitForChild("KartFX"))

local POSE_QUEUE_MAX = 8
local TELEPORT_THRESHOLD = 30
local FULL_COSMETICS_DISTANCE = 90
local LOD_CHECK_INTERVAL = 0.25

local nextHandleId = 0

export type Handle = {
	onSnapshot: (snap: Types.Snapshot) -> (),
	detach: () -> (),
	failed: boolean?,
}

type PoseFrame = {
	simTime: number,
	pos: Vector3,
	yaw: number,
}

local RemoteKartView = {}

function RemoteKartView.attach(kartModel: Model, kartId: string): Handle
	nextHandleId = nextHandleId + 1
	local poseBindName = "RemoteKartPose_" .. nextHandleId
	
	local rootPart = kartModel:WaitForChild("Body", 30) :: BasePart?
	if not rootPart then
		warn("[RemoteKartView] Body did not replicate within timeout, attach failed")
		return { onSnapshot = function() end, detach = function() end, failed = true }
	end

	if not kartModel.PrimaryPart then
		kartModel.PrimaryPart = rootPart
	end

	local templateModel = ReplicatedStorage.KartTemplates:FindFirstChild(kartId) :: Model?
	local stats = KartConfigs.resolveForModel(kartId, templateModel or kartModel)
	local state = Tick.initialState(rootPart.CFrame, 0)
	local viewTrove = ModuleUtils.Trove.new()
	local cosmeticTrove: any? = nil
	local cosmeticsEnabled = false
	local synthInput: Types.Input = {
		tick = 0, steer = 0, throttle = false, brake = false, drift = false,
	}
	local getInput = function() return synthInput end

	local function getLocalFocusPosition(): Vector3?
		local localPlayer = Players.LocalPlayer
		local character = localPlayer and localPlayer.Character
		local hrp = character and character:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then
			return hrp.Position
		end
		local camera = workspace.CurrentCamera
		if camera then return camera.CFrame.Position end
		return nil
	end

	local function setCosmeticsEnabled(enabled: boolean)
		if cosmeticsEnabled == enabled then return end
		cosmeticsEnabled = enabled
		if not enabled then
			if cosmeticTrove then
				cosmeticTrove:Clean()
				cosmeticTrove = nil
			end
			return
		end
		local trove = viewTrove:Extend()
		cosmeticTrove = trove
		local tiltHandle = ChassisTilt.attach(kartModel, state)
		local fxHandle = KartFX.attach(kartModel, state, getInput)
		trove:Add(function() tiltHandle.detach() end)
		trove:Add(function() fxHandle.detach() end)
	end

	local function updateCosmeticLOD()
		local focus = getLocalFocusPosition()
		if not focus or not kartModel.Parent then
			setCosmeticsEnabled(false)
			return
		end
		setCosmeticsEnabled((state.position - focus).Magnitude <= FULL_COSMETICS_DISTANCE)
	end

	local poseQueue: { PoseFrame } = {}
	local renderTime = 0
	local wheelHandle = WheelAnimator.attach(kartModel, state, getInput, stats)
	viewTrove:Add(function() wheelHandle.detach() end)
	local renderTimeInitialized = false
	local lastRenderClock = 0
	local serverDataReceived = false

	local function applySnapToState(snap: Types.Snapshot)
		state.position = snap.position
		state.yaw = snap.yaw
		state.velDirAngle = snap.velDirAngle
		state.velocity = snap.velocity
		state.drift = snap.drift
		state.boostTimer = snap.boostRemaining
		state.coins = snap.coins
		state.surfaceName = snap.surfaceName
		state.verticalVel = snap.verticalVel
		state.airHorizontalVel = snap.airHorizontalVel
		state.lastGroundNormal = snap.lastGroundNormal
		state.onGround = snap.onGround
		state.sustainTimer = snap.sustainTimer
		state.sustainBonus = snap.sustainBonus
	end

	local function pushPose(simTime: number, pos: Vector3, yaw: number)
		table.insert(poseQueue, { simTime = simTime, pos = pos, yaw = yaw })
		while #poseQueue > POSE_QUEUE_MAX do
			table.remove(poseQueue, 1)
		end
	end

	local function flushPoseQueue(simTime: number, pos: Vector3, yaw: number)
		table.clear(poseQueue)
		pushPose(simTime, pos, yaw)
		renderTimeInitialized = false
	end

	local function onSnapshot(snap: Types.Snapshot)
		applySnapToState(snap)
		synthInput.steer = snap.steer

		-- Publish snap state for OwnKartView's contact prediction. SnapVelocity feeds vRelN 
		-- so it matches the server's authoritative calculation. SnapYaw + SnapYawRate keep
		-- contact OBBs off the rendered/interpolated yaw path. SnapPosition + SnapTimestamp
		-- let OwnKartView extrapolate the remote kart's current position rather than using
		-- body.Position. Without this, contact detection runs against a stale pose at high
		-- speed/drift and the bounce arrives entirely via rollback as a visible rubber-band.
		local cosA = math.cos(snap.velDirAngle)
		local sinA = math.sin(snap.velDirAngle)
		local yawRate = Steering.computeYawRate(state, synthInput, stats)
		if state.onGround then
			if state.drift then yawRate = yawRate * stats.DriftYawMultiplier end
		else
			yawRate = yawRate * stats.AirYawRateMultiplier
		end
		kartModel:SetAttribute("SnapVelocity", Vector3.new(-cosA * snap.velocity, 0, sinA * snap.velocity))
		kartModel:SetAttribute("SnapPosition", snap.position)
		kartModel:SetAttribute("SnapYaw", snap.yaw)
		kartModel:SetAttribute("SnapYawRate", yawRate)
		kartModel:SetAttribute("SnapTimestamp", os.clock())

		local simTime = snap.tick * Tuning.Net.FixedDt

		if not serverDataReceived then
			serverDataReceived = true
			flushPoseQueue(simTime, snap.position, snap.yaw)
			kartModel:PivotTo(CFrame.new(snap.position) * CFrame.fromOrientation(0, snap.yaw, 0))
			return
		end

		local lastFrame = poseQueue[#poseQueue]
		if lastFrame and (snap.position - lastFrame.pos).Magnitude > TELEPORT_THRESHOLD then
			flushPoseQueue(simTime, snap.position, snap.yaw)
			kartModel:PivotTo(CFrame.new(snap.position) * CFrame.fromOrientation(0, snap.yaw, 0))
			return
		end

		pushPose(simTime, snap.position, snap.yaw)
	end

	-- Render INTERP_LATENCY behind the latest pose. Set to one full snapshot
	-- interval: tight enough that visible lag is sub-tick, wide enough that
	-- renderTime advances across the whole inter-snapshot gap before hitting
	-- the maxRenderTime clamp. Going below 1.0 of FixedDt invites stalls under
	-- normal network jitter; the linear-lerp model has no slack below a tick.
	local INTERP_LATENCY = Tuning.Net.SnapshotEveryNTicks * Tuning.Net.FixedDt * 1.0

	viewTrove:BindToRenderStep(poseBindName, Enum.RenderPriority.Camera.Value - 2, function()
		if not kartModel.Parent then return end
		if #poseQueue < 2 then return end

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
	end)

	local lodRunning = true
	viewTrove:Add(function()
		lodRunning = false
		setCosmeticsEnabled(false)
	end)

	updateCosmeticLOD()
	task.spawn(function()
		while lodRunning and kartModel.Parent do
			updateCosmeticLOD()
			task.wait(LOD_CHECK_INTERVAL)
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

return RemoteKartView
