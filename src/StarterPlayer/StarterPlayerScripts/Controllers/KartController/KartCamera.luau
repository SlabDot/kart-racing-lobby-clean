--!strict
--@title: KartCamera
--@author: wharkk
--@date: 04/29/26
--[[@description:
	Custom MK8DX-style chase camera. Driver-side, no replication.

	Bound via BindToRenderStep at Camera priority. Reads the live
	KartState reference and the kart model's rendered pivot every
	render frame. Writes Camera.CFrame and Camera.FieldOfView. Sets
	CameraType = Scriptable on start; restores Custom on stop and
	resets CameraSubject to the local player's Humanoid.

	Anchor source is kartModel:GetPivot(), not state.position/yaw.
	The visible kart pose is the interpolated pose written by
	KartController's RenderStep handler at Camera.Value - 2 (which
	lerps between prev/curr fixedStep poses based on time-since-
	last-fixedStep), then re-pivoted with tilt by ChassisTilt at
	Camera.Value - 1. Reading the pivot keeps the camera locked to
	whatever the player actually sees, including any rollback
	reconciliation offsets baked into the pose.

	All smoothing uses dt-based exponential lerp:
		alpha = 1 - exp(-dt / tau)
		scalar += (target - scalar) * alpha
	Per-channel time constants tuned for: yaw lag ~150ms, airborne Y
	hold ~600ms, boost FOV fast attack ~60ms, slow ~300ms decay.

	Speed channel and boost channel are independent. speedNorm clamps
	at 1.0; boost adds an additive distance bump and a separate FOV
	spike that stacks on top of the speed-driven FOV.

	Airborne altitude hold: smAnchorY lerps toward kart Y with the
	long tau while not state.onGround, short tau while grounded. The
	kart leaps in the frame on ramps and falls back down without
	dragging the camera vertically.

	Drift framing: while state.drift is true, lateral target is
	slipRatio * DRIFT_LATERAL studs along the camera's right vector,
	where slipRatio = (yaw - velDirAngle) / DriftMaxSlipAngle clamped
	to [-1, 1]. Camera shifts proportionally to slip depth toward the
	side the kart is sliding on. Same time constant as yaw.

	Teleport reset: a single-frame pivot delta larger than
	TELEPORT_THRESHOLD hard-resets every smoothed scalar to its
	current target. Covers fall-out respawns and any controller-side
	hard-snap reconciliation without easing across the gap.

	On character respawn, Roblox flips CameraType back to Custom and
	resets the subject; the local CharacterAdded handler re-asserts
	Scriptable and forces the next step to snap so the camera doesn't
	ease through the spawn-frame transient.

	dt is clamped at math.max(0, dt) at the top of the step. The
	exp lerp formula is mathematically safe at dt = 0 (alpha = 0,
	scalars unchanged) since tau is a frozen non-zero constant; the
	clamp is defense-in-depth against any future engine quirk.

	stats is passed in by KartController at start(). Only two fields
	are read: BaseTopSpeed (for speedNorm normalization) and
	DriftMaxSlipAngle (for slipRatio normalization).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))
local CameraFreeLook = require(script.Parent:WaitForChild("CameraFreeLook"))

local KartCamera = {}

local DEBUG_CAMERA_LOG = false

-- visual tunables
local TUNE = table.freeze({
	IDLE_DIST = 14,
	TOP_DIST = 18,
	BOOST_DIST_BONUS = 4,

	IDLE_HEIGHT = 10,
	TOP_HEIGHT = 14,

	LOOK_AHEAD = 18,
	LOOK_DOWN_OFFSET = 1.5,

	IDLE_FOV = 65,
	TOP_FOV = 67,
	BOOST_FOV_PEAK = 8,

	DRIFT_LATERAL = 1.0,

	YAW_TAU = 0.15,
	LATERAL_TAU = 0.15,
	DIST_TAU = 0.20,
	HEIGHT_TAU = 0.20,
	FOV_TAU = 0.20,
	BOOST_FOV_ATTACK_TAU = 0.06,
	BOOST_FOV_DECAY_TAU = 0.30,
	AIR_Y_TAU = 0.60,
	GROUND_Y_TAU = 0.10,

	TELEPORT_THRESHOLD = 30,
})

local BIND_NAME = "KartCameraStep"

local kartModel: Model? = nil
local stateRef: Types.KartState? = nil
local statsRef: KartConfigs.Stats? = nil
local respawnConn: RBXScriptConnection? = nil
local savedCameraType: Enum.CameraType? = nil
local freeLook: CameraFreeLook.Handle? = nil
local bound = false

local smYaw = 0
local prevSmYaw = 0
local smDist = 0
local smHeight = 0
local smLateral = 0
local smFov = 0
local smBoostFov = 0
local smAnchorY = 0
local lastKartPos = Vector3.zero
local initialized = false

local function alpha(dt: number, tau: number): number
	return 1 - math.exp(-dt / tau)
end

local function findCameraFocusAttachment(model: Model): Attachment?
	local focus = model:FindFirstChild("CameraFocus", true)
		or model:FindFirstChild("CameraFocusAttachment", true)
		or model:FindFirstChild("FocusAttachment", true)
	if focus and focus:IsA("Attachment") then
		return focus
	end
	return nil
end

local function findDriverSeat(model: Model): BasePart?
	local seat = model:FindFirstChild("DriverSeat", true)
	if seat and seat:IsA("BasePart") then
		return seat
	end
	return model:FindFirstChildWhichIsA("VehicleSeat", true)
end

local function resolveOrbitFocus(fallbackPosition: Vector3): Vector3
	local model = kartModel
	local stats = statsRef
	if not model or not model.Parent then
		return fallbackPosition
	end

	local focusAttachment = findCameraFocusAttachment(model)
	if focusAttachment then
		return focusAttachment.WorldPosition
	end

	local primary = model.PrimaryPart
	if primary and primary.Parent then
		if stats then
			return primary.CFrame:PointToWorldSpace(stats.KartCenter)
		end
		return primary.Position
	end

	local driverSeat = findDriverSeat(model)
	if driverSeat then
		return driverSeat.Position
	end

	return model:GetPivot().Position
end

local function readKartPose(): (Vector3, number)
	local m = kartModel :: Model
	local pivot = m:GetPivot()
	local _, kartYaw, _ = pivot:ToOrientation()
	return pivot.Position, kartYaw
end

local function step(dt: number)
	dt = math.max(0, dt)
	local s = stateRef
	local m = kartModel
	local stats = statsRef
	if not s or not m or not m.Parent or not stats then return end

	local cam = Workspace.CurrentCamera
	if not cam then return end

	local kartPos, kartYaw = readKartPose()

	local needsSnap = (not initialized) or ((kartPos - lastKartPos).Magnitude > TUNE.TELEPORT_THRESHOLD)
	lastKartPos = kartPos

	local speedNorm = math.clamp(math.abs(s.velocity) / stats.BaseTopSpeed, 0, 1)
	local boosting = s.boostTimer > 0
	local drifting = s.drift
	local airborne = not s.onGround

	local targetDist = TUNE.IDLE_DIST + (TUNE.TOP_DIST - TUNE.IDLE_DIST) * speedNorm + (if boosting then TUNE.BOOST_DIST_BONUS else 0)
	local targetHeight = TUNE.IDLE_HEIGHT + (TUNE.TOP_HEIGHT - TUNE.IDLE_HEIGHT) * speedNorm
	local targetFov = TUNE.IDLE_FOV + (TUNE.TOP_FOV - TUNE.IDLE_FOV) * speedNorm
	local targetBoostFov = if boosting then TUNE.BOOST_FOV_PEAK else 0
	local targetLateral
	if drifting then
		local slip = MathUtil.shortestArcDelta(s.yaw, s.velDirAngle)
		local slipRatio = math.clamp(slip / stats.DriftMaxSlipAngle, -1, 1)
		targetLateral = slipRatio * TUNE.DRIFT_LATERAL
	else
		targetLateral = 0
	end
	local targetAnchorY = kartPos.Y

	if needsSnap then
		smYaw = kartYaw
		smDist = targetDist
		smHeight = targetHeight
		smFov = targetFov
		smBoostFov = targetBoostFov
		smLateral = targetLateral
		smAnchorY = targetAnchorY
		initialized = true
	else
		local yTau = if airborne then TUNE.AIR_Y_TAU else TUNE.GROUND_Y_TAU
		local boostFovTau = if (boosting and smBoostFov < targetBoostFov) then TUNE.BOOST_FOV_ATTACK_TAU else TUNE.BOOST_FOV_DECAY_TAU

		smYaw = smYaw + MathUtil.shortestArcDelta(kartYaw, smYaw) * alpha(dt, TUNE.YAW_TAU)
		smDist = smDist + (targetDist - smDist) * alpha(dt, TUNE.DIST_TAU)
		smHeight = smHeight + (targetHeight - smHeight) * alpha(dt, TUNE.HEIGHT_TAU)
		smFov = smFov + (targetFov - smFov) * alpha(dt, TUNE.FOV_TAU)
		smLateral = smLateral + (targetLateral - smLateral) * alpha(dt, TUNE.LATERAL_TAU)
		smAnchorY = smAnchorY + (targetAnchorY - smAnchorY) * alpha(dt, yTau)
		smBoostFov = smBoostFov + (targetBoostFov - smBoostFov) * alpha(dt, boostFovTau)
	end

	-- Kart Body's visual front is its local -X (per Integrator.forwardFromYaw),
	-- not the standard Roblox -Z LookVector. Do not "fix" to (-sin, 0, -cos).
	local forwardDir = Vector3.new(-math.cos(smYaw), 0, math.sin(smYaw))
	local rightDir = Vector3.new(-forwardDir.Z, 0, forwardDir.X)
	local anchorPos = Vector3.new(kartPos.X, smAnchorY, kartPos.Z)
	local cameraPos = anchorPos - forwardDir * smDist + Vector3.yAxis * smHeight + rightDir * smLateral
	local lookAt = anchorPos + forwardDir * TUNE.LOOK_AHEAD - Vector3.yAxis * TUNE.LOOK_DOWN_OFFSET
	local orbitFocus = resolveOrbitFocus(anchorPos)
	local fl = freeLook
	local flBlend = 0
	if fl then
		fl.step(dt)
		flBlend = fl.blend()
		if flBlend > 0 then
			cameraPos = fl.applyOffset(cameraPos, orbitFocus, rightDir)
		end
	end
	local finalLookAt = lookAt:Lerp(orbitFocus, flBlend)

	if DEBUG_CAMERA_LOG then
		print(string.format("[CAMERA] kartYaw=%.4f camYaw=%.4f camYawDelta=%.4f kartPos=(%.2f,%.2f,%.2f) camPos=(%.2f,%.2f,%.2f)",
			kartYaw, smYaw, smYaw - prevSmYaw,
			kartPos.X, kartPos.Y, kartPos.Z,
			cameraPos.X, cameraPos.Y, cameraPos.Z))
	end
	prevSmYaw = smYaw

	cam.CFrame = CFrame.lookAt(cameraPos, finalLookAt)
	cam.FieldOfView = smFov + smBoostFov
end

local function onCharacterAdded()
	local cam = Workspace.CurrentCamera
	if cam then
		cam.CameraType = Enum.CameraType.Scriptable
	end
	if freeLook then
		freeLook.detach()
		freeLook = CameraFreeLook.attach()
	end
	initialized = false
end

function KartCamera.start(model: Model, state: Types.KartState, stats: KartConfigs.Stats)
	if bound then
		KartCamera.stop()
	end

	kartModel = model
	stateRef = state
	statsRef = stats
	initialized = false
	lastKartPos = Vector3.zero
	prevSmYaw = 0

	local cam = Workspace.CurrentCamera
	if cam then
		savedCameraType = cam.CameraType
		cam.CameraType = Enum.CameraType.Scriptable
	end

	local localPlayer = Players.LocalPlayer
	if localPlayer then
		respawnConn = localPlayer.CharacterAdded:Connect(onCharacterAdded)
	end
	freeLook = CameraFreeLook.attach()

	RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Camera.Value, step)
	bound = true
end

function KartCamera.stop()
	if bound then
		RunService:UnbindFromRenderStep(BIND_NAME)
		bound = false
	end

	if freeLook then
		freeLook.detach()
		freeLook = nil
	end

	if respawnConn then
		respawnConn:Disconnect()
		respawnConn = nil
	end

	local cam = Workspace.CurrentCamera
	if cam then
		cam.CameraType = savedCameraType or Enum.CameraType.Custom
		local localPlayer = Players.LocalPlayer
		local character = localPlayer and localPlayer.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		cam.CameraSubject = humanoid
	end

	savedCameraType = nil
	kartModel = nil
	stateRef = nil
	statsRef = nil
	initialized = false
end

return KartCamera
