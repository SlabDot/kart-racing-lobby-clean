--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: WallBounce
--[[@description:
	Reflective wall-bounce kick. Pure function of pre-tick motion + the contacted
	wall normal; mutates state.velocity / velDirAngle / yaw / bounceStunTicksRemaining.
	No-op when there's no wall, or on a glancing scrape (the caller's slide preserves
	the tangent).
]]

local MathUtil = require(script.Parent.Parent.MathUtil)
local forwardFromYaw = MathUtil.forwardFromYaw

local WallBounce = {}

-- v2 reflection tunables (Kart_WallV2).
-- Approach speed (studs/s into the wall) at which R reaches the stats.Restitution
-- ceiling; below it R scales down to 0 (no dead-band, glancing scrapes just slide).
local V2_REACH_SPEED = 60
-- Approach above this is a genuine rebound (head-on slam): only then does yaw ease
-- toward the new motion so the nose faces out. NOTE: the only "engine turns the
-- wheel" moment — fires ONLY on hard rebounds, never persists, player steers freely
-- next tick. Tune V2_YAW_SNAP_HARD toward 0 to keep your facing through rebounds.
local V2_YAW_REBOUND_APPROACH = 12
local V2_YAW_SNAP_HARD = 0.6

-- Single momentum-preserving reflection — the sole post-hit velocity authority
-- under Kart_WallV2 (slide owns the position tangent, this owns velocity; no fight).
-- Reflects only the into-wall component: v' = v - (1 + R(approach)) * (v·n) * n.
-- Energy-capped (load-bearing: stops a wedged kart pinballing between two walls).
-- No bounce-stun, so throttle/brake/steer stay live.
local function applyV2(state, n: Vector3, prevVelDirAngle: number, preTickVel: number, prevYaw: number, stats)
	if preTickVel < 1e-3 then return end
	local preFwd = forwardFromYaw(prevVelDirAngle)
	local vx = preFwd.X * preTickVel
	local vz = preFwd.Z * preTickVel
	local vDotN = vx * n.X + vz * n.Z -- < 0 when moving into the wall
	local approach = -vDotN
	if approach <= 0 then return end -- moving along/away: the slide owns it, no rebound
	local R = stats.Restitution * math.clamp(approach / V2_REACH_SPEED, 0, 1)
	local kick = (1 + R) * vDotN -- < 0, so subtracting pushes velocity out along +n
	local newVx = vx - kick * n.X
	local newVz = vz - kick * n.Z
	local newSpeed = math.sqrt(newVx * newVx + newVz * newVz)
	-- Energy cap: a wall can never return MORE speed than you entered with.
	if newSpeed > preTickVel and preTickVel > 1e-3 then
		local scale = preTickVel / newSpeed
		newVx = newVx * scale
		newVz = newVz * scale
		newSpeed = preTickVel
	end
	if newSpeed <= 1e-3 then
		state.velocity = 0
		return
	end
	state.velocity = newSpeed
	state.velDirAngle = math.atan2(newVz, -newVx)

	-- Mild arcade yaw twist on side hits (additive, scaled by approach).
	local fwdNow = forwardFromYaw(prevYaw)
	local sideness = 1 - math.abs(fwdNow.X * n.X + fwdNow.Z * n.Z)
	local spinSign = fwdNow.X * n.Z - fwdNow.Z * n.X
	spinSign = if spinSign > 0 then 1 elseif spinSign < 0 then -1 else 0
	state.yaw = state.yaw + approach * sideness * (stats.BounceYawSpinFactor or 0) * spinSign

	-- Yaw toward where the kart now moves. Genuine rebound -> snap hard so the nose
	-- points out and throttle drives off the wall; glancing -> gentle ease (huggable).
	local yawErr = MathUtil.shortestArcDelta(state.velDirAngle, state.yaw)
	local snapW = if approach > V2_YAW_REBOUND_APPROACH
		then V2_YAW_SNAP_HARD
		else 0.35 * (0.5 + 0.5 * sideness)
	state.yaw = state.yaw + yawErr * snapW
end

function WallBounce.apply(
	state: any,
	wallNormal: Vector3?,
	prevVelDirAngle: number,
	preTickVel: number,
	prevYaw: number,
	stats: any
)
	if not wallNormal then return end
	if state.wallV2 then
		applyV2(state, wallNormal, prevVelDirAngle, preTickVel, prevYaw, stats)
		return
	end
	local preFwd = forwardFromYaw(prevVelDirAngle)
	local preVx = preFwd.X * preTickVel
	local preVz = preFwd.Z * preTickVel
	local approach = -(preVx * wallNormal.X + preVz * wallNormal.Z)
	-- Angle-aware bounce: kick = (1 + R) * boost * approach, naturally proportional
	-- to angle of attack (approach = velocity·(-normal) = |v|·sin(angle to wall)).
	-- Glancing scrape -> small kick (nudge off, tangent preserved); head-on slam ->
	-- big kick (sharp reverse, energy-capped below). Threshold: shallow/moderate
	-- scrapes use pure slide so you ride the wall without bouncing; only a real slam
	-- past ~8 stud/sec into the wall rebounds.
	local WALL_BOUNCE_MIN_APPROACH = 8
	if approach > WALL_BOUNCE_MIN_APPROACH then
		local boost = stats.BounceMagnitudeBoost or 1
		local kick = (1 + stats.Restitution) * boost * approach
		local newVx = preVx + wallNormal.X * kick
		local newVz = preVz + wallNormal.Z * kick
		local newSpeed = math.sqrt(newVx * newVx + newVz * newVz)
		-- Cap at preTickVel so a bounce can't return more speed than you entered
		-- with (else pinball bounces between two walls gain energy each rebound).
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

			-- Arcade yaw spin: side-swiping a wall twists the kart's facing (head-on
			-- hits just rebound). Spin direction = sign of fwd × wallNormal.
			local fwdNow = forwardFromYaw(prevYaw)
			local sideness = 1 - math.abs(fwdNow.X * wallNormal.X + fwdNow.Z * wallNormal.Z)
			local spinSign = fwdNow.X * wallNormal.Z - fwdNow.Z * wallNormal.X
			if spinSign > 0 then spinSign = 1
			elseif spinSign < 0 then spinSign = -1
			else spinSign = 0 end
			local yawSpin = kick * sideness * (stats.BounceYawSpinFactor or 0) * spinSign
			state.yaw = state.yaw + yawSpin

			-- Yaw snap toward the rebound direction with a baseline weight so even
			-- head-on hits (sideness ≈ 0) redirect facing (else repeated bounces feel
			-- stuck pointing into the wall); side hits redirect more strongly.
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
