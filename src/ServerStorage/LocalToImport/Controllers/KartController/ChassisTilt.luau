--!strict
--@title: ChassisTilt
--@author: wharkk
--@date: 04/29/26
--[[@description:
	Driver-side chassis pitch/roll matching the surface normal under
	the kart. Cosmetic only, no replication; the integrator and the
	snapshot pipeline are untouched.

	Bound on RenderStepped at Camera.Value - 1 so the tilt is realised
	after KartController's KartInterpolatePose binding (Camera.Value
	- 2) writes the interpolated yaw-only pivot and before KartCamera
	samples GetPivot at Camera.Value.

	Tilt is composed via Body.PivotOffset rather than by overwriting
	the model pivot. KartInterpolatePose writes yaw-only each render
	frame (lerping between prev/curr fixedStep poses). ChassisTilt
	sets PivotOffset = tilt:Inverse() each render frame and re-calls
	PivotTo on the model so the new offset is realised on the same
	frame. Net effect:
	  Body.CFrame      = yaw_only * tilt
	  Model:GetPivot() = yaw_only (tilt cancelled by PivotOffset:Inverse)
	so KartCamera's yaw extraction via ToOrientation stays clean and
	wheels follow Body via Motor6D automatically.

	Local axis convention. The kart's visual forward is local -X
	(matches Integrator.forwardFromYaw and KartCamera). Therefore
	rotation around local X is roll (front-back axis) and rotation
	around local Z is pitch (left-right axis). The composed CFrame
	below is CFrame.Angles(tiltX, 0, tiltZ) where tiltX is roll and
	tiltZ is pitch, NOT the standard CFrame.Angles(pitch, _, roll)
	pairing. Until the kart Body is re-authored to standard -Z
	forward, this convention propagates to every new module.

	Sign derivation, kart at yaw 0 (forward = -X, up = +Y, right = -Z):
	  tiltZ = asin(forward dot normal). Uphill: normal tilts toward
	    +X (rear), forward dot normal is negative, tiltZ is negative.
	    Right-hand rule around +Z rotates +X toward +Y, so a negative
	    tiltZ rotates the rear DOWN and the nose UP. Matches "nose
	    up uphill".
	  tiltX = -asin(right dot normal). Right side surface higher:
	    normal tilts toward +Z (left), right dot normal is negative,
	    tiltX is positive. Right-hand rule around +X rotates +Y
	    toward +Z, so a positive tiltX tips the chassis top toward
	    LEFT. Matches "rolls toward the downhill side" since the
	    chassis ends up matching the surface plane.

	Smoothing. Both axes exponential-lerp toward the target with
	TILT_TAU = 0.1, same pattern as WheelAnimator and KartCamera.
	Targets are clamped to MAX_TILT_RAD on each axis to defend
	against near-vertical surfaces.

	Airborne. While not state.onGround, target is 0 on both axes.
	The same TILT_TAU drives ~95% to neutral by 0.3s. lastGroundNormal
	is frozen at takeoff but irrelevant in air since we ignore it.
	On landing, state.onGround flips, the target jumps to the new
	surface decomposition, the lerp eases into it.

	A degenerate lastGroundNormal (zero vector before the first
	ground sample) is treated as +Y; both targets resolve to 0.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))

local ChassisTilt = {}

local DEBUG_TILT_LOG = false

-- visual tunables (client may retune)
local TUNE = table.freeze({
	TILT_TAU = 0.1,
	MAX_TILT_RAD = math.rad(35),
})

local BIND_NAME = "KartChassisTiltStep"

local kartModel: Model? = nil
local body: BasePart? = nil
local stateRef: Types.KartState? = nil
local bound = false

local currentTiltX = 0
local currentTiltZ = 0

local function alpha(dt: number, tau: number): number
	return 1 - math.exp(-dt / tau)
end

local function step(dt: number)
	dt = math.max(0, dt)
	local s = stateRef
	local m = kartModel
	local b = body
	if not s or not m or not m.Parent or not b then return end

	local normal = s.lastGroundNormal
	if normal.Magnitude < 1e-3 then
		normal = Vector3.yAxis
	end

	local forwardWorld = Vector3.new(-math.cos(s.yaw), 0, math.sin(s.yaw))
	local rightWorld = Vector3.new(-forwardWorld.Z, 0, forwardWorld.X)

	local targetTiltX: number
	local targetTiltZ: number
	if s.onGround then
		targetTiltZ = math.asin(math.clamp(forwardWorld:Dot(normal), -1, 1))
		targetTiltX = -math.asin(math.clamp(rightWorld:Dot(normal), -1, 1))
		targetTiltX = math.clamp(targetTiltX, -TUNE.MAX_TILT_RAD, TUNE.MAX_TILT_RAD)
		targetTiltZ = math.clamp(targetTiltZ, -TUNE.MAX_TILT_RAD, TUNE.MAX_TILT_RAD)
	else
		targetTiltX = 0
		targetTiltZ = 0
	end

	local a = alpha(dt, TUNE.TILT_TAU)
	currentTiltX = currentTiltX + (targetTiltX - currentTiltX) * a
	currentTiltZ = currentTiltZ + (targetTiltZ - currentTiltZ) * a

	if DEBUG_TILT_LOG then
		print(string.format("[TILT] tiltX=%.4f tiltZ=%.4f rotMag=%.4f onGround=%s",
			currentTiltX, currentTiltZ,
			math.sqrt(currentTiltX * currentTiltX + currentTiltZ * currentTiltZ),
			tostring(s.onGround)))
	end

	local currentPivot = m:GetPivot()
	b.PivotOffset = CFrame.Angles(currentTiltX, 0, currentTiltZ):Inverse()
	m:PivotTo(currentPivot)
end

function ChassisTilt.start(model: Model, state: Types.KartState)
	if bound then
		ChassisTilt.stop()
	end

	kartModel = model
	stateRef = state
	body = model:FindFirstChild("Body") :: BasePart?
	currentTiltX = 0
	currentTiltZ = 0

	if not body then
		warn("[ChassisTilt] No Body in kartModel, tilt disabled")
		return
	end

	body.PivotOffset = CFrame.identity

	RunService:BindToRenderStep(BIND_NAME, Enum.RenderPriority.Camera.Value - 1, step)
	bound = true
end

function ChassisTilt.stop()
	if bound then
		RunService:UnbindFromRenderStep(BIND_NAME)
		bound = false
	end

	if body then
		body.PivotOffset = CFrame.identity
	end

	kartModel = nil
	stateRef = nil
	body = nil
	currentTiltX = 0
	currentTiltZ = 0
end

return ChassisTilt
