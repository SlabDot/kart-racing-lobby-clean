--!strict
--@title: WheelAnimator
--@author: wharkk
--@date: 04/30/26
--[[@description:
	Per-kart cosmetic wheel animation. Driver-side or spectator-side;
	no replication, no remotes.

	Heartbeat-driven. Reads the live KartState reference and a
	getInput closure for the most recent input. Writes Motor6D.Transform
	on each wheel.

	Wheel-local axis convention (inferred from authored mesh):
	  Z = axle axis (smallest of the wheel's Size dimensions).
	  Y = vertical when the kart is upright (steer axis).

	Front wheels: Transform = Angles(0, steerYaw, 0) * Angles(0, 0, spin).
	Rear wheels:  Transform = Angles(0, 0, spin).

	Steer target:
	  state.drift true -> base steer biased by slip ratio
	    (slip / DriftMaxSlipAngle, clamped to [-1, 1]) so the front
	    wheels countersteer proportionally to slide depth.
	  state.drift false -> plain steer * MAX_STEER.
	Steer smoothing: exponential lerp, tau = 0.05s.

	Spin angle integrated from rate = state.velocity / wheelRadius.
	Wraps at 2*pi.

	Stays running through the airborne phase. state.velocity is not
	zeroed in air; the wheels keep spinning at the pre-takeoff rate
	until landing reconciles velocity.

	stats is passed in by the coordinator. Only one field is read:
	DriftMaxSlipAngle, used to normalize the slip into the [-1, 1]
	visual countersteer ratio.

	Instance pattern: attach() returns a Handle with detach(). Each
	kart instance gets its own Heartbeat connection. Idempotent detach.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))

local WheelAnimator = {}

local DEBUG_WHEEL_LOG = false

local MAX_STEER = math.rad(30)
local REAR_STEER_RATIO = 0.3
-- Burnout: while state.revActive the REAR wheels spin fast in place (the front
-- stays locked under the held brake), so a standstill burnout shreds rubber.
local BURNOUT_SPIN_RATE = 48   -- rad/s of rear-wheel spin during a rev
local STEER_TAU = 0.05
local SLIP_RATIO_TAU = 0.15
local DRIFT_VISUAL_BIAS = 0.5
local TWO_PI = 2 * math.pi

export type Handle = {
	detach: () -> (),
}

type WheelEntry = {
	motor: Motor6D,
	isFront: boolean,
	spinAngle: number,
}

local function wrap(angle: number): number
	return angle - math.floor(angle / TWO_PI) * TWO_PI
end

function WheelAnimator.attach(
	kartModel: Model,
	state: Types.KartState,
	getInput: () -> Types.Input?,
	stats: KartConfigs.Stats
): Handle
	-- WaitForChild instead of FindFirstChild: spectator clients can receive
	-- the kart model before its Body and Motor6D descendants finish replicating.
	-- FindFirstChild gave a permanent miss for those players, leaving wheels frozen.
	local body = kartModel:WaitForChild("Body", 5) :: BasePart?
	if not body then
		warn("[WheelAnimator] Body did not replicate within timeout, animation disabled")
		return { detach = function() end }
	end

	local wheelFL = kartModel:WaitForChild("WheelFL", 2) :: BasePart?
	local wheelRadius: number
	if wheelFL then
		wheelRadius = wheelFL.Size.X / 2
	else
		wheelRadius = 1.0
		warn("[WheelAnimator] WheelFL not found within timeout, defaulting radius to 1.0 (wheel spin rate will be incorrect)")
	end

	local wheels: { WheelEntry } = {}
	local wheelDefs = {
		{ motorName = "Motor6D_WheelFL", isFront = true },
		{ motorName = "Motor6D_WheelFR", isFront = true },
		{ motorName = "Motor6D_WheelRL", isFront = false },
		{ motorName = "Motor6D_WheelRR", isFront = false },
	}
	for _, def in wheelDefs do
		local motor = body:WaitForChild(def.motorName, 2) :: Motor6D?
		if motor then
			table.insert(wheels, { motor = motor, isFront = def.isFront, spinAngle = 0 })
		else
			warn(string.format("[WheelAnimator] %s not found under Body within timeout, that wheel will not animate", def.motorName))
		end
	end

	if #wheels == 0 then
		return { detach = function() end }
	end

	local currentSteer = 0
	local smoothedSlipRatio = 0
	local prevSteerForLog = 0
	local bound = true
	local trove = ModuleUtils.Trove.new()

	trove:Connect(RunService.Heartbeat, function(dt)
		if not bound or not kartModel.Parent then return end
		local input = getInput()
		if not input then return end

		local steer = math.clamp(input.steer, -1, 1)
		local targetRatio: number
		if state.drift then
			local slip = MathUtil.shortestArcDelta(state.yaw, state.velDirAngle)
			targetRatio = math.clamp(slip / stats.DriftMaxSlipAngle, -1, 1)
		else
			targetRatio = 0
		end
		local ratioAlpha = MathUtil.expAlpha(dt, SLIP_RATIO_TAU)
		smoothedSlipRatio = smoothedSlipRatio + (targetRatio - smoothedSlipRatio) * ratioAlpha
		local targetSteer = math.clamp(steer + smoothedSlipRatio * DRIFT_VISUAL_BIAS, -1, 1) * MAX_STEER

		local alpha = MathUtil.expAlpha(dt, STEER_TAU)
		currentSteer = currentSteer + (targetSteer - currentSteer) * alpha

		if DEBUG_WHEEL_LOG then
			print(string.format("[WHEEL] steerInput=%.4f wheelTarget=%.4f wheelCurrent=%.4f delta=%.4f",
				steer, targetSteer, currentSteer, currentSteer - prevSteerForLog))
		end
		prevSteerForLog = currentSteer

		local spinRate = state.velocity / wheelRadius

		for _, w in wheels do
			-- Burnout: rear wheels spin in place (front stays locked), winding up from
			-- slow to fast as revCharge builds -- "starts slow then picks up speed".
			local wheelSpin = spinRate
			if state.revActive and not w.isFront then
				wheelSpin = BURNOUT_SPIN_RATE * (0.12 + 0.88 * (state.revCharge or 0))
			end
			w.spinAngle = wrap(w.spinAngle + wheelSpin * dt)
			if w.isFront then
				w.motor.Transform = CFrame.Angles(0, -currentSteer, 0) * CFrame.Angles(0, 0, w.spinAngle)
			else
				w.motor.Transform = CFrame.Angles(0, -currentSteer * REAR_STEER_RATIO, 0) * CFrame.Angles(0, 0, w.spinAngle)
			end
		end
	end)

	local function detach()
		if not bound then return end
		bound = false
		trove:Clean()
	end

	return { detach = detach }
end

return WheelAnimator
