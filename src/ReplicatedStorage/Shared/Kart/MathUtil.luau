--!strict
--@title: MathUtil
--@author: wharkk
--@date: 05/17/26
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

return MathUtil