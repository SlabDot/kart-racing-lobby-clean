--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: WallBounce
--[[@description:
	Reflective wall-bounce kick: a function of pre-tick motion + the contacted wall
	normal, mutating state velocity/velDirAngle/yaw/bounceStunTicksRemaining. No-op
	with no wall, or on a glancing scrape (the caller's slide keeps the tangent).
]]

local MathUtil = require(script.Parent.Parent.Parent.Util.MathUtil)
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

-- Classic-path bounce gates.
-- Minimum into-wall speed to consider a rebound at all (below = pure slide).
local WALL_BOUNCE_MIN_APPROACH = 8
-- Minimum incidence (approach / |v| = sin of the angle into the wall) to actually
-- bounce. Below it the hit is glancing/angled -- holding W or W+A into a slanted wall
-- -- and the caller's slide glides along it. Only a near head-on slam (>~58 deg into
-- the face) rebounds, so an angled push no longer kicks+stuns into a repeated
-- bounce-coast-bounce jiggle.
local WALL_BOUNCE_MIN_SINE = 0.85
-- Ticks after a rebound during which no new rebound fires (the kart slides instead),
-- so even a sustained head-on push can't oscillate; ~0.13s at 60Hz.
local WALL_BOUNCE_COOLDOWN_TICKS = 8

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
	-- Angle-aware bounce: kick = (1 + R) * boost * approach, big on a head-on slam,
	-- energy-capped below. A rebound requires BOTH enough into-wall speed AND a steep
	-- enough incidence (WALL_BOUNCE_MIN_SINE) -- an angled/glancing push glides via the
	-- caller's slide instead of kicking+stunning. A short cooldown after a rebound keeps
	-- a sustained push from oscillating.
	local intoRatio = if preTickVel > 1e-3 then approach / preTickVel else 0
	local canBounce = approach > WALL_BOUNCE_MIN_APPROACH
		and intoRatio >= WALL_BOUNCE_MIN_SINE
		and (state.wallBounceCooldown or 0) <= 0
	if canBounce then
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
			state.wallBounceCooldown = WALL_BOUNCE_COOLDOWN_TICKS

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
		local why = if approach <= WALL_BOUNCE_MIN_APPROACH then "slow"
			elseif intoRatio < WALL_BOUNCE_MIN_SINE then "angled"
			else "cooldown"
		print(string.format(
			"[WallBounce] skip (%s) — approach=%5.1f sine=%.2f cd=%d (glancing slide)",
			why, approach, intoRatio, state.wallBounceCooldown or 0))
	end
end

return WallBounce
