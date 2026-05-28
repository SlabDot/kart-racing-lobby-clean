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
local InputGather = require(script.Parent:WaitForChild("InputGather"))

local KartCamera = {}

local DEBUG_CAMERA_LOG = false

-- visual tunables. Tuned to feel like MK8DX's default chase: low seat,
-- tight yaw lock, exaggerated drift outside-shift, predictive peek into
-- the turn from steering input, punchy speed/boost FOV.
local TUNE = table.freeze({
	IDLE_DIST = 12,
	TOP_DIST = 15,
	BOOST_DIST_BONUS = 3,

	IDLE_HEIGHT = 7.5,
	TOP_HEIGHT = 9.5,

	LOOK_AHEAD = 12,
	LOOK_DOWN_OFFSET = 0.5,

	IDLE_FOV = 70,
	TOP_FOV = 82,
	BOOST_FOV_PEAK = 10,

	DRIFT_LATERAL = 3.0,
	STEER_LATERAL = 0.6,
	STEER_LOOK_AHEAD_BIAS = 3.0,

	-- Banking: subtle steer bank, moderate drift bank. Both scaled by
	-- speed in the step so low-speed wiggles don't tip the horizon.
	STEER_ROLL = math.rad(3),
	DRIFT_ROLL = math.rad(8),
	ROLL_TAU = 0.18,

	-- Pitch follow: when on a ramp the kart's vertical velocity tilts
	-- the camera up/down, so jumps feel like you're looking up the
	-- launch and landings feel like the world drops back in.
	PITCH_FROM_VVEL = 0.012,
	MAX_PITCH = math.rad(22),
	MIN_PITCH = math.rad(-18),
	PITCH_TAU = 0.18,

	-- Landing punch: small downward camera dip on touchdown so impact
	-- registers. Decays out with HEIGHT_TAU.
	LAND_DIP = 1.2,
	LAND_TRIGGER_VVEL = -25,

	-- Tighter follow: lower taus = camera tracks the kart more closely.
	-- Was previously trailing by too much; user reported "camera lags too
	-- much behind". These values keep things smooth without feeling like
	-- the camera is on a rubber band.
	YAW_TAU = 0.08,
	LATERAL_TAU = 0.12,
	STEER_TAU = 0.12,
	DIST_TAU = 0.15,
	HEIGHT_TAU = 0.10,
	FOV_TAU = 0.15,
	BOOST_FOV_ATTACK_TAU = 0.06,
	BOOST_FOV_DECAY_TAU = 0.30,
	AIR_Y_TAU = 0.50,
	GROUND_Y_TAU = 0.08,
	-- VVEL smoothing kept (filters bump-induced single-tick spikes) but
	-- short enough that real ramps still pitch the camera promptly.
	VVEL_TAU = 0.10,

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
local smSteer = 0
local smRoll = 0
local smPitch = 0
local smLandDip = 0
local smVerticalVel = 0
local prevAirborne = false
local lastKartPos = Vector3.zero
local initialized = false

local function readSteerInput(): number
	-- Live keyboard intent, not the integrator's smoothed value. Camera
	-- needs to peek into the turn the instant the player presses A/D.
	local snap = InputGather.snapshot()
	return math.clamp(snap.steer, -1, 1)
end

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
	local steerInput = readSteerInput()
	local targetLateral
	if drifting then
		-- Camera swings to the OUTSIDE of the drift (opposite the slip)
		-- so the player sees where they're sliding toward — MK8DX feel.
		local slip = MathUtil.shortestArcDelta(s.yaw, s.velDirAngle)
		local slipRatio = math.clamp(slip / stats.DriftMaxSlipAngle, -1, 1)
		targetLateral = -slipRatio * TUNE.DRIFT_LATERAL
	else
		-- While just turning, shift slightly into the turn to peek around
		-- the corner. Scales with speed so low-speed wiggles don't slosh
		-- the camera.
		targetLateral = steerInput * TUNE.STEER_LATERAL * speedNorm
	end
	local targetAnchorY = kartPos.Y

	-- Roll into the turn. Drift dominates; pure steer adds a faint bank.
	local rollSign = if drifting
		then -math.sign(MathUtil.shortestArcDelta(s.yaw, s.velDirAngle))
		else -steerInput
	local rollMagnitude = if drifting then TUNE.DRIFT_ROLL else TUNE.STEER_ROLL * speedNorm
	local targetRoll = rollSign * rollMagnitude

	-- Pitch from vertical velocity. Going up a ramp (vvel > 0) tilts the
	-- camera up; falling tilts it down. Smooth the vvel signal first so
	-- single-tick spikes from small surface bumps don't pitch the camera —
	-- only sustained vertical motion (real ramps / jumps) registers.
	smVerticalVel = smVerticalVel + (s.verticalVel - smVerticalVel) * alpha(dt, TUNE.VVEL_TAU)
	local targetPitch = math.clamp(smVerticalVel * TUNE.PITCH_FROM_VVEL, TUNE.MIN_PITCH, TUNE.MAX_PITCH)

	-- Landing punch: kart was airborne with downward velocity, now grounded.
	local justLanded = prevAirborne and (not airborne) and (s.verticalVel <= TUNE.LAND_TRIGGER_VVEL)
	prevAirborne = airborne

	if needsSnap then
		smYaw = kartYaw
		smDist = targetDist
		smHeight = targetHeight
		smFov = targetFov
		smBoostFov = targetBoostFov
		smLateral = targetLateral
		smAnchorY = targetAnchorY
		smSteer = steerInput
		smRoll = targetRoll
		smPitch = targetPitch
		smLandDip = 0
		smVerticalVel = s.verticalVel
		initialized = true
	else
		-- Ability-driven floats (Jump, BalloonBoost) flag the camera to
		-- follow altitude tightly. Without this, the airborne Y-hold
		-- meant for ramp hops leaves the camera grounded while the kart
		-- sails overhead.
		local followAir = s.cameraFollowAirUntil ~= nil and os.clock() < s.cameraFollowAirUntil
		local yTau = if airborne and not followAir then TUNE.AIR_Y_TAU else TUNE.GROUND_Y_TAU
		local boostFovTau = if (boosting and smBoostFov < targetBoostFov) then TUNE.BOOST_FOV_ATTACK_TAU else TUNE.BOOST_FOV_DECAY_TAU

		smYaw = smYaw + MathUtil.shortestArcDelta(kartYaw, smYaw) * alpha(dt, TUNE.YAW_TAU)
		smDist = smDist + (targetDist - smDist) * alpha(dt, TUNE.DIST_TAU)
		smHeight = smHeight + (targetHeight - smHeight) * alpha(dt, TUNE.HEIGHT_TAU)
		smFov = smFov + (targetFov - smFov) * alpha(dt, TUNE.FOV_TAU)
		smLateral = smLateral + (targetLateral - smLateral) * alpha(dt, TUNE.LATERAL_TAU)
		smAnchorY = smAnchorY + (targetAnchorY - smAnchorY) * alpha(dt, yTau)
		smBoostFov = smBoostFov + (targetBoostFov - smBoostFov) * alpha(dt, boostFovTau)
		smSteer = smSteer + (steerInput - smSteer) * alpha(dt, TUNE.STEER_TAU)
		smRoll = smRoll + (targetRoll - smRoll) * alpha(dt, TUNE.ROLL_TAU)
		smPitch = smPitch + (targetPitch - smPitch) * alpha(dt, TUNE.PITCH_TAU)
		if justLanded then
			smLandDip = TUNE.LAND_DIP
		end
		smLandDip = smLandDip + (0 - smLandDip) * alpha(dt, TUNE.HEIGHT_TAU)
	end

	-- Kart Body's visual front is its local -X (per Integrator.forwardFromYaw),
	-- not the standard Roblox -Z LookVector. Do not "fix" to (-sin, 0, -cos).
	local forwardDir = Vector3.new(-math.cos(smYaw), 0, math.sin(smYaw))
	local rightDir = Vector3.new(-forwardDir.Z, 0, forwardDir.X)
	local anchorPos = Vector3.new(kartPos.X, smAnchorY, kartPos.Z)
	local cameraPos = anchorPos - forwardDir * smDist + Vector3.yAxis * (smHeight - smLandDip) + rightDir * smLateral
	local lookAt = anchorPos
		+ forwardDir * TUNE.LOOK_AHEAD
		+ rightDir * (smSteer * TUNE.STEER_LOOK_AHEAD_BIAS * speedNorm)
		- Vector3.yAxis * TUNE.LOOK_DOWN_OFFSET
		+ Vector3.yAxis * (smPitch * TUNE.LOOK_AHEAD)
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

	-- Bake roll around the camera's own forward axis so banking tips the
	-- horizon without disturbing the look direction.
	cam.CFrame = CFrame.lookAt(cameraPos, finalLookAt) * CFrame.fromAxisAngle(Vector3.zAxis, smRoll)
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
