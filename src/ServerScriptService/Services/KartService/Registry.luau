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

-- Every live kart, keyed by Model. Read-only: register/unregister own it.
function KartRegistry.all(): { [Instance]: any }
	return byModel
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
-- Sized to the widest MAX_REWIND below, not to a typical one: 160 entries is 5.3s at 30Hz and 8s at
-- the 20Hz floor Inbound allows, so the clamp can be dialled anywhere in its range without the ring
-- silently becoming the real limit. The cost is RETENTION, not per-tick work -- poseAt walks back
-- only as far as the instant asked for, so an ordinary cast still exits in a step or two and only a
-- deliberately deep rewind pays for the length.
local HISTORY_LEN = 160

-- Furthest back a cast may be resolved: render delay plus one upstream trip, which is what separates
-- what the caster SAW from when the server hears about it. This was 0.25 and tied to Inbound's
-- POSE_CLOCK_MAX_AGE, which is a DIFFERENT quantity -- that bounds how stale a pose's own TIMESTAMP
-- may claim to be (a u8 wire field, so it cannot move), while this bounds how far back a cast may
-- reach into poses already stamped correctly. Matching them meant a 300ms player (~0.1 render delay
-- + ~0.15 uplink) sat exactly on the clamp, so their casts resolved against a world they had never
-- seen: the "I pressed it and nothing happened" the rewind exists to prevent.
--
-- THE TUNING IS A VICTIM QUESTION, NOT A CHEAT ONE. The client only ever names an instant -- the
-- positions come from the server's own recording -- so the ceiling on a modified client is that it
-- reaches as far back as an honest laggy player already does. What the number really buys is how
-- long after leaving a spot a victim can still be hit there: at 220 studs/s, 1s is ~220 studs of
-- "killed around the corner". ~1s already covers any realistic ping, so past that it is headroom for
-- feel rather than a fix -- a deliberate call that high-latency players should land what they aimed
-- at, paid for by the person who gets hit late.
--
-- Live on workspace (Kart_MaxRewind), same as Kart_SustainedHeadroom below: a feel dial wants trying
-- at race pace, not a deploy each time.
local MAX_REWIND_DEFAULT = 3.0
local MAX_REWIND_ATTR = "Kart_MaxRewind"
-- The ring's own coverage at the 30Hz nominal rate. Asking past it is answered with the oldest pose
-- kept -- a silent downgrade rather than an error, which is exactly what makes it worth clamping.
local MAX_REWIND_CEIL = 5.0
KartRegistry.MAX_REWIND = MAX_REWIND_DEFAULT

local function readMaxRewind()
	local n = workspace:GetAttribute(MAX_REWIND_ATTR)
	KartRegistry.MAX_REWIND = if typeof(n) == "number" and n > 0
		then math.min(n, MAX_REWIND_CEIL)
		else MAX_REWIND_DEFAULT
end
readMaxRewind()
workspace:GetAttributeChangedSignal(MAX_REWIND_ATTR):Connect(readMaxRewind)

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

-- When this kart's newest pose was SAMPLED (a driver's own clock, mapped onto ours by Inbound). The
-- age of that stamp is how stale the server's idea of a human racer is — which is exactly what a
-- server-side consumer has to correct for before comparing them against something it simulates
-- itself. nil for a kart with no history (a bot, whose state is this tick's).
function KartRegistry.lastPoseAt(inst: any): number?
	local hist = inst and inst.poseHist
	local n = inst and inst.poseHistN or 0
	if not hist or n == 0 then
		return nil
	end
	local newest = hist[ringIndex(n)]
	return newest and newest.t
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

-- The sim's own ceiling is
--   topSpeed = (BaseTopSpeed + boostBonus + sustainBonus + catchupBonus) * coinFactor * speedMult
-- (Kart/Sim/Step/GroundedStep). Three of those four terms are ADDITIVE studs/s, which a flat multiple
-- of BaseTopSpeed cannot express: the slower the kart, the larger a multiple the same +45 needs. That
-- mismatch is what billed an honest racer -- catch-up band + sustain boost + a full coin stack, all
-- legal, all at once -- as a speed hack. Both ceilings are derived from the kart's OWN stats instead,
-- so a new kart or a retuned bonus can't silently fall outside them.
local CATCHUP_MAX_BONUS = require(game:GetService("ServerScriptService").Services.Round.Catchup).MAX_BONUS
local ABILITY_BOOST_MAX = 52 -- Abilities/NitroBoost BOOST_MAGNITUDE; boosts take the max, never stack
local SURFACE_SPEED_MULT_MAX = 1 -- the only multipliers shipped are 1 (road) and 0.55 (off-road)
-- Physics slop: integration differs slightly between the driver's sim and our model of it, and being
-- a few studs/s generous costs nothing (a hack has to hold the excess to matter, and the bucket
-- bounds that).
local HONEST_SLOP = 1.05

local function coinFactorMax(stats: any): number
	if stats and typeof(stats.MaxCoins) == "number" and typeof(stats.CoinTopSpeedBonusPerCoin) == "number" then
		return 1 + stats.MaxCoins * stats.CoinTopSpeedBonusPerCoin
	end
	return 1
end

-- The fastest this kart may AVERAGE without cheating: every additive bonus it can hold indefinitely.
local function honestSustained(userId: number): number
	local inst = byUserId[userId]
	local stats = inst and inst.stats
	local sustain = if stats and typeof(stats.SustainBoostMagnitude) == "number" then stats.SustainBoostMagnitude else 0
	-- A slipstream can be held the length of a straight, so it counts as sustained.
	local draft = if stats then math.max(stats.DraftMaxBonus or 0, stats.DraftSlingshotBonus or 0) else 0
	return (baseTopSpeed(userId) + sustain + draft + CATCHUP_MAX_BONUS)
		* coinFactorMax(stats)
		* SURFACE_SPEED_MULT_MAX
		* HONEST_SLOP
end

-- Sustained plus the single largest momentary boost, since boostMagnitude takes the max of whatever
-- fired rather than summing them.
local function honestPeak(userId: number): number
	local inst = byUserId[userId]
	local stats = inst and inst.stats
	local drift = if stats and typeof(stats.DriftReleaseBoost3Magnitude) == "number"
		then stats.DriftReleaseBoost3Magnitude
		else 0
	return honestSustained(userId) + math.max(ABILITY_BOOST_MAX, drift) * coinFactorMax(stats) * HONEST_SLOP
end

-- The fastest a kart could plausibly be travelling FOR AN INSTANT. Sizes burst allowances only.
-- BOTH anti-cheat gates (the pose budget in Net/Intake/PoseGuard and the lap-progress cap in LapTracker)
-- bound against these two numbers rather than each inventing their own, so they can never disagree
-- about what "too fast" means. See docs/anticheat.md.
-- max() of the two: the headroom knobs can still RAISE a ceiling during a false-positive wave, but
-- they can no longer sit BELOW what the sim itself hands out.
function KartRegistry.plausibleTopSpeed(userId: number): number
	return math.max(honestPeak(userId), baseTopSpeed(userId) * SPEED_HEADROOM)
end

-- The fastest a kart may AVERAGE. This is the number that actually bounds a speed hack.
function KartRegistry.sustainedTopSpeed(userId: number): number
	return math.max(honestSustained(userId), baseTopSpeed(userId) * sustainedHeadroom)
end

return KartRegistry
