--!strict
--@title: MathUtil
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description: Tiny shared math helpers for the kart system. ]]

local MathUtil = {}

local TWO_PI = math.pi * 2

-- Broadcast pose position is sent as i16 offsets from a per-kart origin (its spawn), at
-- POSE_POS_SCALE units/stud. Range = ±(32767/SCALE) studs from origin; SCALE 4 -> ±8192 studs at a
-- 0.25-stud grid (imperceptible once the two endpoints are interpolated). The encoder CLAMPS, so a
-- kart beyond range degrades to the boundary instead of wrapping. Server encodes, spectator decodes
-- with the SAME origin (the kart's replicated PoseOrigin attribute) — keep the two in lockstep.
local POSE_POS_SCALE = 4

function MathUtil.encodePoseOffset(worldPos: Vector3, origin: Vector3): (number, number, number)
	local s = POSE_POS_SCALE
	return
		math.clamp(math.round((worldPos.X - origin.X) * s), -32768, 32767),
		math.clamp(math.round((worldPos.Y - origin.Y) * s), -32768, 32767),
		math.clamp(math.round((worldPos.Z - origin.Z) * s), -32768, 32767)
end

function MathUtil.decodePoseOffset(dx: number, dy: number, dz: number, origin: Vector3): Vector3
	local inv = 1 / POSE_POS_SCALE
	return Vector3.new(origin.X + dx * inv, origin.Y + dy * inv, origin.Z + dz * inv)
end

-- Yaw (heading, radians) as a u16: quantize [0, 2pi) to [0, 65535]. Precision 2pi/65535 ~= 0.0001 rad
-- (~0.005deg) -- far finer than the pose stream needs. Luau `%` returns a non-negative result for a
-- positive divisor, so negative yaw normalizes correctly.
function MathUtil.encodeYaw(yaw: number): number
	return math.round((yaw % TWO_PI) / TWO_PI * 65535)
end

function MathUtil.decodeYaw(u: number): number
	return u / 65535 * TWO_PI
end

function MathUtil.shortestArcDelta(target: number, current: number): number
	return ((target - current + math.pi) % TWO_PI) - math.pi
end

function MathUtil.yawRotate(localOffset: Vector3, yaw: number): Vector3
	local cosY = math.cos(yaw)
	local sinY = math.sin(yaw)
	return Vector3.new(
		localOffset.X * cosY + localOffset.Z * sinY,
		localOffset.Y,
		-localOffset.X * sinY + localOffset.Z * cosY
	)
end

-- Frame-rate-independent exponential smoothing factor for step `dt` with time
-- constant `tau` (larger = slower follow): same tau converges at the same
-- wall-clock rate regardless of frame time.
function MathUtil.expAlpha(dt: number, tau: number): number
	return 1 - math.exp(-dt / tau)
end

-- World-space forward unit vector at heading `yaw`. PrimaryPart local -X is
-- forward, so forward is (-cos yaw, 0, sin yaw).
function MathUtil.forwardFromYaw(yaw: number): Vector3
	return Vector3.new(-math.cos(yaw), 0, math.sin(yaw))
end

-- Vertical ride-height offset on a slope. The chassis tilts to the surface about its
-- center (ChassisTilt), so the VERTICAL center-to-wheels distance grows to
-- baseOffset / cos(theta), where cos(theta) = the ground normal's Y. Without this a
-- tilted chassis on an up-ramp sinks its wheels into the road. Clamped so a
-- near-vertical face can't lift the kart toward infinity.
local RIDE_MIN_COS = 0.34 -- ~70deg; steeper reads as a wall/launch, not a drivable ramp
function MathUtil.slopeRideOffset(baseOffset: number, normalY: number): number
	return baseOffset / math.clamp(normalY, RIDE_MIN_COS, 1)
end

return MathUtil