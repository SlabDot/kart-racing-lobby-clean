--!strict
--@title: WheelAnimator
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Cosmetic wheel motion for one kart, run locally. Writes Motor6D.Transform on the
	four wheel joints from live state; nothing replicates.

	Mesh axis convention: axle is the wheel's local Z, steer axis is local Y -- front
	joints take a yaw then roll, rear joints take only roll.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local Utilities = Shared:WaitForChild("Utilities")
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))

local WheelAnimator = {}

local LOG_WHEELS = false

local PEAK_STEER_RAD = math.rad(30)
-- In-cockpit steering wheel (the mesh the driver's hands grip): driven off the same
-- smoothed steer as the road wheels but turned harder so it reads like a real wheel.
-- RATIO/SIGN are live-tunable in Studio via the workspace attributes below (no re-sync):
-- bump "Kart_SteerWheelRatio" to turn it more; flip "Kart_SteerWheelSign" to -1/1 if it
-- spins the wrong way for a given mesh.
local STEER_WHEEL_RATIO = 4.0
local STEER_WHEEL_MAX = math.rad(150)
local STEER_WHEEL_SIGN = -1
local STEER_WHEEL_RATIO_ATTR = "Kart_SteerWheelRatio"
local STEER_WHEEL_SIGN_ATTR = "Kart_SteerWheelSign"
local REAR_STEER_SHARE = 0.3
local STEER_SMOOTH_TAU = 0.05
local SLIDE_BIAS_TAU = 0.15
local SLIDE_BIAS_GAIN = 0.5
local REV_SPIN_RATE = 48 -- rad/s for the stationary rear-wheel burnout
local REV_SPIN_FLOOR = 0.12 -- intensity at zero charge
local FULL_TURN = math.pi * 2

export type Handle = {
	detach: () -> (),
}

type Wheel = {
	joint: Motor6D,
	front: boolean,
	roll: number,
}

-- Joint name -> is it a front (steering) wheel.
local WHEEL_JOINTS = {
	{ name = "Motor6D_WheelFL", front = true },
	{ name = "Motor6D_WheelFR", front = true },
	{ name = "Motor6D_WheelRL", front = false },
	{ name = "Motor6D_WheelRR", front = false },
}

local function clampTurn(a: number): number
	return a - math.floor(a / FULL_TURN) * FULL_TURN
end

function WheelAnimator.attach(
	kartModel: Model,
	state: Types.KartState,
	getInput: () -> Types.Input?,
	stats: KartConfigs.Stats
): Handle
	local noop: Handle = { detach = function() end }

	-- Spectators may see the model before Body/joints replicate; wait, don't FindFirstChild.
	local body = kartModel:WaitForChild("Body", 5) :: BasePart?
	if not body then
		warn("[WheelAnimator] Body did not replicate in time; wheel motion off")
		return noop
	end

	-- Radius drives the roll rate; fall back to 1 stud if the reference wheel is missing.
	-- FindFirstChild (not WaitForChild): Body already replicated above, so blocking here
	-- just stalls the kart for seconds when a model has no wheels.
	local refWheel = kartModel:FindFirstChild("WheelFL") :: BasePart?
	local radius = if refWheel then refWheel.Size.X / 2 else 1.0
	if not refWheel then
		warn("[WheelAnimator] WheelFL missing; roll rate defaulting to radius 1.0")
	end

	local wheels: { Wheel } = {}
	for _, def in WHEEL_JOINTS do
		local joint = body:FindFirstChild(def.name) :: Motor6D?
		if joint then
			table.insert(wheels, { joint = joint, front = def.front, roll = 0 })
		else
			warn(string.format("[WheelAnimator] %s missing under Body; that wheel stays still", def.name))
		end
	end
	if #wheels == 0 then
		return noop
	end

	-- Optional in-cockpit steering wheel joint (Body -> SteeringWheel). Some karts
	-- (e.g. Kart8) have no cockpit wheel; it just stays nil and is skipped.
	local steerWheelJoint = body:FindFirstChild("Motor6D_SteeringWheel") :: Motor6D?
	local steerWheelAxis = Vector3.xAxis
	if steerWheelJoint then
		local a = steerWheelJoint:GetAttribute("SpinAxis")
		steerWheelAxis = if a == "Y" then Vector3.yAxis elseif a == "Z" then Vector3.zAxis else Vector3.xAxis
	end

	local steerAngle = 0
	local slideBias = 0
	local prevSteerLogged = 0
	local alive = true
	local trove = ModuleUtils.Trove.new()

	trove:Connect(RunService.Heartbeat, function(dt)
		if not alive or not kartModel.Parent then return end
		local input = getInput()
		if not input then return end

		-- Steer target: drift slide-bias eases toward normalized slide depth, nudging raw steer.
		local rawSteer = math.clamp(input.steer, -1, 1)
		local biasTarget = 0
		if state.drift then
			local slip = MathUtil.shortestArcDelta(state.yaw, state.velDirAngle)
			biasTarget = math.clamp(slip / stats.DriftMaxSlipAngle, -1, 1)
		end
		slideBias += (biasTarget - slideBias) * MathUtil.expAlpha(dt, SLIDE_BIAS_TAU)
		local steerTarget = math.clamp(rawSteer + slideBias * SLIDE_BIAS_GAIN, -1, 1) * PEAK_STEER_RAD
		steerAngle += (steerTarget - steerAngle) * MathUtil.expAlpha(dt, STEER_SMOOTH_TAU)

		if LOG_WHEELS then
			print(string.format("[WHEEL] in=%.4f target=%.4f cur=%.4f d=%.4f",
				rawSteer, steerTarget, steerAngle, steerAngle - prevSteerLogged))
			prevSteerLogged = steerAngle
		end

		local rollRate = state.velocity / radius
		local frontYaw = -steerAngle
		local rearYaw = -steerAngle * REAR_STEER_SHARE

		for _, w in wheels do
			-- During a held rev the rear wheels burn out in place (fronts stay locked).
			local rate = rollRate
			if state.revActive and not w.front then
				local charge = state.revCharge or 0
				rate = REV_SPIN_RATE * (REV_SPIN_FLOOR + (1 - REV_SPIN_FLOOR) * charge)
			end
			w.roll = clampTurn(w.roll + rate * dt)
			local yaw = if w.front then frontYaw else rearYaw
			w.joint.Transform = CFrame.Angles(0, yaw, 0) * CFrame.Angles(0, 0, w.roll)
		end

		-- In-cockpit steering wheel: spin about its disc normal by the steer angle,
		-- amplified so it reads like a real wheel. Mirrors the driver's hand turn (same
		-- steerAngle the body/road wheels use). Ratio/sign are live-tunable via attrs.
		if steerWheelJoint and steerWheelJoint.Parent then
			local ratio = workspace:GetAttribute(STEER_WHEEL_RATIO_ATTR)
			ratio = if typeof(ratio) == "number" then ratio else STEER_WHEEL_RATIO
			local sign = workspace:GetAttribute(STEER_WHEEL_SIGN_ATTR)
			sign = if typeof(sign) == "number" then sign else STEER_WHEEL_SIGN
			local ang = math.clamp(steerAngle * ratio, -STEER_WHEEL_MAX, STEER_WHEEL_MAX) * sign
			steerWheelJoint.Transform = CFrame.fromAxisAngle(steerWheelAxis, ang)
		end
	end)

	return {
		detach = function()
			if not alive then return end
			alive = false
			trove:Clean()
		end,
	}
end

return WheelAnimator
