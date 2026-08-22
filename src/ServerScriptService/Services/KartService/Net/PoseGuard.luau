--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: PoseGuard
--[[
	Plausibility gate on the driver pose stream (see docs/anticheat.md).

	The sim is driver-authoritative, so the server can't recompute a pose -- only decide whether one
	is possible. Each kart holds a distance budget that refills at its own plausible top speed and
	tops out at BURST_SECONDS of travel, which is what keeps flings, knockbacks and lag catch-up
	legal: those are large once, not sustained.

	Over budget the pose is CLAMPED toward the last good one, never dropped -- dropping a lagging
	driver's stream freezes their kart for every other client, and for one packet a laggy player and
	a cheater look identical. Only sustained violation escalates: strikes weighted by how far over
	the step was, decaying continuously, and past the limit the kart is snapped back to the last pose
	the server believed.
]]

local Import = require(script:FindFirstAncestor("Services").Import)
local KartRegistry = require(script.Parent.Parent.Registry)
local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)

local PoseGuard = {}

-- Budget ceiling, in seconds of travel at plausible top speed. The single instantaneous displacement
-- a legitimate kart may make: a UFO fling, a knockback, a client resuming after a hitch.
local BURST_SECONDS = 1.25
-- Refill is capped at this much elapsed time per packet, so a stall (or a player whose stream was
-- held off by the respawn guard) resumes with at most one burst of credit, not minutes of it.
local MAX_REFILL_DT = 0.5
-- Absolute reject, unchanged from the gate this replaced. Past this something is broken, not slow.
local HARD_TELEPORT_STUDS = 1000
-- Strikes decay this fast (per second). A 10% overspeed adds ~0.1 per packet, and the upload is the
-- 60Hz sim rate (see POSE_RATE_HZ below), so it accrues ~6/s -- this absorbs it exactly. It was 3 while
-- the comment here still assumed a 30Hz upload, which quietly meant a steady 10% desync accrued 3/s net
-- and flagged an honest player in ~40s. Small overshoot should get clamped forever and never escalate:
-- it wins nothing (LapTracker caps progress against the same speed) and is usually our own physics
-- being slightly more generous than we modelled.
local STRIKE_DECAY = 6
-- One packet's strike is (overage / allowance), so a teleport maxes it out and a nudge barely counts.
local STRIKE_PER_PACKET_MAX = 4
local STRIKE_LIMIT = 120
-- How far the clamped pose may fall behind what the driver reports before we conclude OUR model is
-- wrong and take their word for it. Deliberately low: conceding is the CLIENT-FRIENDLY branch, and a
-- player on a bad link should get their own position back rather than be dragged, so in practice this
-- fires long before STRIKE_LIMIT and resets the strikes with it. Egregious steps are still caught --
-- they are rejected outright by HARD_TELEPORT_STUDS, which conceding never reaches.
local MAX_CLAMP_DRIFT = 3
-- Snaps in one session before the player is written to ExploitFlags. High on purpose: a bad connection
-- can earn a long run of these, and the snap has already corrected the pose either way.
local CORRECTIONS_BEFORE_FLAG = 100
-- Packet ceiling. The pose stream was the only remote here with no rate limit, and each packet fans
-- out to the whole match layer -- an amplification vector as much as a cheat one.
--
-- Sized above the upload rate with room for bursty delivery, and the upload rate is now the SIM rate:
-- OwnKartView uploads every tick (60Hz) and lets PoseBatcher's latest-wins collapse it, which is what
-- removed the 30-vs-30 aliasing that made human karts judder where bots didn't. 45 would have dropped
-- every fourth packet -- reintroducing the holes at the guard instead of the batcher. The burst covers
-- a hitching client, which catches up to MAX_SIM_TICKS_PER_HEARTBEAT (4) ticks in one frame.
local POSE_RATE_HZ = 90
local RATE_BURST = 20

local WARN_GAP = 10

local ENABLED_ATTR = "Kart_AntiCheat"
local LOG_ATTR = "Kart_AntiCheatLog"

type Guard = {
	lastAt: number,
	-- Resolved once per kart, not per packet: a kart change is a respawn, which builds a fresh inst
	-- and therefore a fresh guard. At 50 drivers x 30Hz the per-packet lookup was pure waste.
	-- maxSpeed sizes the BUCKET (one legal instantaneous jump); refillSpeed is the rate it comes back
	-- at, and is therefore the real ceiling on sustained travel. They are not the same number.
	maxSpeed: number,
	refillSpeed: number,
	-- The position we last handed to inst.state. If inst.state.position no longer matches it, SOMETHING
	-- ELSE moved the kart (unstuck, fall rescue, drown respawn, a fresh spawn) and the guard resyncs
	-- instead of flagging. This is why no server-side teleport call site has to remember we exist.
	lastGiven: Vector3,
	-- What the DRIVER last claimed, which is not what we last handed out once a clamp is in play.
	-- `step` must be measured from this: billing them from our own clamped output makes every later
	-- step include the gap the clamp itself opened, so the overage -- and the strike weighted by it --
	-- compounds packet over packet into a snap-back that the driver did nothing to earn.
	lastReported: Vector3,
	budget: number,
	strikes: number,
	corrections: number,
	tokens: number,
	lastWarn: number,
}

-- Both gates sit on a path that runs 1500x/s at 50 drivers, so they're cached rather than read from
-- workspace per packet.
local isEnabled = workspace:GetAttribute(ENABLED_ATTR) ~= false
local isLogging = workspace:GetAttribute(LOG_ATTR) == true
workspace:GetAttributeChangedSignal(ENABLED_ATTR):Connect(function()
	isEnabled = workspace:GetAttribute(ENABLED_ATTR) ~= false
end)
workspace:GetAttributeChangedSignal(LOG_ATTR):Connect(function()
	isLogging = workspace:GetAttribute(LOG_ATTR) == true
end)

local function log(fmt: string, ...)
	if isLogging then
		Log.print("[PoseGuard] " .. string.format(fmt, ...))
	end
end

local function newGuard(position: Vector3, now: number, maxSpeed: number, refillSpeed: number): Guard
	return {
		lastAt = now,
		maxSpeed = maxSpeed,
		refillSpeed = refillSpeed,
		lastGiven = position,
		lastReported = position,
		budget = maxSpeed * BURST_SECONDS,
		strikes = 0,
		corrections = 0,
		tokens = RATE_BURST,
		lastWarn = -math.huge,
	}
end

-- Snap the kart back to `position` and tell the driver. The Snap* attributes are what make this land:
-- the driver's OwnKartView rebootstraps from them when UnstuckTick changes, so they must be written
-- with every bump. Same mechanism as Unstuck, minus the safe-spot raycast --
-- we already know this pose was good, because we accepted it.
local function correct(inst: any, position: Vector3)
	local state = inst.state
	state.position = position
	state.velocity = 0
	state.verticalVel = 0
	state.airHorizontalVel = nil
	state.velDirAngle = state.yaw
	state.onGround = false
	state.drift = false
	state.driftCharge = 0
	state.driftTier = 0
	state.pendingImpulse = Vector3.zero
	state.pendingSeparation = Vector3.zero

	inst.kartModel:PivotTo(CFrame.new(position) * CFrame.fromOrientation(0, state.yaw, 0))
	if inst.octreeNode then
		inst.octreeNode:SetPosition(Vector3.new(position.X, 0, position.Z))
	end
	inst.kartModel:SetAttribute("SnapPosition", position)
	inst.kartModel:SetAttribute("SnapYaw", state.yaw)
	inst.kartModel:SetAttribute("SnapVelocity", Vector3.zero)
	inst.kartModel:SetAttribute("SnapTimestamp", workspace:GetServerTimeNow())
	inst.kartModel:SetAttribute("UnstuckTick", (inst.kartModel:GetAttribute("UnstuckTick") or 0) + 1)
end

-- True if this packet may be processed at all (rate cap). Cheap enough to run before anything else.
function PoseGuard.admitPacket(inst: any, now: number): boolean
	if not isEnabled then
		return true
	end
	local guard: Guard? = inst.poseGuard
	if not guard then
		return true -- first packet builds the guard in check()
	end
	local elapsed = math.max(now - guard.lastAt, 0)
	guard.tokens = math.min(RATE_BURST, guard.tokens + elapsed * POSE_RATE_HZ)
	if guard.tokens < 1 then
		return false
	end
	guard.tokens -= 1
	return true
end

-- The position to actually accept for this packet: `position` untouched, or clamped back toward the
-- last good pose. Returns nil to reject the packet outright (hard teleport, or the packet that
-- triggered a snap-back). Only ever sees human drivers -- a bot's sim writes inst.state directly.
function PoseGuard.check(inst: any, player: Player, position: Vector3, now: number): Vector3?
	local guard: Guard? = inst.poseGuard
	if not guard then
		local owner = inst.ownerUserId or -1
		guard = newGuard(position, now, KartRegistry.plausibleTopSpeed(owner), KartRegistry.sustainedTopSpeed(owner))
		inst.poseGuard = guard
		return position
	end
	local g = guard :: Guard
	local maxSpeed = g.maxSpeed

	if not isEnabled then
		g.lastAt = now
		g.lastGiven = position
		g.lastReported = position
		return position
	end

	-- Something other than this stream moved the kart. Resync rather than bill the driver for a
	-- displacement the server itself caused.
	local live = inst.state and inst.state.position
	if live and (live - g.lastGiven).Magnitude > 1e-3 then
		g.lastGiven = live
		g.lastReported = live
		g.budget = maxSpeed * BURST_SECONDS
		g.strikes = 0
	end

	if (position - g.lastReported).Magnitude > HARD_TELEPORT_STUDS then
		return nil
	end

	-- HORIZONTAL travel only. Vertical is deliberately not budgeted: the sim caps air speed sideways
	-- (AirborneStep) but gravity is unbounded, so a void fall legitimately passes 500 studs/s straight
	-- down and a 3D budget would fight the fall watchdog for every plunge, ramp launch and drown. Up
	-- is worth nothing anyway -- lap progress is measured on XZ (RoadPath), so a kart can fly and
	-- still gain no ground. Hovering is a known residual; see docs/anticheat.md.
	local dx, dz = position.X - g.lastReported.X, position.Z - g.lastReported.Z
	local step = math.sqrt(dx * dx + dz * dz)
	g.lastReported = position

	local dt = math.clamp(now - g.lastAt, 0, MAX_REFILL_DT)
	g.lastAt = now
	-- Refills at SUSTAINED speed into a bucket sized by PEAK speed. An honest driver banks credit at
	-- cruise and spends it on a boost/fling; a hack pinned above sustained drains the bucket once and
	-- is clamped from then on, which is the bound the old single-rate version never had.
	g.budget = math.min(maxSpeed * BURST_SECONDS, g.budget + g.refillSpeed * dt)
	g.strikes = math.max(0, g.strikes - STRIKE_DECAY * dt)

	if step <= g.budget then
		g.budget -= step
		g.lastGiven = position
		return position
	end

	local affordable = g.budget
	-- Weighted against sustained, not peak: once the bucket is empty the only thing still moving is
	-- travel the kart cannot legally hold, so that is what a strike should be measured in.
	local allowance = math.max(g.refillSpeed * dt, 1)
	g.strikes += math.clamp((step - affordable) / allowance, 0, STRIKE_PER_PACKET_MAX)
	g.budget = 0
	log("%s over budget: step %.0f > %.0f (strikes %.1f)", player.Name, step, affordable, g.strikes)

	if g.strikes < STRIKE_LIMIT then
		-- Their reported Y stands: we're rationing ground covered, not arguing about altitude.
		local scale = affordable / step
		g.lastGiven = Vector3.new(g.lastGiven.X + dx * scale, position.Y, g.lastGiven.Z + dz * scale)
		local drift = Vector3.new(position.X - g.lastGiven.X, 0, position.Z - g.lastGiven.Z).Magnitude
		if drift > MAX_CLAMP_DRIFT then
			log("%s clamp drifted %.0f studs without earning a snap — conceding the pose", player.Name, drift)
			g.lastGiven = position
			g.budget = maxSpeed * BURST_SECONDS
			g.strikes = 0
			return position
		end
		return g.lastGiven
	end

	g.strikes = 0
	g.corrections += 1
	g.budget = maxSpeed * BURST_SECONDS
	g.lastReported = g.lastGiven -- they were just snapped; their next step is measured from there
	correct(inst, g.lastGiven)
	-- A driver on a bad connection earns a snap every few packets, so the line is spaced out: the
	-- correction count it carries already says how many there were between two of them.
	if os.clock() - g.lastWarn >= WARN_GAP then
		g.lastWarn = os.clock()
		warn(string.format("[PoseGuard] snapped %s back (correction #%d)", player.Name, g.corrections))
	end
	if g.corrections == CORRECTIONS_BEFORE_FLAG then
		Import("Honeypot").flag(player, "kart-pose-speed", string.format("%d server snap-backs", g.corrections))
	end
	return nil
end

return PoseGuard
