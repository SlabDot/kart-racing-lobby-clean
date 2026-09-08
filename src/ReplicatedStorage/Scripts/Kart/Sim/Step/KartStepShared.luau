--!strict
--!native
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartStepShared
--[[@description: Shared constants, tuning and helpers for the kart integrator's per-tick step, so GroundedStep / AirborneStep / Integrator pull them from one place. ]]

local CollectionService = game:GetService("CollectionService")

local MathUtil = require(script.Parent.Parent.Parent.Util.MathUtil)
local Wallcast = require(script.Parent.Parent.Wall.Wallcast)
local WallClassify = require(script.Parent.Parent.Wall.WallClassify)
local WallProbe = require(script.Parent.Parent.Wall.WallProbe)
local Steering = require(script.Parent.Parent.Steering)
local DebugFlags = require(script.Parent.Parent.Parent.Util.DebugFlags)
local LiveAttr = require(script.Parent.Parent.Parent.Util.LiveAttr)
local Types = require(script.Parent.Parent.Parent.Types)
local DriftTune = require(script.Parent.Parent.Parent.Config.DriftTune)
local ObstacleConfig = require(game:GetService("ReplicatedStorage").Config.ObstacleConfig)

local M = {}

-- Re-exported requires.
M.CollectionService = CollectionService
M.MathUtil = MathUtil
M.Wallcast = Wallcast
M.WallClassify = WallClassify
M.WallProbe = WallProbe
M.Steering = Steering
M.DebugFlags = DebugFlags
M.LiveAttr = LiveAttr
M.DriftTune = DriftTune
M.ObstacleConfig = ObstacleConfig
M.forwardFromYaw = MathUtil.forwardFromYaw

M.KART_PROBE_TAG = WallClassify.KART_PROBE_TAG
M.RAMP_TAG = WallClassify.RAMP_TAG
-- Ticks a ramp stays "the ramp we are on" after the wheels last touched it. The final grounded tick
-- of a jump often lands past the lip, so the launch reads the latch rather than that instance.
M.RAMP_LATCH_TICKS = 6

-- Is this the deck of an authored ramp? Asked every grounded tick, so the answer is memoised per
-- part (weak, so a torn-down arena takes its entries with it). Authored at load and never rewritten.
local rampMemo: { [Instance]: boolean } = setmetatable({}, { __mode = "k" }) :: any
function M.isRamp(inst: Instance?): boolean
	if inst == nil then
		return false
	end
	local hit = rampMemo[inst]
	if hit == nil then
		hit = inst:GetAttribute(ObstacleConfig.LAUNCH_ATTR) ~= nil
		rampMemo[inst] = hit
	end
	return hit
end

M.WALL_RIDE_TAG = "WallRide"
M.WALL_RIDE_GRACE_TICKS = 8
M.WALL_FOLLOW_ALPHA = 0.5
-- steerSmoothed ramps toward the raw key at this rate (units/s). Onset time to full
-- lock ≈ 1/rate: 9 → ~110ms (mushy), 18 → ~55ms (crisp), 30 → ~33ms, 60 → ~1 tick (instant).
M.STEER_RESPONSE_RATE = 26.0
-- Depth-aware depenetration: overlap-push loops move out by the actual WallProbe
-- penetration (+ skin), capped per iteration. A 1-stud overlap pops free in one
-- tick; the cap keeps a deep tunnel from reading as a teleport.
M.WALL_PUSH_SKIN = 0.05
M.WALL_PUSH_MAX_PER_ITER = 1.0
M.SPIN_STEER_MULT = 1.6
-- The LAUNCH end of the throttle curve (the top end is ACCEL_TOP_MULT, and speedFrac blends between
-- them). 2.4, not 1.6: off the line the reference kart was pulling 23 * 1.6 = 37 studs/s^2 and the
-- first moments of a race read as the kart being asleep. Raised HERE rather than on BaseAccel
-- because BaseAccel scales the whole curve -- it would drag the top end up with it, and the top
-- third being slow to win back is the thing that makes a scrubbed corner cost you.
M.ACCEL_LAUNCH_MULT = 2.4
-- The TOP end of the throttle curve. Kept softer than the launch end so a corner you scrubbed speed
-- in costs real time and a drift that carried it pays -- but 0.3 was 7 studs/s^2 near the cap, which
-- is not "earned", it is the kart refusing to respond for the whole upper half of its range.
--
-- 0.5 keeps the shape (still a third of the launch rate, still the slowest part of the curve) while
-- making the climb something a driver can feel happening. NOTE THE COUPLING: a drift release is now
-- cap-only plus a partial curve blend, so its payoff is measured against THIS number. Raise it much
-- further and the gap between boosting and just driving closes -- the drift stops being the reward.
M.ACCEL_TOP_MULT = 0.5
M.DEBUG_ATTRIBUTE = "KartGroundDebug"

function M.groundDebugEnabled(): boolean
	return DebugFlags.read("PHASE_LOG") or LiveAttr.bool(M.DEBUG_ATTRIBUTE, false)
end

function M.wallRideLogEnabled(): boolean
	return LiveAttr.bool("Kart_WallRideLog", false)
end

-- Per-iteration push distance for overlap-escape: deepest penetration in the
-- contact set (+ skin), clamped to [WallOverlapPushDistance, WALL_PUSH_MAX_PER_ITER].
function M.depenetrationStep(contacts, stats): number
	local pen = WallProbe.maxPenetration(contacts)
	return math.clamp(pen + M.WALL_PUSH_SKIN, stats.WallOverlapPushDistance, M.WALL_PUSH_MAX_PER_ITER)
end

-- Sum-then-normalize the outward direction across a set of WallProbe.Contact
-- entries. Used by overlap-push loops as the direction to nudge the kart.
function M.pushDirFromContacts(contacts, fallbackDir: Vector3): Vector3
	local sumX, sumZ = 0, 0
	for _, c in contacts do
		sumX += c.normal.X
		sumZ += c.normal.Z
	end
	local mag = math.sqrt(sumX * sumX + sumZ * sumZ)
	if mag < 1e-3 then return fallbackDir end
	return Vector3.new(sumX / mag, 0, sumZ / mag)
end

return M
