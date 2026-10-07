--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: RemoteKartNet
--[[@description:
	Netcode core for remote karts: packets in, a drawn pose out. RemoteKartView owns everything
	cosmetic (LOD, tilt, ground, driver pin) and asks this for `where do I draw kart N this frame`.

	ONE estimator, ONE policy constant, ONE smoother. That split is the whole design, and it replaced
	five estimators (a per-kart clock offset, a module latency floor, a per-kart trip floor, two jitter
	windows and a per-kart auto-prediction loop) that all fed the same render clock and fought each
	other for its warp budget -- see docs/anticheat.md's sibling note and the git history of this file.

	  estimator : p95 STALENESS (serverNow - newest snapshot time). You cannot avoid knowing how old
	              your data is; everything else those five measured was a way of re-deriving it.
	  policy    : LEAD -- how much of that staleness we hand back as prediction. A constant, not a
	              feedback loop. Prediction quality is worst exactly when a kart is doing something
	              interesting, so a loop driven by prediction error swings hardest when smoothness
	              matters most.
	  smoother  : the render clock. It is the ONLY thing allowed to smooth the timebase, so nothing
	              upstream needs its own slew limiter.

	WHY THIS IS SMOOTH, by construction rather than by tuning:
	  - interpolation and the coast agree exactly at gapT = 0, so switching branches is continuous;
	  - the coast is affine in gapT everywhere (a hard cap replaced the old asymptotic decay), so it
	    cannot sawtooth at packet rate -- that decay curve was the buzz;
	  - gapT is capped, so a starved stream can never run away and then snap back;
	  - what remains -- the disagreement when a packet lands -- is absorbed, not shown.

	Clocks: both ends share workspace:GetServerTimeNow(), and Inbound.poseSampleTime already stamps
	each pose with the instant the DRIVER sampled it on that clock. So snapshot times and local time
	are directly comparable and no offset estimator is needed.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Zones = require(Shared:WaitForChild("Zones"))
local Kart = Shared:WaitForChild("Kart")
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local Net = require(ReplicatedStorage:WaitForChild("Net"))

local RemoteKartNet = {}

-- ── policy ────────────────────────────────────────────────────────────────────────────────────
-- Seconds of measured staleness handed back as prediction. Sized off this file's own measured error
-- curve (0.0 studs on a straight, 0.3 accelerating, 0.5 through a steady corner, 0.7 on corner entry,
-- 2.3 on a hard brake -- at an 85 ms horizon, growing ~quadratically). At 50 ms that is under a third
-- of a stud outside braking, while removing ~12 studs of visible lag at racing pace.
--
-- Bias is deliberately toward BUFFERING rather than predicting. In a racing game the number that
-- reads is RELATIVE position, and karts near you are mostly matching your velocity -- so 50 ms of
-- lag against a rival you are side by side with is near-zero relative error, while 50 ms of
-- misprediction through a corner is error you can see. Lag is only visible when relative velocity is
-- high, which is exactly when prediction is least trustworthy too.
local LEAD = 0.05
-- Safety on top of measured staleness, so the ordinary case sits inside the interpolation branch
-- rather than on its boundary. Roughly half a packet.
local LAG_MARGIN = 0.015
-- Roblox reality: ~40-90 ms ping on a good connection, 120-350 ms on a bad one. Driver→client is TWO
-- hops plus the batcher's flush hold, so measured staleness lands ~105-160 ms good, ~190-420 ms bad.
-- The floor keeps a LAN-quality connection from rendering at present (one dropped packet would show);
-- the ceiling stops a genuinely broken connection from buffering into next week.
local MIN_LAG = 0.05
local MAX_LAG = 0.35
-- Hard cap on how far past the newest real pose we will ever draw. This is what replaced the
-- asymptotic decay: bounding the INPUT keeps the coast affine, where bending the curve did not.
-- 0.12 s is ~30 studs at racing pace and ~38 at the 318 peak, both under MAX_COAST_DIST.
local MAX_EXTRAP = 0.12
-- Staleness past which a kart counts as SILENT rather than lagging: the buffer can only ever cover
-- MAX_LAG + MAX_EXTRAP, so beyond it there is nothing left to wait for.
local SILENT_STALE = MAX_LAG + MAX_EXTRAP
-- ...and the distance bound the decay's asymptote used to provide. Sits under ERROR_SMOOTH_MAX so the
-- invariant holds: the worst correction a coast can generate is always absorbable, never snapped.
local MAX_COAST_DIST = 40
-- Rivals near you draw at the present, where contact resolves; far ones keep the smoother buffered past.
local NEAR_LEAD_FULL = 40
local NEAR_LEAD_NONE = 120
local NEAR_LEAD_MAX = 0.15 -- matches Tuning.KartContactLeadMax
local NEAR_LEAD_MAX_YAW = math.rad(20)
local NEAR_LEAD_TAU = 0.2
-- A parked kart's velocity is ground-snap noise (the grid burnout); leading it draws that noise as a shake.
local NEAR_LEAD_MIN_SPEED = 5

-- ── staleness estimator ───────────────────────────────────────────────────────────────────────
local STALE_WINDOW = 128      -- samples; per frame per kart, so ~1-2 s
local STALE_PERCENTILE = 0.95
local STALE_MIN_SAMPLES = 30
local STALE_RECOMPUTE = 0.25  -- sorting every frame both wasted the sort and let the percentile
                              -- flicker between neighbouring samples, straight into the timebase
-- A sample above this is an OUTAGE, not staleness: buffering cannot cover one (that is the coast's
-- job) and letting it into the percentile fattens the buffer for the whole grid off one spike, which
-- then has to be paid back as clock warp on the way out.
local STALE_SAMPLE_MAX = 0.5

-- ── render clock ──────────────────────────────────────────────────────────────────────────────
-- The one smoother. Playback may run this far off real speed to track the target; every upstream
-- input is allowed to step because this is what absorbs it. Tightened from ±5%, which was sized for
-- three fast-moving controllers fighting it -- with a single slow input it never approaches the rail,
-- and the narrower band rejects the per-packet sawtooth in the target more strongly.
local WARP = 0.02
local CATCHUP = 0.5   -- rate = 1 + err/CATCHUP, bounded by WARP
local RESYNC = 1.0    -- a divergence no amount of warping is a sane answer to (a real clock jump)

-- ── correction absorption ─────────────────────────────────────────────────────────────────────
-- A prediction is wrong the moment the real pose lands. Carry the disagreement as an offset and decay
-- it, rather than showing it. An OFFSET that decays to zero, NOT a lerp toward the target: a
-- first-order filter on position settles with a standing error of v*tau, which at racing pace would
-- re-create the very lag being removed.
-- ...and the decay is FASTER for a big correction than a small one, which is the opposite of what
-- this file did until it was checked against prior art. Gaffer On Games' state-synchronisation demo
-- arrives at the same shape empirically -- ~0.33 s for small errors, ~0.10 s for large, blended --
-- and the reasoning holds harder for karts than for his cubes: a LARGE error means the coast ran a
-- kart somewhere it never went, usually through a wall it actually hit. Bleeding that off slowly
-- leaves it visibly floating past the geometry for half a second before drifting back. Getting it
-- over with is the lesser artifact, and the player has already seen the collision that excuses it.
--
-- The old rule bounded correction SPEED, so it stretched big corrections instead of shortening them:
-- a 40-stud fix took 0.4 s. It optimised for the smoothness of a moment nobody was looking at
-- smoothly. Small errors (the per-packet noise that IS most frames) now get a gentler tau than before.
local ERROR_TAU_SMALL = 0.15
local ERROR_TAU_LARGE = 0.06
local ERROR_SMALL = 2
local ERROR_LARGE = 15
-- ...with a SPEED ceiling on top, because that curve was measured against errors of a metre or so and
-- says nothing sensible about 300. Flat 0.06 would bleed a 300-stud catch-up at 5000 studs/s, which is
-- a teleport with extra steps. 1200 is ~4x racing pace: unmistakably a fast catch-up, still motion.
--
-- This is NOT the bounded-speed rule that was wrong before. That one made big corrections SLOWER than
-- the curve (40 studs at 100 studs/s, floating through walls for half a second); this only ever slows
-- the cases the curve has no business describing, and 1200 is 12x the old bound.
local MAX_CATCHUP_SPEED = 1200
-- Past this a disagreement is a teleport (respawn / unstuck), shown raw. Must stay above
-- MAX_COAST_DIST so the coast can never generate a correction this refuses, and under
-- TELEPORT_THRESHOLD so a real respawn still snaps instead of sliding across the map.
local ERROR_SMOOTH_MAX = 44
local TELEPORT_THRESHOLD = 60
-- ...but "large" is only a teleport if TIME did not also pass. After a run of dropped packets the kart
-- legitimately travelled the whole gap while our coast was capped at MAX_EXTRAP, so the correction
-- waiting for us is genuinely large and genuinely EARNED -- and treating it as a teleport is what made
-- a packet-loss burst read as one. Same discriminator the server already uses to tell a real jump from
-- honest travel (LapTracker weighs a move against plausibleTopSpeed * dt).
--
-- So the absorb ceiling grows with the measured snapshot gap. On a healthy stream the gap is ~0.033 s,
-- worth ~11 studs, so the ceiling stays at ERROR_SMOOTH_MAX and nothing changes. A respawn arrives with
-- NO gap, so its ceiling is small and it still snaps -- which is the behaviour worth keeping.
local PLAUSIBLE_SPEED = 340   -- 318 studs/s measured peak, plus slop
local CATCHUP_MAX = 400       -- ceiling on the ceiling; past this, snapping really is the lesser evil
local OUTAGE_LOG_GAP = 0.1    -- ~3 packets at 30 Hz; below this the coast is just bridging jitter
-- Below this fraction of the distance its own velocity predicted, a sender did not travel the gap --
-- it stopped simulating. Half is deliberately loose: the velocity sample predates the gap, so braking
-- or a corner legitimately undershoots it.
local STALL_TRAVEL_RATIO = 0.5

-- ── snapshots ─────────────────────────────────────────────────────────────────────────────────
local SNAPSHOT_BUFFER_MAX = 32
local SNAPSHOT_MAX_AGE = 0.6   -- prune horizon, relative to render time
local MIN_SNAPSHOTS_KEPT = 4   -- the coast reads the newest PAIR; dropping to one disables it
-- Longest gap worth interpolating ACROSS. Two poses either side of a silence are not a segment the
-- kart travelled, they are two unrelated facts -- a parked training dummy stops streaming until it is
-- knocked, and lerping that replays the knock in slow motion. Above SNAPSHOT_MAX_AGE, so it only ever
-- fires on gaps pruning would have dropped anyway (at 0.25 it fired on ordinary packet loss instead,
-- turning a recoverable stutter into a 66-stud teleport).
local MAX_INTERP_SPAN = 0.7

-- Velocity rides the wire exactly (0.25 studs/s resolution), so nothing about it needs filtering.
-- The TURN RATES are still derived, and are stepped once per packet against the real inter-packet
-- interval -- blending them on frame dt made the filter's time constant depend on the viewer's fps.
local TURN_SMOOTH_TAU = 0.06
-- Contact invalidates the velocity a coast would run on, and the flag reaches us a trip after the
-- fact. Trust scales the coast DISPLACEMENT -- it is not a timebase, so it may move instantly.
local COLLIDE_CUT = 0.35
local COAST_TRUST_RECOVER = 3.0
-- A sender that has stopped entirely must not be left parked on its coasted overshoot (a settling
-- kart whose stream ends mid-descent would hang under the floor). Ease back onto the newest pose --
-- but ONLY when slow, because easing a MOVING kart back onto a stale snapshot draws it travelling
-- backward along its own velocity, then snapping forward when the snapshot is pruned.
local RECOVER_WINDOW = 0.3
local RECOVER_MAX_SPEED = 10

-- Tangent clamp for the Hermite. Velocity and Δposition can disagree violently -- a collision between
-- two poses, or a spoofed velocity (the broadcast bounds position, not velocity). Unclamped, a tangent
-- much larger than the segment sends the curve looping outside it; bounding each tangent's
-- contribution degrades to a straight lerp in exactly those cases.
local TANGENT_MAX = 1.5

local POSE_EPOCH_ATTR = "Kart_PoseEpoch"
local SPECTATE_LAG = 0.25 -- spectators have no local input to feel latency against, so depth is free

-- Live pins (Settings > Karts, staff only). Unset = the measured/policy default that ships.
local LAG_ATTR = "Kart_RenderDelay"   -- number: pin the whole lag, bypassing the estimator
local LEAD_ATTR = "Kart_Lead"         -- number: seconds of prediction; 0 = pure interpolation
local WARP_ATTR = "Kart_ClockWarp"    -- number: playback warp band; 0 = follow the target exactly
local CORRECTION_ATTR = "Kart_Correction" -- "smooth" | "raw"
local DEBUG_ATTR = "Kart_ClockDebug"
local RECOVERY_ATTR = "Kart_LossRecovery" -- "catchup" | "snap" | "absorb"
-- Studs of disagreement above which we stop sliding and teleport. Unset = the time-scaled ceiling;
-- a number pins it flat; math.huge (the "never" option) means always slide, however far behind.
local SNAP_DIST_ATTR = "Kart_SnapDistance"
-- Deliberately NOT routed through DebugFlags. That helper ANDs every Kart_<NAME> flag with Log's
-- LogVerbose, which is right for a build-time trace you arm once -- and wrong for a switch sitting in
-- a settings panel, where a toggle that prints nothing until a second hidden attribute is also set is
-- just a support call. LogVerbose additionally arms every OTHER kart flag at once and would bury this
-- under per-tick pose spam, which is the specific thing docs warn about.
local NETLOG_ATTR = "Kart_NetLog"
local NEAR_LEAD_ATTR = "Kart_NearLead" -- false = near rivals draw buffered like far ones

export type Snapshot = {
	t: number,
	pos: Vector3,
	vel: Vector3,
	yaw: number,
}

export type Pose = {
	pos: Vector3,
	yaw: number,
	vel: Vector3,       -- velocity AT the drawn instant (not at the newest packet)
	speed: number,      -- signed planar speed, for wheel spin / engine RPM
	vertVel: number,
	airVel: Vector3,
	yawRate: number,    -- smoothed, for KartPoseCache and the view's steer synthesis
	tier: number,
	drift: boolean,
	onGround: boolean,
	boost: boolean,
}

export type Handle = {
	step: (dt: number, focus: Vector3?) -> Pose,
	detach: () -> (),
}

export type Stat = { lag: number, stale: number, extrap: number, depth: number }

-- ── shared dispatch ───────────────────────────────────────────────────────────────────────────
-- KartPoseBroadcast is ONE batch per match layer per flush: a shared Base timestamp and an array of
-- packed per-kart poses. This single dispatcher unpacks it and fans each pose to the right kart by
-- Slot (the PoseSlot attribute). Our own slot has no handler -- OwnKartView draws that one.
local poseHandlers: { [number]: (pl: any, sendTime: number, serverNow: number) -> () } = {}
local dispatcherConnected = false

-- ARRIVAL RATE OF THE BATCH ITSELF. One batch per layer carries every kart, so a per-kart "time since
-- last pose" cannot tell a slow SENDER from a kart that stopped moving -- every kart on the layer
-- reports the same number either way. This is the sender's real cadence as received: at the flush rate
-- (PoseBatcher DEFAULT_HZ = 30) the grid is smooth, and anything materially below it is visible stutter
-- however close the camera is.
local batchIntervals: { number } = {}
local lastBatchAt: number? = nil
local BATCH_SAMPLES = 60

local function noteBatch()
	local now = os.clock()
	if lastBatchAt then
		table.insert(batchIntervals, now - lastBatchAt)
		if #batchIntervals > BATCH_SAMPLES then
			table.remove(batchIntervals, 1)
		end
	end
	lastBatchAt = now
end

--- Measured batches per second, and the worst gap in the recent window. 0 when nothing has arrived.
function RemoteKartNet.batchRate(): (number, number)
	local n = #batchIntervals
	if n == 0 then
		return 0, 0
	end
	local total, worst = 0, 0
	for _, v in batchIntervals do
		total += v
		if v > worst then
			worst = v
		end
	end
	return n / total, worst
end

local function epochNow(): number?
	local epoch = workspace:GetAttribute(POSE_EPOCH_ATTR)
	if typeof(epoch) ~= "number" then
		return nil -- pre-publish server, or a place without the kart service
	end
	return workspace:GetServerTimeNow() - epoch
end

local function ensureDispatcher()
	if dispatcherConnected then return end
	dispatcherConnected = true
	Net.KartPoseBroadcast.On(function(batch)
		local serverNow = epochNow()
		if serverNow == nil then return end
		noteBatch()
		local base = batch.Base
		for _, pl in batch.Poses do
			local handler = poseHandlers[pl.Slot]
			if handler then
				-- Per-pose send time on the shared server clock: batch Base minus this pose's own age.
				handler(pl, (base - pl.DTime) / 1000, serverNow)
			end
		end
	end)
end

-- ── shared lag target ─────────────────────────────────────────────────────────────────────────
-- ONE lag for the whole grid. A per-kart delay would desync the grid against itself -- two karts side
-- by side drawn at different instants have a relative position that is simply wrong -- so the worst
-- connection on screen sets the depth and everyone else is interpolated a little deeper, which costs
-- nothing.
local liveStale: { [number]: number } = {}
local liveDelay: { [number]: number } = {}
local sharedLag = MIN_LAG
local pinnedLag: number? = nil
local pinnedLead: number? = nil
local pinnedWarp: number? = nil
local correctionMode = "smooth"
local debugOn = false
local nearLeadOn = true

function RemoteKartNet.lag(): number
	return sharedLag
end

-- What a cast must rewind by: how far in the past opponents are actually drawn, AFTER prediction.
-- Never negative -- predicting the future is not the same as having seen it, and a cast may not be
-- resolved ahead of the server.
function RemoteKartNet.renderDelay(): number
	-- The ACTUAL drawn delay, not the intended one. When MAX_EXTRAP caps the target (a connection worse
	-- than the lead can cover) a kart is drawn further back than sharedLag - LEAD, and reporting the
	-- intention would under-rewind -- resolving a cast against a world the caster never saw. Worst kart
	-- on screen wins, for the same reason the lag itself is shared: over-rewinding is the safe error.
	local worst = math.max(sharedLag - (pinnedLead or LEAD), 0)
	for _, v in liveDelay do
		if v > worst then worst = v end
	end
	return worst
end

-- How far behind THIS owner's kart is drawn. Contact leads by it: renderDelay() is the grid's worst.
local delayByOwner: { [number]: number } = {}
function RemoteKartNet.delayFor(ownerUserId: number): number
	return delayByOwner[ownerUserId] or 0
end

-- Rolling record of everything that made a kart move in a way the player might notice. Counters for
-- the overlay, plus the last few lines for "what just happened".
export type Event = { at: number, kind: string, owner: number, detail: string }
local EVENT_KEEP = 12
local events: { Event } = {}
local counts = { snap = 0, catchup = 0, outage = 0, resync = 0, silence = 0 }
local netLog = false
local recoveryMode = "catchup"
local pinnedSnapDist: number? = nil

-- These eight are tuning pins a developer sets by hand; they used to be re-read on every render frame
-- by the KartNetLag bind, which is 480 attribute lookups a second to learn nothing.
local PINS: { [string]: () -> () } = {
	[DEBUG_ATTR] = function()
		debugOn = workspace:GetAttribute(DEBUG_ATTR) == true
	end,
	[NETLOG_ATTR] = function()
		netLog = workspace:GetAttribute(NETLOG_ATTR) == true
	end,
	[NEAR_LEAD_ATTR] = function()
		nearLeadOn = workspace:GetAttribute(NEAR_LEAD_ATTR) ~= false
	end,
	[LAG_ATTR] = function()
		local v = workspace:GetAttribute(LAG_ATTR)
		pinnedLag = if typeof(v) == "number" and v > 0 then v else nil
	end,
	[LEAD_ATTR] = function()
		local v = workspace:GetAttribute(LEAD_ATTR)
		pinnedLead = if typeof(v) == "number" and v >= 0 then v else nil
	end,
	[WARP_ATTR] = function()
		local v = workspace:GetAttribute(WARP_ATTR)
		pinnedWarp = if typeof(v) == "number" and v >= 0 then v else nil
	end,
	[SNAP_DIST_ATTR] = function()
		local v = workspace:GetAttribute(SNAP_DIST_ATTR)
		pinnedSnapDist = if typeof(v) == "number" and v > 0 then v else nil
	end,
	[CORRECTION_ATTR] = function()
		local v = workspace:GetAttribute(CORRECTION_ATTR)
		correctionMode = if type(v) == "string" then v else "smooth"
	end,
	[RECOVERY_ATTR] = function()
		local v = workspace:GetAttribute(RECOVERY_ATTR)
		recoveryMode = if type(v) == "string" then v else "catchup"
	end,
}

for attr, read in PINS do
	read()
	workspace:GetAttributeChangedSignal(attr):Connect(read)
end

local function record(kind: string, owner: number, detail: string)
	counts[kind] = (counts[kind] or 0) + 1
	table.insert(events, { at = os.clock(), kind = kind, owner = owner, detail = detail })
	while #events > EVENT_KEEP do
		table.remove(events, 1)
	end
	if netLog then
		warn(string.format("[KartNet] %-7s owner=%d  %s", kind, owner, detail))
	end
end

function RemoteKartNet.events(): ({ Event }, { [string]: number })
	return events, counts
end

local stats: { [number]: Stat } = {}
function RemoteKartNet.stats(): { [number]: Stat }
	return stats
end

-- os.clock() of the last pose accepted for an owner, for the "this kart is attached but nothing is
-- driving it" audit. Kept here rather than on the handle because the audit asks about owners it may
-- have no handle for -- a kart with no view at all is the case it exists to name.
local lastPoseAt: { [number]: number } = {}
function RemoteKartNet.lastPoseAt(ownerUserId: number): number?
	return lastPoseAt[ownerUserId]
end

local driverBound = false
local driverHolders = 0

local function releaseDriver()
	driverHolders -= 1
	if driverHolders > 0 or not driverBound then return end
	driverBound = false
	RunService:UnbindFromRenderStep("KartNetLag")
	table.clear(liveStale)
	table.clear(liveDelay)
	table.clear(delayByOwner)
	table.clear(stats)
end

-- Resolves the shared lag once a frame, before any kart's own bind reads it (First vs Camera-2).
local function ensureDriver()
	driverHolders += 1
	if driverBound then return end
	driverBound = true
	RunService:BindToRenderStep("KartNetLag", Enum.RenderPriority.First.Value, function()
		local lp = Players.LocalPlayer
		if pinnedLag then
			sharedLag = pinnedLag
			return
		end
		if lp ~= nil and lp:GetAttribute(Zones.ATTR) == Zones.Zone.Spectate then
			sharedLag = SPECTATE_LAG
			return
		end
		-- The worst kart on screen sets the depth. No slew here on purpose: this is a p95 over a
		-- ~1.5 s window, so it already moves slowly, and the render clock is the single smoother.
		local worst = 0
		for _, v in liveStale do
			-- SILENT KARTS DO NOT SET THE DEPTH. Past this a deeper buffer buys nothing -- the kart has
			-- no newer pose to wait for and is held frozen either way -- while the max here is shared, so
			-- one kart that stopped streaming (race over, parked, ghost tier) pinned the WHOLE grid at
			-- MAX_LAG. Measured: bufferDelay stuck at 0.350 for a full race, against 0.095-0.109 when
			-- every kart was live, i.e. every opponent drawn a third of a second in the past.
			if v <= SILENT_STALE and v > worst then
				worst = v
			end
		end
		sharedLag = math.clamp(worst + LAG_MARGIN, MIN_LAG, MAX_LAG)
	end)
end

-- ── helpers ───────────────────────────────────────────────────────────────────────────────────
-- Signed angle about Y from planar `a` to planar `b`, in the same sense MathUtil.yawRotate turns and
-- yaw increases. Zero when either side has no direction worth speaking of -- a stopped kart has no
-- heading of travel and normalising noise would invent one.
local function planarTurn(a: Vector3, b: Vector3): number
	local ax, az, bx, bz = a.X, a.Z, b.X, b.Z
	if (ax * ax + az * az) < 1e-4 or (bx * bx + bz * bz) < 1e-4 then
		return 0
	end
	return math.atan2(az * bx - ax * bz, ax * bx + az * bz)
end

-- Cubic Hermite using each end's true velocity as the tangent. Not about positional accuracy -- a
-- straight lerp is only ~0.3 studs off on a normal corner -- but about the DIRECTION of travel, which
-- a chord steps by 8-32 degrees at every packet boundary. That discontinuity 30x a second is what
-- makes a cornering opponent look polygonal; a Hermite segment is C1 continuous across the join.
local function hermite(p0: Vector3, v0: Vector3, p1: Vector3, v1: Vector3, h: number, s: number): Vector3
	local chord = (p1 - p0).Magnitude
	local m0, m1 = v0 * h, v1 * h
	if chord > 1e-4 then
		local limit = TANGENT_MAX * chord
		if m0.Magnitude > limit then m0 = m0.Unit * limit end
		if m1.Magnitude > limit then m1 = m1.Unit * limit end
	else
		m0, m1 = Vector3.zero, Vector3.zero -- it didn't move; don't let a tangent invent motion
	end
	local s2 = s * s
	local s3 = s2 * s
	return p0 * (2 * s3 - 3 * s2 + 1)
		+ m0 * (s3 - 2 * s2 + s)
		+ p1 * (-2 * s3 + 3 * s2)
		+ m1 * (s3 - s2)
end

local nextId = 0

-- `onCollide(speed, yaw)` fires when a pose carries the collision bit -- the view turns that into
-- sparks, a face hit and a chassis jolt. Everything else is pulled through `step`.
function RemoteKartNet.attach(poseSlot: number, ownerUserId: number, origin: Vector3, spawnCFrame: CFrame,
	onCollide: (number, number) -> ()): Handle

	nextId += 1
	local id = nextId
	ensureDispatcher()
	ensureDriver()

	local snapshots: { Snapshot } = {}
	local lastSendTime = -math.huge
	local renderClock: number? = nil
	local correctionPending = false

	local staleSamples: { number } = {}
	local staleCursor = 0
	local staleScratch: { number } = {}
	local staleCached: number? = nil
	local staleComputedAt = -math.huge

	local smoothYawRate: number? = nil
	local smoothVelTurn: number? = nil
	local collideUntil = 0
	local coastTrust = 1
	local lastGap = 0
	-- Widest snapshot interval seen since the last correction was applied -- normally one packet, after
	-- a drop the whole outage. Must be a MAX held until consumed, not simply the latest interval: an
	-- outage is followed by a BURST, so several poses land in one frame and the last of them carries an
	-- ordinary 33 ms gap. Taking that one would have sized the ceiling off the recovery instead of off
	-- the outage, and snapped exactly the case this exists to absorb.

	local _, spawnYaw = spawnCFrame:ToOrientation()
	local renderPos = spawnCFrame.Position
	-- Last frame's pose WITHOUT the correction folded in. The correction is measured against this so it
	-- cannot accumulate its own remainder.
	local idealPos = spawnCFrame.Position
	local renderYaw = spawnYaw
	local renderVel: Vector3? = nil
	local errorOffset = Vector3.zero
	local drawnLead = 0

	local tier, drifting, onGround, boosting = 0, false, true, false

	local function stalePercentile(): number?
		local n = #staleSamples
		if n < STALE_MIN_SAMPLES then
			return nil
		end
		table.clear(staleScratch)
		table.move(staleSamples, 1, n, 1, staleScratch)
		table.sort(staleScratch)
		return staleScratch[math.clamp(math.ceil(n * STALE_PERCENTILE), 1, n)]
	end

	local function onPose(pl: any, sendTime: number, _serverNow: number)
		-- One server clock for every kart makes send time strictly increasing per kart, so it orders
		-- and dedups directly. Drop anything not newer (a late or reordered batch).
		if sendTime <= lastSendTime then return end
		lastSendTime = sendTime

		local pos = MathUtil.decodePoseOffset(pl.PosX, pl.PosY, pl.PosZ, origin)
		local vel = MathUtil.decodePoseVel(pl.VelX, pl.VelY, pl.VelZ)
		local yaw = MathUtil.decodeYaw(pl.Yaw)
		local flags = pl.Flags
		-- Bit layout is PoseBatcher's; the two must move together. The tier owns bits 1-3 (0..7)
		-- because at two bits a tier-4 drift packed onto the drift bit and decoded as tier 0.
		local collided = (flags % 2) == 1
		tier = math.floor(flags / 2) % 8
		drifting = math.floor(flags / 16) % 2 == 1
		onGround = math.floor(flags / 32) % 2 == 1
		boosting = math.floor(flags / 64) % 2 == 1

		local newest = snapshots[#snapshots]
		if newest and sendTime > newest.t then
			local segDt = sendTime - newest.t
			lastGap = math.max(lastGap, segDt)
			-- Three packet intervals is where the coast starts doing real work rather than bridging
			-- ordinary jitter, so that is where a gap becomes worth naming -- and worth CLASSIFYING,
			-- because the two causes want opposite fixes and look identical until the next pose lands.
			--
			--   sender STALLED : its client hitched. OwnKartView caps its accumulator at 4 sim ticks
			--                    (66 ms) and DISCARDS the rest, so the sim barely advanced while the
			--                    wall clock ran on -- the kart arrives roughly where it already was.
			--                    Nothing on the wire was lost and no network setting helps; the fix is
			--                    frame time on the sending machine.
			--   packets  LOST  : the sender kept simulating, so it arrives about where its velocity
			--                    said it would. This is the one buffering and prediction are for.
			if segDt > OUTAGE_LOG_GAP then
				local moved = (pos - newest.pos).Magnitude
				local predicted = newest.vel.Magnitude * segDt
				local cause = if predicted > 1 and moved < predicted * STALL_TRAVEL_RATIO
					then "sender STALLED (its fps, not the network)"
					else "packets LOST in flight"
				record("outage", ownerUserId, string.format(
					"%.0f ms gap (~%d packets) -- moved %.0f of ~%.0f studs -> %s",
					segDt * 1000, math.floor(segDt * 30 + 0.5), moved, predicted, cause))
			end
			local blend = 1 - math.exp(-segDt / TURN_SMOOTH_TAU)
			local segYaw = MathUtil.shortestArcDelta(yaw, newest.yaw) / segDt
			smoothYawRate = if smoothYawRate then smoothYawRate + (segYaw - smoothYawRate) * blend else segYaw
			-- The arc the POSITION travels is swept by the velocity vector's own turn rate, not by yaw.
			-- Those agree while the kart grips and diverge by the slip angle the instant it DRIFTS --
			-- which is the definition of a drift. Steering the coast with yaw rate curled the predicted
			-- path inward through every slide, so every packet landed disagreeing.
			local segTurn = planarTurn(newest.vel, vel) / segDt
			smoothVelTurn = if smoothVelTurn then smoothVelTurn + (segTurn - smoothVelTurn) * blend else segTurn
		end

		lastPoseAt[ownerUserId] = os.clock()
		table.insert(snapshots, { t = sendTime, pos = pos, vel = vel, yaw = yaw })
		while #snapshots > SNAPSHOT_BUFFER_MAX do
			table.remove(snapshots, 1)
		end

		-- Truth just landed and it will disagree with whatever we drew. `step` measures that once, next
		-- frame, and bleeds it off rather than showing it.
		correctionPending = true

		if collided then
			collideUntil = os.clock() + COLLIDE_CUT
			onCollide(if renderVel then renderVel.Magnitude else 0, yaw)
		end
	end
	poseHandlers[poseSlot] = onPose

	local pose: Pose = {
		pos = renderPos, yaw = renderYaw, vel = Vector3.zero, speed = 0,
		vertVel = 0, airVel = Vector3.zero, yawRate = 0,
		tier = 0, drift = false, onGround = true, boost = false,
	}

	local function step(dt: number, focus: Vector3?): Pose
		local serverNow = epochNow()
		local newest = snapshots[#snapshots]
		if serverNow == nil or newest == nil then
			pose.pos, pose.yaw = renderPos, renderYaw
			return pose
		end

		-- The one measurement. Sampled per frame rather than per packet: what the buffer has to cover
		-- is how stale the freshest pose IS at the moment we draw, which includes the wait between
		-- arrivals -- measuring only on arrival systematically misses the second half of every gap.
		local stale = serverNow - newest.t
		if stale >= 0 and stale < STALE_SAMPLE_MAX then
			staleCursor = (staleCursor % STALE_WINDOW) + 1
			staleSamples[staleCursor] = stale
		end
		local nowClock = os.clock()
		if nowClock - staleComputedAt >= STALE_RECOMPUTE then
			staleComputedAt = nowClock
			staleCached = stalePercentile()
		end
		liveStale[id] = staleCached or stale

		if nowClock < collideUntil then
			coastTrust = 0
		elseif coastTrust < 1 then
			coastTrust = math.min(1, coastTrust + COAST_TRUST_RECOVER * dt)
		end

		-- TARGET. A fixed offset behind a clock both ends share, so it is smooth by construction --
		-- there is no estimator stepping underneath it. Then capped so we never draw further past the
		-- newest real pose than MAX_EXTRAP, which is what makes a bad connection degrade into visible
		-- lag rather than into invented positions.
		local targetT = math.min(serverNow - sharedLag + (pinnedLead or LEAD), newest.t + MAX_EXTRAP)

		local warp = pinnedWarp or WARP
		if renderClock == nil or math.abs(targetT - renderClock) > RESYNC or warp <= 0 then
			if renderClock ~= nil and warp > 0 then
				record("resync", ownerUserId, string.format("render clock reseeded, was %.0f ms off",
					math.abs(targetT - renderClock) * 1000))
			end
			renderClock = targetT
		else
			-- Follow as a RATE, never as a position: the target carries a per-packet sawtooth (newest.t
			-- steps) and tracking it directly would hand that straight to every kart at once.
			local rate = math.clamp(1 + (targetT - renderClock) / CATCHUP, 1 - warp, 1 + warp)
			renderClock += dt * rate
		end
		-- HARD CEILING, not just a target. The clock advances at ~1x real time on its own, so while a
		-- sender is stalled (target frozen at the cap) it sails straight past it -- and afterwards it can
		-- only come back at the warp rate, which is 2%. Measured: ~320 ms of overshoot per stall, needing
		-- ~16 s to bleed off. With stalls arriving every few seconds it never bleeds off at all: the clock
		-- ratchets forward, every kart ends up drawn permanently at the extrapolation cap, and every
		-- arriving packet is then a correction. That is a slow, compounding version of the exact symptom
		-- this was chasing, and no amount of tuning the absorber reaches it.
		--
		-- Clamping is safe where warping back is not: the clock HOLDS at the ceiling instead of jumping,
		-- which is honest -- past the cap we have no data and the kart should stop advancing. The moment
		-- a pose lands the ceiling moves and the clock follows it immediately, with nothing to unwind.
		renderClock = math.min(renderClock :: number, newest.t + MAX_EXTRAP)
		local renderT = renderClock :: number
		-- BOUNDED, because a SILENT sender's entry otherwise grows forever: the render clock holds at
		-- newest.t + MAX_EXTRAP while serverNow keeps running, so a kart that stopped streaming (race
		-- over, parked, a bot dropped to the ghost tier) adds a second of "delay" per second of silence.
		-- renderDelay() takes the max across every kart, so ONE of those sets the cast rewind for the
		-- whole grid -- measured at 36 SECONDS after half a minute parked. Past the cap we are not
		-- drawing a kart further behind, we are drawing a kart that is not moving.
		liveDelay[id] = math.clamp(serverNow - renderT, 0, MAX_LAG + MAX_EXTRAP)

		local newPos, newYaw = renderPos, renderYaw

		-- Straddling pair (linear scan from newest; the buffer is <= 32).
		local s1: Snapshot?, s2: Snapshot? = nil, nil
		for i = #snapshots, 1, -1 do
			if snapshots[i].t <= renderT then
				s1, s2 = snapshots[i], snapshots[i + 1]
				break
			end
		end

		if s1 and s2 and (s2.t - s1.t) > MAX_INTERP_SPAN then
			-- Two poses either side of a silence. The kart got there in one event; easing across would
			-- replay it in slow motion for as long as the sender happened to be quiet.
			record("silence", ownerUserId, string.format("%.0f ms silence jumped, %.0f studs",
				(s2.t - s1.t) * 1000, (s2.pos - s1.pos).Magnitude))
			newPos, newYaw = s2.pos, s2.yaw
			renderVel = nil
			smoothYawRate, smoothVelTurn = nil, nil
		elseif s1 and s2 then
			local span = s2.t - s1.t
			local alpha = math.clamp(if span > 1e-4 then (renderT - s1.t) / span else 0, 0, 1)
			newPos = hermite(s1.pos, s1.vel, s2.pos, s2.vel, span, alpha)
			newYaw = s1.yaw + MathUtil.shortestArcDelta(s2.yaw, s1.yaw) * alpha
			renderVel = s1.vel:Lerp(s2.vel, alpha)
		elseif s1 then
			-- Past the newest pose: coast. Affine in gapT -- no decay curve, because gapT is already
			-- bounded by MAX_EXTRAP above and bending the curve inside the healthy range is what
			-- produced a packet-rate sawtooth of v * (gapT - extrapTime(gapT)) on every axis.
			-- Bound the HORIZON, not only the resulting distance. renderClock keeps advancing at ~1x
			-- through a stall (the warp band cannot stop it), so gapT grows without limit -- and it
			-- feeds the swept angle as well as the distance, so a long outage rotated the coast
			-- velocity through tens of degrees of pure fiction before the distance clamp ever spoke.
			local gapT = math.clamp(renderT - s1.t, 0, MAX_EXTRAP)
			local vel = s1.vel
			local swept = (smoothVelTurn or 0) * gapT
			-- Rotating the velocity by HALF the swept angle is the standard chord approximation, exact
			-- to O((wt)^3). yawRotate leaves Y alone, so vertical velocity is not turned.
			local coastVel = if math.abs(swept) > 1e-4 then MathUtil.yawRotate(vel, swept * 0.5) else vel
			local disp = coastVel * (gapT * coastTrust)
			if disp.Magnitude > MAX_COAST_DIST then
				disp = disp.Unit * MAX_COAST_DIST
			end
			-- A sender that has STOPPED must not be parked on its overshoot; one that is merely between
			-- packets must not be dragged backward along its own velocity. Speed is the discriminator,
			-- and STALENESS is the clock -- not gapT, which MAX_EXTRAP caps at 0.12 so it could never
			-- reach the end of the window and a settled kart stayed stuck on 40% of its coast forever.
			local recover = if vel.Magnitude > RECOVER_MAX_SPEED
				then 0
				else math.clamp((stale - MAX_EXTRAP) / RECOVER_WINDOW, 0, 1)
			newPos = (s1.pos + disp):Lerp(s1.pos, recover)
			newYaw = s1.yaw + (smoothYawRate or 0) * gapT * coastTrust * (1 - recover)
			renderVel = coastVel
		else
			local s = snapshots[1]
			newPos, newYaw = s.pos, s.yaw
			renderVel = s.vel
		end

		-- CORRECTION ABSORPTION. Anchored on idealPos (the UNOFFSET pose drawn last frame), and
		-- ACCUMULATED rather than replaced: the drawn pose is idealPos + errorOffset, so dropping an
		-- offset that has not finished decaying moves the kart by exactly that remainder in one frame.
		-- At 30 Hz packets against TAU 0.08 that remainder is 66% of it, every packet -- the snap was
		-- never the correction, it was the discarded part of the previous one.
		local didSnap = false
		local snapCeiling = ERROR_SMOOTH_MAX
		if correctionPending then
			correctionPending = false
			local jump = (idealPos + (renderVel or Vector3.zero) * dt) - newPos
			-- "snap" is the pre-fix behaviour (a flat ceiling, so a long outage teleports); "absorb"
			-- never snaps, so a real respawn slides across the map -- both are here to be felt, not
			-- shipped. "catchup" sizes the ceiling by how much time actually passed.
			local ceiling = if pinnedSnapDist then pinnedSnapDist
				elseif recoveryMode == "snap" then ERROR_SMOOTH_MAX
				elseif recoveryMode == "absorb" then CATCHUP_MAX
				else math.clamp(PLAUSIBLE_SPEED * lastGap, ERROR_SMOOTH_MAX, CATCHUP_MAX)
			snapCeiling = ceiling
			if correctionMode == "raw" or jump.Magnitude > ceiling then
				didSnap = correctionMode ~= "raw"
				if jump.Magnitude > ERROR_SMOOTH_MAX and correctionMode ~= "raw" then
					record("snap", ownerUserId, string.format(
						"%.0f studs shown raw (gap %.0f ms allowed only %.0f)",
						jump.Magnitude, lastGap * 1000, ceiling))
				end
				errorOffset = Vector3.zero -- pinned off, or a jump no elapsed time explains: snap
			else
				if jump.Magnitude > ERROR_SMOOTH_MAX then
					-- 3 tau is ~95% bled off, which is the duration a player would call "the slide".
					record("catchup", ownerUserId, string.format(
						"%.0f studs absorbed over ~%.0f ms (gap %.0f ms)",
						jump.Magnitude, ERROR_TAU_LARGE * 3 * 1000, lastGap * 1000))
				end
				errorOffset += jump
				if errorOffset.Magnitude > ceiling then
					errorOffset = errorOffset.Unit * ceiling
				end
			end
			lastGap = 0 -- consumed; the next correction is sized by its own gap
		end
		idealPos = newPos
		if errorOffset.Magnitude > 1e-4 then
			local mag = errorOffset.Magnitude
			local t = math.clamp((mag - ERROR_SMALL) / (ERROR_LARGE - ERROR_SMALL), 0, 1)
			local tau = math.max(ERROR_TAU_SMALL + (ERROR_TAU_LARGE - ERROR_TAU_SMALL) * t,
				mag / MAX_CATCHUP_SPEED)
			errorOffset *= math.exp(-dt / tau)
			newPos += errorOffset
		end

		-- On the drawn offset, not the timebase: distance moves far faster than the warp band can follow.
		local leadTarget = 0
		local rv = renderVel or Vector3.zero
		if nearLeadOn and focus and rv.X * rv.X + rv.Z * rv.Z >= NEAR_LEAD_MIN_SPEED * NEAR_LEAD_MIN_SPEED then
			local near = 1 - math.clamp(((newPos - focus).Magnitude - NEAR_LEAD_FULL) / (NEAR_LEAD_NONE - NEAR_LEAD_FULL), 0, 1)
			leadTarget = math.min(liveDelay[id], NEAR_LEAD_MAX) * near
		end
		drawnLead += (leadTarget - drawnLead) * (1 - math.exp(-dt / NEAR_LEAD_TAU))
		if drawnLead > 1e-3 and renderVel then
			local disp = (renderVel :: Vector3) * drawnLead
			if disp.Magnitude > MAX_COAST_DIST then
				disp = disp.Unit * MAX_COAST_DIST
			end
			newPos += disp
			newYaw += math.clamp((smoothYawRate or 0) * drawnLead, -NEAR_LEAD_MAX_YAW, NEAR_LEAD_MAX_YAW)
		end
		delayByOwner[ownerUserId] = math.max(liveDelay[id] - drawnLead, 0)

		-- Reset the smoothing state when we actually SNAPPED, rather than on an independent distance
		-- test. Those two disagreed once the absorb ceiling could reach 400: an absorbed correction
		-- keeps the drawn pose continuous (that is the whole point) but still moved it further than
		-- TELEPORT_THRESHOLD, so the reset fired on the smooth path and threw away the turn-rate
		-- estimates mid-slide. The distance test is kept only as a backstop for a drawn jump nothing
		-- else explained.
		if didSnap or (newPos - renderPos).Magnitude > math.max(TELEPORT_THRESHOLD, snapCeiling) then
			errorOffset = Vector3.zero
			renderVel = nil
			smoothYawRate, smoothVelTurn = nil, nil
			renderClock = nil -- re-seed rather than warp across a respawn
		end
		renderPos, renderYaw = newPos, newYaw

		while #snapshots > MIN_SNAPSHOTS_KEPT and snapshots[1].t < renderT - SNAPSHOT_MAX_AGE do
			table.remove(snapshots, 1)
		end

		local v = renderVel or Vector3.zero
		local facing = MathUtil.forwardFromYaw(renderYaw)
		local planar = Vector3.new(v.X, 0, v.Z)
		local fwd = planar.X * facing.X + planar.Z * facing.Z
		pose.pos, pose.yaw, pose.vel = renderPos, renderYaw, v
		pose.speed = if fwd >= 0 then planar.Magnitude else -planar.Magnitude
		pose.vertVel, pose.airVel = v.Y, planar
		pose.yawRate = smoothYawRate or 0
		pose.tier, pose.drift, pose.onGround, pose.boost = tier, drifting, onGround, boosting

		if debugOn then
			stats[ownerUserId] = {
				lag = sharedLag,
				stale = stale,
				extrap = math.max(renderT - newest.t, 0),
				depth = #snapshots,
			}
		else
			stats[ownerUserId] = nil
		end
		return pose
	end

	local detached = false
	local function detach()
		if detached then return end
		detached = true
		if poseHandlers[poseSlot] == onPose then
			poseHandlers[poseSlot] = nil
		end
		liveStale[id] = nil
		liveDelay[id] = nil
		delayByOwner[ownerUserId] = nil
		stats[ownerUserId] = nil
		lastPoseAt[ownerUserId] = nil
		releaseDriver()
	end

	return { step = step, detach = detach }
end

return RemoteKartNet
