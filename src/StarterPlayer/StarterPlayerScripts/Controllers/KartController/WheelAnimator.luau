--!strict
--@title: WheelAnimator
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Cosmetic wheel motion for one kart, run locally (own kart or a spectated
	one). Nothing here replicates -- it only writes Motor6D.Transform on the
	four wheel joints from the kart's live state.

	Driven off Heartbeat. Each frame it reads the shared KartState plus the
	latest input (via the supplied getter) and updates two things per wheel:
	a roll angle around the axle and, for the front pair, a steer angle.

	Mesh axis convention: the axle is the wheel's local Z and the upright
	steer axis is local Y. Front joints therefore take a yaw (steer) rotation
	followed by the roll; rear joints take only the roll.

	Steer angle: when not drifting it is just steer * peakSteer. While drifting
	the front wheels are biased by the normalized slide depth
	(slip / DriftMaxSlipAngle, clamped) so they visibly countersteer. Both the
	slide-bias and the final steer are eased with exponential smoothing.

	Roll: angular rate is velocity / wheelRadius, accumulated and kept inside
	[0, 2pi). During a standstill rev (state.revActive) the REAR wheels instead
	spin in place at a charge-scaled burnout rate while the front stay put.

	Survives airtime untouched: velocity is not cleared mid-air, so the wheels
	coast at their last rate until landing fixes the speed up.

	attach() wires one Heartbeat connection and returns a Handle whose detach()
	tears it down (safe to call more than once).
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local Utilities = Shared:WaitForChild("Utilities")
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))

local WheelAnimator = {}

local LOG_WHEELS = false

-- Tunables. Steer peak and the rear's reduced share; smoothing constants for
-- the steer and the drift slide-bias; the in-place burnout rate and how its
-- visual intensity scales from idle to fully charged.
local PEAK_STEER_RAD = math.rad(30)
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

	-- Spectators may see the model before Body/joints replicate, so wait rather
	-- than FindFirstChild (which would miss permanently and freeze the wheels).
	local body = kartModel:WaitForChild("Body", 5) :: BasePart?
	if not body then
		warn("[WheelAnimator] Body did not replicate in time; wheel motion off")
		return noop
	end

	-- Radius drives the roll rate; fall back to 1 stud if the reference wheel is
	-- missing (rate will be wrong but nothing errors).
	local refWheel = kartModel:WaitForChild("WheelFL", 2) :: BasePart?
	local radius = if refWheel then refWheel.Size.X / 2 else 1.0
	if not refWheel then
		warn("[WheelAnimator] WheelFL missing; roll rate defaulting to radius 1.0")
	end

	local wheels: { Wheel } = {}
	for _, def in WHEEL_JOINTS do
		local joint = body:WaitForChild(def.name, 2) :: Motor6D?
		if joint then
			table.insert(wheels, { joint = joint, front = def.front, roll = 0 })
		else
			warn(string.format("[WheelAnimator] %s missing under Body; that wheel stays still", def.name))
		end
	end
	if #wheels == 0 then
		return noop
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

		-- Resolve the steer target. The drift slide-bias eases toward the
		-- normalized slide depth (0 when not drifting) and nudges the raw steer.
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
			-- During a held rev the rear wheels burn out in place (fronts locked
			-- under the brake), ramping from idle to full as charge builds.
			local rate = rollRate
			if state.revActive and not w.front then
				local charge = state.revCharge or 0
				rate = REV_SPIN_RATE * (REV_SPIN_FLOOR + (1 - REV_SPIN_FLOOR) * charge)
			end
			w.roll = clampTurn(w.roll + rate * dt)
			local yaw = if w.front then frontYaw else rearYaw
			w.joint.Transform = CFrame.Angles(0, yaw, 0) * CFrame.Angles(0, 0, w.roll)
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
