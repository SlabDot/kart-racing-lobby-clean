--!strict
--!native
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: WallBounce
--[[@description:
	Wall-hit response. ONE path for every hit (the old v1/v2 split with knife-edge
	gates read as random), two readable regimes: SCRAPE — any contact bleeds speed in
	proportion to how hard the kart presses into the wall, no rebound; BOUNCE — past
	WallBounceMinSine the kart rebounds along the reflection at a fixed fraction of
	entry speed with a short stun. Yaw is never touched: facing stays the player's.

	The hit PART may override the bounce's two numbers (ObstacleConfig): that is what makes a
	boulder stop a kart dead where a barrier only deflects it.
]]

local ObstacleConfig = require(script.Parent.KartStepShared).ObstacleConfig
local MathUtil = require(script.Parent.Parent.Parent.Util.MathUtil)
local LiveAttr = require(script.Parent.Parent.Parent.Util.LiveAttr)
local Log = require(script.Parent.Parent.Parent.Parent.Log)
local forwardFromYaw = MathUtil.forwardFromYaw

local WallBounce = {}

-- Ticks after a rebound during which further hits scrape instead of re-bouncing
-- (~0.25s at 60Hz), so a sustained head-on push can't oscillate bounce-coast-bounce.
local BOUNCE_COOLDOWN_TICKS = 15

local function overrideNum(inst: Instance?, attr: string, fallback: number): number
	local v = if inst then inst:GetAttribute(attr) else nil
	return if typeof(v) == "number" then v else fallback
end

function WallBounce.apply(
	state: any,
	wallNormal: Vector3?,
	prevVelDirAngle: number,
	preTickVel: number,
	prevYaw: number,
	stats: any,
	wallInstance: Instance?
)
	if not wallNormal then return end
	local n = wallNormal :: Vector3
	local speed = math.abs(preTickVel)
	if speed < 1e-3 then return end

	local preFwd = forwardFromYaw(prevVelDirAngle)
	local vx = preFwd.X * preTickVel
	local vz = preFwd.Z * preTickVel
	local vDotN = vx * n.X + vz * n.Z -- < 0 when moving into the wall
	local approach = -vDotN
	if approach <= 0 then return end -- moving along/away: the slide owns it
	local sine = approach / speed -- 0 = parallel graze, 1 = square-on

	local bounce = sine >= stats.WallBounceMinSine
		and approach >= stats.WallBounceMinApproach
		and (state.wallBounceCooldown or 0) <= 0
		and not (wallInstance ~= nil and wallInstance:GetAttribute(ObstacleConfig.NO_BOUNCE_ATTR) == true)

	if not bounce then
		-- SCRAPE: the slide already keeps the tangent line; this is the friction that
		-- makes wall-riding cost speed instead of being a free rail. Bleed scales with
		-- incidence, so leaning harder into the wall costs more.
		state.velocity *= math.max(0, 1 - stats.WallScrapePerSec * sine * stats.FixedDt)
		return
	end

	-- BOUNCE: reflect the motion and return a fixed fraction of entry speed, so the
	-- same crash always feels the same. The stun pauses throttle/drift for a beat so
	-- it reads as a hit, then control returns.
	local rx = vx - 2 * vDotN * n.X
	local rz = vz - 2 * vDotN * n.Z
	local rMag = math.sqrt(rx * rx + rz * rz)
	if rMag < 1e-3 then
		rx, rz, rMag = n.X, n.Z, 1
	end
	state.velocity = speed * overrideNum(wallInstance, ObstacleConfig.KEEP_SPEED_ATTR, stats.WallBounceKeepSpeed)
	state.velDirAngle = math.atan2(rz, -rx)
	state.bounceStunTicksRemaining = math.max(state.bounceStunTicksRemaining,
		overrideNum(wallInstance, ObstacleConfig.STUN_ATTR, stats.WallBounceStunTicks))
	state.wallBounceCooldown = BOUNCE_COOLDOWN_TICKS

	if LiveAttr.bool("Kart_BounceLog", false) then
		Log.printf(
			"[WallBounce] rebound  approach=%5.1f sine=%.2f  vBefore=%6.1f -> vAfter=%6.1f  wallN=(%+.2f,%+.2f)",
			approach, sine, preTickVel, state.velocity, n.X, n.Z)
	end
end

return WallBounce
