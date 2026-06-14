--!strict
--@title: MathUtil
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description: Tiny shared math helpers for the kart system. ]]

local MathUtil = {}

local TWO_PI = math.pi * 2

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

return MathUtil