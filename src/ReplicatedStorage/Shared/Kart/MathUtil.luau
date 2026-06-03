--!strict
--@title: MathUtil
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Tiny shared math helpers for the kart system. shortestArcDelta returns
	the wrapped signed angle from `from` to `to`, in (-pi, pi]. Used wherever
	yaw / direction lerps or comparisons need to take the short way around
	the circle: KartCamera yaw smoothing, Integrator drift slip computation,
	WheelAnimator countersteer-from-slip.

	yawRotate maps a kart-local offset (PrimaryPart frame, where local -X is
	forward) to a world-space offset under a CFrame.fromOrientation(0, yaw, 0)
	rotation. Used by Wallcast and Integrator to position OBB-centered probes
	and projection origins from rootPart pose plus stats.KartCenter.
]]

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

-- Frame-rate-independent exponential smoothing factor for a step of length
-- `dt` (seconds) with time constant `tau` (seconds): blend = lerp(cur, target,
-- alpha). Larger tau = slower follow. The same tau converges at the same
-- wall-clock rate regardless of frame time. Centralized here because every
-- per-frame cosmetic smoother reconstructs it (ChassisTilt, KartCamera, RevFX,
-- CameraFreeLook, WheelAnimator, the render-side suspension in both kart views).
function MathUtil.expAlpha(dt: number, tau: number): number
	return 1 - math.exp(-dt / tau)
end

-- World-space forward unit vector for a kart at heading `yaw`. The kart's
-- PrimaryPart local -X is forward (see yawRotate, which maps (-1,0,0) to this),
-- so forward is (-cos yaw, 0, sin yaw). Works for any heading angle, so it also
-- serves velDirAngle -> direction. Centralized because the integrator, surface
-- follow, wall probe, camera, chassis cosmetics and debug overlays all rebuild it.
function MathUtil.forwardFromYaw(yaw: number): Vector3
	return Vector3.new(-math.cos(yaw), 0, math.sin(yaw))
end

return MathUtil