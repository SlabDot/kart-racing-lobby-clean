--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: SuspensionPhysics
--[[@description:
	Render-side vertical suspension shared by OwnKartView and RemoteKartView. The
	driver's hard-snapped Y makes a stud-scale ground step a near-instant jump;
	groundedStep absorbs it asymmetrically: teleport-scale -> snap, ground rises ->
	follow firmly (SUSP_UP_TAU), ground drops -> droop under SUSP_GRAVITY clamped at
	the ground. Grounded only (the airborne case stays at the call site). Returns the
	updated (y, yVel).
]]

local MathUtil = require(script.Parent.MathUtil)

local SuspensionPhysics = {}

local SUSP_UP_TAU = 0.03        -- rising-ground follow time constant (firm)
local SUSP_GRAVITY = 100        -- studs/s^2 droop acceleration over a sudden drop
local SUSP_MAX_FALL = 320       -- studs/s droop terminal velocity
local SUSP_SNAP_THRESHOLD = 6   -- delta past which it's a teleport, not a bump

function SuspensionPhysics.groundedStep(y: number, yVel: number, targetY: number, dt: number): (number, number)
	if math.abs(targetY - y) > SUSP_SNAP_THRESHOLD then
		-- Teleport / unstuck / FreakyFriday swap: snap, don't glide to the new spot.
		return targetY, 0
	elseif targetY >= y then
		-- Ground at/above the body: rise firmly so wheels never sink in; cancel
		-- any leftover downward suspension velocity.
		return y + (targetY - y) * MathUtil.expAlpha(dt, SUSP_UP_TAU), 0
	else
		-- Ground dropped beneath the body: fall under gravity, clamp at ground.
		local v = math.max(yVel - SUSP_GRAVITY * dt, -SUSP_MAX_FALL)
		local ny = y + v * dt
		if ny < targetY then ny = targetY end
		return ny, v
	end
end

return SuspensionPhysics
