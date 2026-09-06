--!strict
--!native
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: SuspensionPhysics
--[[@description:
	Render-side vertical suspension shared by OwnKartView and RemoteKartView. Absorbs
	the driver's hard-snapped Y asymmetrically: teleport-scale -> snap, ground rises
	-> follow firmly (SUSP_UP_TAU), ground drops -> droop under SUSP_GRAVITY clamped
	at the ground. Grounded only; returns the updated (y, yVel).
]]

local MathUtil = require(script.Parent.Parent.Util.MathUtil)

local SuspensionPhysics = {}

local SUSP_UP_TAU = 0.03
local SUSP_GRAVITY = 100
local SUSP_MAX_FALL = 320
local SUSP_SNAP_THRESHOLD = 6
-- Max studs the body may hover above the ground while drooping. A continuous steep
-- descent drops the ground faster than SUSP_GRAVITY can fall, so without this cap the
-- lag grows until it crosses SUSP_SNAP_THRESHOLD and the body teleports down in
-- chunks. Capping it keeps the descent glued + smooth; a short step-down still droops
-- (reads as shock travel), and a real teleport still trips the snap branch.
local SUSP_MAX_DROOP = 1.5

function SuspensionPhysics.groundedStep(y: number, yVel: number, targetY: number, dt: number): (number, number)
	if math.abs(targetY - y) > SUSP_SNAP_THRESHOLD then
		return targetY, 0
	elseif targetY >= y then

		return y + (targetY - y) * MathUtil.expAlpha(dt, SUSP_UP_TAU), 0
	else
		-- Ground dropped beneath the body: fall under gravity, never lag more than
		-- SUSP_MAX_DROOP behind it, and clamp at the ground.
		local v = math.max(yVel - SUSP_GRAVITY * dt, -SUSP_MAX_FALL)
		local ny = y + v * dt
		if ny > targetY + SUSP_MAX_DROOP then
			ny = targetY + SUSP_MAX_DROOP
			v = 0
		end
		if ny < targetY then ny = targetY end
		return ny, v
	end
end

return SuspensionPhysics
