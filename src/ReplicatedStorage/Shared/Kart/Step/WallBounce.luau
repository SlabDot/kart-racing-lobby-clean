--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: WallBounce
--[[@description:
	Reflective wall-bounce kick, extracted verbatim from the Integrator grounded
	branch. Pure function of the pre-tick motion plus the contacted wall normal:
	mutates state.velocity / velDirAngle / yaw / bounceStunTicksRemaining in place
	and reads nothing of the integrator's sweep/position locals, so it is safe to
	call right after the grounded velocity is committed. No-op when there is no
	wall, or when the approach is a glancing scrape (the caller's slide preserves
	the tangent component). See Integrator's grounded branch for the call site.
]]

local MathUtil = require(script.Parent.Parent.MathUtil)
local forwardFromYaw = MathUtil.forwardFromYaw

local WallBounce = {}

function WallBounce.apply(
	state: any,
	wallNormal: Vector3?,
	prevVelDirAngle: number,
	preTickVel: number,
	prevYaw: number,
	stats: any
)
	if not wallNormal then return end
	local preFwd = forwardFromYaw(prevVelDirAngle)
	local preVx = preFwd.X * preTickVel
	local preVz = preFwd.Z * preTickVel
	local approach = -(preVx * wallNormal.X + preVz * wallNormal.Z)
	-- Angle-aware bounce. The reflective kick magnitude is
	-- (1 + R) * boost * approach, which is naturally
	-- proportional to the angle of attack — `approach` is just
	-- velocity·(-normal), i.e. velocity magnitude × sin(angle
	-- between velocity and wall). So:
	--   Glancing scrape  (small approach) → small kick — kart
	--     gets a gentle "nudge off the wall" while sliding
	--     forward (tangent component preserved by preVx/preVz).
	--   Head-on slam     (large approach) → big kick — kart
	--     reverses direction sharply, energy capped at the
	--     pre-tick speed below.
	-- Threshold: very shallow scrapes use pure slide so you can
	-- ride a wall. Anything past ~5 stud/sec into-the-wall is a
	-- real impact and gets the rebound kick.
	local WALL_BOUNCE_MIN_APPROACH = 5
	if approach > WALL_BOUNCE_MIN_APPROACH then
		local boost = stats.BounceMagnitudeBoost or 1
		local kick = (1 + stats.Restitution) * boost * approach
		local newVx = preVx + wallNormal.X * kick
		local newVz = preVz + wallNormal.Z * kick
		local newSpeed = math.sqrt(newVx * newVx + newVz * newVz)
		-- Cap so a single wall bounce can't return MORE speed
		-- than you entered with. (1 + R) * boost > 2 was making
		-- pinball bounces gain energy each rebound → kart
		-- accelerated to absurd speeds wedged between two walls.
		-- Cap at 1.0 × preTickVel = energy-preserving max.
		if newSpeed > preTickVel and preTickVel > 1e-3 then
			local scale = preTickVel / newSpeed
			newVx = newVx * scale
			newVz = newVz * scale
			newSpeed = preTickVel
		end
		if newSpeed > 1e-3 then
			local prevSpeed = state.velocity
			state.velocity = newSpeed
			state.velDirAngle = math.atan2(newVz, -newVx)
			state.bounceStunTicksRemaining = math.max(
				state.bounceStunTicksRemaining, stats.BounceStunTicks)

			-- ARCADE YAW SPIN on wall hits — same idea as kart-vs-
			-- kart. Side-swiping a wall twists the kart's facing;
			-- head-on hits just rebound. Spin direction = sign of
			-- fwd × wallNormal.
			local fwdNow = forwardFromYaw(prevYaw)
			local sideness = 1 - math.abs(fwdNow.X * wallNormal.X + fwdNow.Z * wallNormal.Z)
			local spinSign = fwdNow.X * wallNormal.Z - fwdNow.Z * wallNormal.X
			if spinSign > 0 then spinSign = 1
			elseif spinSign < 0 then spinSign = -1
			else spinSign = 0 end
			local yawSpin = kick * sideness * (stats.BounceYawSpinFactor or 0) * spinSign
			state.yaw = state.yaw + yawSpin

			-- Yaw snap toward the rebound direction. Used to be
			-- multiplied by `sideness`, which meant head-on hits
			-- (sideness ≈ 0) got no facing correction at all and
			-- subsequent bounces against the same wall felt
			-- "stuck pointing into the wall." Give a baseline
			-- weight so every meaningful hit redirects facing,
			-- with side hits redirecting more strongly.
			local YAW_SNAP_FACTOR = 0.35
			local snapWeight = 0.5 + 0.5 * sideness
			local yawErr = MathUtil.shortestArcDelta(state.velDirAngle, state.yaw)
			state.yaw = state.yaw + yawErr * YAW_SNAP_FACTOR * snapWeight

			if workspace:GetAttribute("Kart_BounceLog") == true then
				print(string.format(
					"[WallBounce] approach=%5.1f kick=%6.1f sideness=%.2f yawSpin=%+.3f  vBefore=%6.1f → vAfter=%6.1f  wallN=(%+.2f,%+.2f)",
					approach, kick, sideness, yawSpin,
					prevSpeed, state.velocity,
					wallNormal.X, wallNormal.Z))
			end
		end
	elseif workspace:GetAttribute("Kart_BounceLog") == true then
		print(string.format(
			"[WallBounce] skip — approach=%5.1f below MIN=%d (glancing slide)",
			approach, WALL_BOUNCE_MIN_APPROACH))
	end
end

return WallBounce
