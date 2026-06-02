--!strict
--@title: WheelAnimator
--@author: wharkk
--@date: 04/30/26
--[[@description:
	Cosmetic-only wheel animation. Driver-side, no replication.

	Heartbeat-driven. Reads the live KartState reference (mutated by
	Tick.run) and a getInput closure for the most recent client input.
	Writes Motor6D.Transform on each wheel.

	Wheel-local axis convention (inferred from authored mesh):
	  Z = axle axis (smallest of the wheel's Size dimensions).
	  Y = vertical when the kart is upright (steer axis).

	Front wheels: Transform = Angles(0, steerYaw, 0) * Angles(0, 0, spin).
	  Steer applied first to rotate the local frame, then spin around
	  the now-yawed local Z. Composition order matters.
	Rear wheels:  Transform = Angles(0, 0, spin).

	Steer target:
	  state.drift true -> base steer biased by slip ratio
	    (slip / DriftMaxSlipAngle, clamped to [-1, 1]) so the front
	    wheels countersteer proportionally to slide depth.
	  state.drift false -> plain steer * MAX_STEER.
	Steer smoothing: exponential lerp, tau = 0.05s.

	Spin angle integrated from rate = state.velocity / wheelRadius.
	No lerp on rate (velocity is already smoothed by Integrator's
	acceleration cap; lerping rate would feel mushy). Wraps at 2*pi.

	Stays running through the airborne phase. state.velocity is not
	zeroed in air; the wheels keep spinning at the pre-takeoff rate
	until landing reconciles velocity.

	Server is not aware of this module. No remotes, no snapshots.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))
local KartStats = require(Kart:WaitForChild("KartStats"))

local WheelAnimator = {}

local DEBUG_WHEEL_LOG = false

local MAX_STEER = math.rad(30)
local REAR_STEER_RATIO = 0.3
local STEER_TAU = 0.05
local SLIP_RATIO_TAU = 0.15
local DRIFT_VISUAL_BIAS = 0.5
local TWO_PI = 2 * math.pi

type WheelEntry = {
	motor: Motor6D,
	isFront: boolean,
	spinAngle: number,
}

local wheels: { WheelEntry } = {}
local currentSteer = 0
local smoothedSlipRatio = 0
local prevSteerForLog = 0
local wheelRadius = 1.0
local stateRef: Types.KartState? = nil
local inputGetter: (() -> Types.Input?)? = nil
local connection: RBXScriptConnection? = nil

local function wrap(angle: number): number
	return angle - math.floor(angle / TWO_PI) * TWO_PI
end

function WheelAnimator.start(
	kartModel: Model,
	state: Types.KartState,
	getInput: () -> Types.Input?
)
	if connection then
		connection:Disconnect()
		connection = nil
	end
	table.clear(wheels)
	currentSteer = 0
	smoothedSlipRatio = 0
	prevSteerForLog = 0
	stateRef = state
	inputGetter = getInput

	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		warn("[WheelAnimator] No Body in kartModel, animation disabled")
		return
	end

	local wheelFL = kartModel:FindFirstChild("WheelFL") :: BasePart?
	if wheelFL then
		wheelRadius = wheelFL.Size.X / 2
	end

	local wheelDefs = {
		{ motorName = "Motor6D_WheelFL", isFront = true },
		{ motorName = "Motor6D_WheelFR", isFront = true },
		{ motorName = "Motor6D_WheelRL", isFront = false },
		{ motorName = "Motor6D_WheelRR", isFront = false },
	}

	for _, def in wheelDefs do
		local motor = body:FindFirstChild(def.motorName) :: Motor6D?
		if motor then
			table.insert(wheels, { motor = motor, isFront = def.isFront, spinAngle = 0 })
		else
			warn(string.format("[WheelAnimator] %s not found under Body, that wheel will not animate", def.motorName))
		end
	end

	if #wheels == 0 then
		return
	end

	connection = RunService.Heartbeat:Connect(function(dt)
		local s = stateRef
		local i = inputGetter
		if not s or not i then return end
		local input = i()
		if not input then return end

		local steer = math.clamp(input.steer, -1, 1)
		local targetRatio: number
		if s.drift then
			local slip = MathUtil.shortestArcDelta(s.yaw, s.velDirAngle)
			targetRatio = math.clamp(slip / KartStats.DriftMaxSlipAngle, -1, 1)
		else
			targetRatio = 0
		end
		local ratioAlpha = 1 - math.exp(-dt / SLIP_RATIO_TAU)
		smoothedSlipRatio = smoothedSlipRatio + (targetRatio - smoothedSlipRatio) * ratioAlpha
		local targetSteer = math.clamp(steer + smoothedSlipRatio * DRIFT_VISUAL_BIAS, -1, 1) * MAX_STEER

		local alpha = 1 - math.exp(-dt / STEER_TAU)
		currentSteer = currentSteer + (targetSteer - currentSteer) * alpha

		if DEBUG_WHEEL_LOG and connection then
			print(string.format("[WHEEL] steerInput=%.4f wheelTarget=%.4f wheelCurrent=%.4f delta=%.4f",
				steer, targetSteer, currentSteer, currentSteer - prevSteerForLog))
		end
		prevSteerForLog = currentSteer

		local spinRate = s.velocity / wheelRadius

		for _, w in wheels do
			w.spinAngle = wrap(w.spinAngle + spinRate * dt)
			if w.isFront then
				w.motor.Transform = CFrame.Angles(0, -currentSteer, 0) * CFrame.Angles(0, 0, w.spinAngle)
			else
				w.motor.Transform = CFrame.Angles(0, -currentSteer * REAR_STEER_RATIO, 0) * CFrame.Angles(0, 0, w.spinAngle)
			end
		end
	end)
end

function WheelAnimator.stop()
	if connection then
		connection:Disconnect()
		connection = nil
	end
	table.clear(wheels)
	stateRef = nil
	inputGetter = nil
end

return WheelAnimator
