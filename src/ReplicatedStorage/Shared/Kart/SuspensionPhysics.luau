--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: SuspensionPhysics
--[[@description:
	Render-side vertical suspension shared by OwnKartView and RemoteKartView.
	Snapshots / interpolation carry the driver's hard-snapped (raycast) Y, so a
	stud-scale ground step lands as a near-instant vertical jump in the rendered
	pose. groundedStep absorbs it asymmetrically:
	  * teleport-scale jump  -> snap (unstuck / respawn / FreakyFriday swap),
	  * ground RISES          -> follow firmly (no wheel clip), via SUSP_UP_TAU,
	  * ground DROPS          -> fall under SUSP_GRAVITY, clamped at the ground,
	                             an accelerating droop that reads as shock travel.

	GROUNDED only -- the airborne case differs by view and stays at the call
	site: the own kart eases its rendered Y toward the (already smooth) physics
	Y, while a remote kart snaps, because its snapshot interpolation has already
	smoothed the motion. Returns the updated (y, yVel). Pure; one home for the
	SUSP_* tuning both views share.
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
