--!strict
--@title: ChassisTilt
--@author: wharkk
--@date: 04/29/26
--[[@description:
	Per-kart chassis pitch/roll matching the surface normal under
	the kart. Cosmetic only, no replication; the integrator and the
	snapshot pipeline are untouched.

	Bound on RenderStepped at Camera.Value - 1 so the tilt is realised
	after the kart's pose interpolation binding (Camera.Value - 2)
	writes the yaw-only pivot and before KartCamera samples the
	pivot at Camera.Value.

	Tilt is composed via Body.PivotOffset rather than by overwriting
	the model pivot. The pose interpolation binding writes yaw-only
	each render frame. ChassisTilt sets PivotOffset = tilt:Inverse()
	each render frame and re-calls PivotTo on the model so the new
	offset is realised on the same frame. Net effect:
	  Body.CFrame      = yaw_only * tilt
	  Model:GetPivot() = yaw_only (tilt cancelled by PivotOffset:Inverse)
	so the camera's yaw extraction via ToOrientation stays clean and
	wheels follow Body via Motor6D automatically.

	Local axis convention. The kart's visual forward is local -X
	(matches Integrator.forwardFromYaw and KartCamera). Therefore
	rotation around local X is roll (front-back axis) and rotation
	around local Z is pitch (left-right axis). The composed CFrame
	below is CFrame.Angles(tiltX, 0, tiltZ) where tiltX is roll and
	tiltZ is pitch, NOT the standard CFrame.Angles(pitch, _, roll)
	pairing. Until the kart Body is re-authored to standard -Z
	forward, this convention propagates to every new module.

	Smoothing. Both axes exponential-lerp toward the target with
	TILT_TAU = 0.1, same pattern as WheelAnimator and KartCamera.
	Targets are clamped to MAX_TILT_RAD on each axis to defend
	against near-vertical surfaces.

	Airborne. While not state.onGround, target is 0 on both axes.
	The same TILT_TAU drives ~95% to neutral by 0.3s.

	A degenerate lastGroundNormal (zero vector before the first
	ground sample) is treated as +Y; both targets resolve to 0.

	Instance pattern: attach() returns a Handle whose detach() unbinds
	and resets PivotOffset. Each kart instance gets its own
	BindToRenderStep with a uniquely-numbered name. Idempotent detach.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))

local ChassisTilt = {}

local DEBUG_TILT_LOG = false

local TILT_TAU = 0.1
local MAX_TILT_RAD = math.rad(35)

-- BalloonBoost: rear-mounted balloons lift the back of the kart, so the
-- chassis pitches nose-down for the float. Positive tiltZ = nose-down
-- (an uphill ramp produces negative tiltZ = nose-up, so this is the
-- opposite sign). Overrides the airborne neutral target while the
-- balloon window is live.
local BALLOON_TILT_RAD = math.rad(22)

local nextHandleId = 0

export type Handle = {
	detach: () -> (),
}

local function alphaFn(dt: number, tau: number): number
	return 1 - math.exp(-dt / tau)
end

function ChassisTilt.attach(kartModel: Model, state: Types.KartState): Handle
	nextHandleId = nextHandleId + 1
	local bindName = "KartChassisTiltStep_" .. nextHandleId

	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		warn("[ChassisTilt] No Body in kartModel, tilt disabled")
		return { detach = function() end }
	end

	body.PivotOffset = CFrame.identity
	local trove = ModuleUtils.Trove.new()
	trove:Add(function()
		if body and body.Parent then
			body.PivotOffset = CFrame.identity
		end
	end)

	local currentTiltX = 0
	local currentTiltZ = 0
	local bound = true

	local function step(dt: number)
		dt = math.max(0, dt)
		if not bound or not kartModel.Parent or not body then return end

		local normal = state.lastGroundNormal
		if normal.Magnitude < 1e-3 then
			normal = Vector3.yAxis
		end

		local forwardWorld = Vector3.new(-math.cos(state.yaw), 0, math.sin(state.yaw))
		local rightWorld = Vector3.new(-forwardWorld.Z, 0, forwardWorld.X)

		local targetTiltX: number
		local targetTiltZ: number
		local ballooning = state.balloonTiltUntil ~= nil and os.clock() < state.balloonTiltUntil
		if ballooning then
			-- Rear balloons hold the back up: nose-down pitch, no roll.
			-- Wins over the airborne neutral target below.
			targetTiltX = 0
			targetTiltZ = BALLOON_TILT_RAD
		elseif state.onGround then
			targetTiltZ = math.asin(math.clamp(forwardWorld:Dot(normal), -1, 1))
			targetTiltX = -math.asin(math.clamp(rightWorld:Dot(normal), -1, 1))
			targetTiltX = math.clamp(targetTiltX, -MAX_TILT_RAD, MAX_TILT_RAD)
			targetTiltZ = math.clamp(targetTiltZ, -MAX_TILT_RAD, MAX_TILT_RAD)
		else
			targetTiltX = 0
			targetTiltZ = 0
		end

		local a = alphaFn(dt, TILT_TAU)
		currentTiltX = currentTiltX + (targetTiltX - currentTiltX) * a
		currentTiltZ = currentTiltZ + (targetTiltZ - currentTiltZ) * a

		if DEBUG_TILT_LOG then
			print(string.format("[TILT] tiltX=%.4f tiltZ=%.4f rotMag=%.4f onGround=%s",
				currentTiltX, currentTiltZ,
				math.sqrt(currentTiltX * currentTiltX + currentTiltZ * currentTiltZ),
				tostring(state.onGround)))
		end

		local currentPivot = kartModel:GetPivot()
		body.PivotOffset = CFrame.Angles(currentTiltX, 0, currentTiltZ):Inverse()
		kartModel:PivotTo(currentPivot)
	end

	trove:BindToRenderStep(bindName, Enum.RenderPriority.Camera.Value - 1, step)

	local function detach()
		if not bound then return end
		bound = false
		trove:Clean()
	end

	return { detach = detach }
end

return ChassisTilt
