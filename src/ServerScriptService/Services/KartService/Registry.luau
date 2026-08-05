--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartRegistry
--[[@description:
	Single source of truth for live server-side kart position/state. Every kart (human and
	bot) registers here at spawn and unregisters at destroy; lap/checkpoint, water, and any
	server system read `inst.state` through this instead of the physical Body -- the server
	no longer moves the Body, so its CFrame is stale. Indexed by userId and by Model.
]]

local KartRegistry = {}

local byUserId: { [number]: any } = {}
local byModel: { [Instance]: any } = {}

function KartRegistry.register(inst: any)
	if not inst or not inst.kartModel then return end
	byModel[inst.kartModel] = inst
	if typeof(inst.ownerUserId) == "number" then
		byUserId[inst.ownerUserId] = inst
	end
end

function KartRegistry.unregister(inst: any)
	if not inst then return end
	if inst.kartModel then
		byModel[inst.kartModel] = nil
	end
	local uid = inst.ownerUserId
	if typeof(uid) == "number" and byUserId[uid] == inst then
		byUserId[uid] = nil
	end
end

function KartRegistry.instByUserId(userId: number): any?
	return byUserId[userId]
end

function KartRegistry.instByModel(model: Instance): any?
	return byModel[model]
end

-- Live authoritative world position (the pose stream / bot sim keeps inst.state current).
function KartRegistry.positionByUserId(userId: number): Vector3?
	local inst = byUserId[userId]
	return if inst and inst.state then inst.state.position else nil
end

function KartRegistry.positionByModel(model: Instance): Vector3?
	local inst = byModel[model]
	return if inst and inst.state then inst.state.position else nil
end

function KartRegistry.stateByModel(model: Instance): any?
	local inst = byModel[model]
	return if inst then inst.state else nil
end

-- Live forward speed (studs/sec, signed) -- server side, since Speed is no longer replicated.
function KartRegistry.velocityByModel(model: Instance): number?
	local inst = byModel[model]
	return if inst and inst.state then inst.state.velocity else nil
end

-- REWIND HISTORY. Ability targeting resolves on the server against the latest pose, but the caster
-- aimed at what their screen showed: RemoteKartView draws opponents a render delay in the past, and
-- their cast then costs another upstream trip. At 220+ studs/s that gap is tens of studs -- wider
-- than any hit radius -- so a fast cast resolves against a kart that has already left. Keep a short
-- trail of stamped poses per kart so a cast can be resolved as of the moment it was aimed.
--
-- The entries are recorded by the SERVER off the timestamp Net/Inbound already reconstructs
-- (poseSampleTime, driver clock mapped onto ours). A client only ever names an instant, and that
-- instant is clamped to MAX_REWIND -- it can never supply a position. See docs/anticheat.md.
local HISTORY_LEN = 16
-- Furthest back a cast may be resolved. Matches Inbound's POSE_CLOCK_MAX_AGE (the oldest a pose
-- timestamp can claim to be), so the two can't disagree about how stale "still acceptable" is.
-- At 30Hz, HISTORY_LEN covers ~0.53s -- comfortably past this.
KartRegistry.MAX_REWIND = 0.25

local function ringIndex(counter: number): number
	return ((counter - 1) % HISTORY_LEN) + 1
end

function KartRegistry.recordPose(inst: any, t: number, position: Vector3, yaw: number)
	if not inst then return end
	local hist = inst.poseHist
	if not hist then
		hist = table.create(HISTORY_LEN)
		inst.poseHist = hist
		inst.poseHistN = 0
	end
	local n = (inst.poseHistN or 0) + 1
	inst.poseHistN = n
	hist[ringIndex(n)] = { t = t, pos = position, yaw = yaw }
end

local function shortestAngle(delta: number): number
	return (delta + math.pi) % (2 * math.pi) - math.pi
end

-- The kart's pose as of server time `t`, INTERPOLATED between the straddling snapshots. Snapping to
-- the nearest one instead would reintroduce up to half a packet interval of error -- 33ms at 30Hz,
-- ~7 studs at racing speed, against hit radii of 4-6. nil if this kart has no history yet (a bot,
-- or a driver whose first pose hasn't landed), which leaves callers on the live position.
function KartRegistry.poseAt(model: Instance, t: number): (Vector3?, number?)
	local inst = byModel[model]
	local hist = inst and inst.poseHist
	local n = inst and inst.poseHistN or 0
	if not hist or n == 0 then return nil, nil end

	local newest = hist[ringIndex(n)]
	if not newest or t >= newest.t then
		return newest and newest.pos, newest and newest.yaw
	end
	local newer = newest
	for back = 1, math.min(n, HISTORY_LEN) - 1 do
		local older = hist[ringIndex(n - back)]
		if not older or older.t > newer.t then break end -- ring wrapped past a stale slot
		if older.t <= t then
			local span = newer.t - older.t
			local a = if span > 1e-6 then (t - older.t) / span else 0
			return older.pos:Lerp(newer.pos, a), older.yaw + shortestAngle(newer.yaw - older.yaw) * a
		end
		newer = older
	end
	-- Older than anything we kept: the oldest snapshot is the closest honest answer.
	return newer.pos, newer.yaw
end

-- PEAK headroom: the largest instantaneous bonus stack that is legal for a moment -- NitroBoost
-- (+30), drift-release (+13), a fling, a client resuming after a hitch. Sizes the burst allowance
-- only; it is NOT a speed a kart may hold.
local SPEED_HEADROOM = 2.0
-- SUSTAINED headroom: what a kart may average indefinitely -- coins (1.15x) x surface speedMult,
-- plus room for catch-up. Deliberately far below peak, because the two being one number is what let
-- a speed hack sit at 2x base forever and have both gates call it legal: a token bucket bounds
-- sustained rate to its REFILL rate, so refilling at peak bounds nothing.
-- Live on workspace (Kart_SustainedHeadroom) so a false-positive wave is a tweak, not a deploy.
local SUSTAINED_HEADROOM_DEFAULT = 1.6
local SUSTAINED_ATTR = "Kart_SustainedHeadroom"
local FALLBACK_TOP_SPEED = 140

-- Cached, not read per packet: this sits on the 1500/s pose path (see docs/anticheat.md).
local sustainedHeadroom = SUSTAINED_HEADROOM_DEFAULT
local function readSustained()
	local n = workspace:GetAttribute(SUSTAINED_ATTR)
	sustainedHeadroom = if typeof(n) == "number" and n > 0 then n else SUSTAINED_HEADROOM_DEFAULT
end
readSustained()
workspace:GetAttributeChangedSignal(SUSTAINED_ATTR):Connect(readSustained)

local function baseTopSpeed(userId: number): number
	local inst = byUserId[userId]
	local base = inst and inst.stats and inst.stats.BaseTopSpeed
	return if typeof(base) == "number" and base > 0 then base else FALLBACK_TOP_SPEED
end

-- The fastest a kart could plausibly be travelling FOR AN INSTANT. Sizes burst allowances only.
-- BOTH anti-cheat gates (the pose budget in Net/PoseGuard and the lap-progress cap in LapTracker)
-- bound against these two numbers rather than each inventing their own, so they can never disagree
-- about what "too fast" means. See docs/anticheat.md.
function KartRegistry.plausibleTopSpeed(userId: number): number
	return baseTopSpeed(userId) * SPEED_HEADROOM
end

-- The fastest a kart may AVERAGE. This is the number that actually bounds a speed hack.
function KartRegistry.sustainedTopSpeed(userId: number): number
	return baseTopSpeed(userId) * sustainedHeadroom
end

return KartRegistry
