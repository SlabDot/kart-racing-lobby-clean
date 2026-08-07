	--!strict
	-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
	--@title: RemoteKartView
	--[[
	Spectator view of someone else's kart. Body is anchored; the driver publishes its
	post-tick pose at POSE_SEND_HZ via KartPoseBroadcast, and each render frame we draw the kart
	at (now - RENDER_DELAY) by interpolating the two straddling snapshots. The driver's
	character is welded to the server-owned Body, so we re-pin its HRP to the seat locally
	each frame (driver-pin bind) to track the delayed pose. Cosmetics read state.*.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Players = game:GetService("Players")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Zones = require(Shared:WaitForChild("Zones"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Sim"):WaitForChild("Tick"))
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
local KartSkinConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("KartSkinConfig"))
local Types = require(Kart:WaitForChild("Types"))
local SurfaceFollow = require(Kart:WaitForChild("Sim"):WaitForChild("Surface"):WaitForChild("SurfaceFollow"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local KartAnim = require(Kart:WaitForChild("KartAnim"))

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local WheelAnimator = Import("WheelAnimator")
local TurretAnimator = Import("TurretAnimator")
local ChassisTilt = Import("ChassisTilt")
local KartFX = Import("KartFX")
local NitroFlames = Import("NitroFlames")
local WheelTrails = Import("WheelTrails")
local CollisionFX = Import("CollisionFX")
local KartFace = Import("KartFace")
local KartFumes = Import("KartFumes")
local TankSlam = Import("TankSlam")
local EngineAudio = Import("EngineAudio")
local getLocalFocusPosition = require(script.Parent:WaitForChild("RemoteKartView_FocusPosition"))

-- Render each kart RENDER_DELAY in the past so there's always a future snapshot to interpolate INTO
-- -- absorbs jitter / packet loss / reordering at the cost of fixed latency.
--
-- REFERENCE SPEEDS (measured off KartConfigs, not guessed -- the comments here used to say 220, which
-- is nothing in particular): Default kart cruises ~159 studs/s with a full coin stack, may legally
-- AVERAGE ~255 in the catch-up band, and PEAKS ~318 on a boost. Heavy is 103 / 182 / 243. Use 255 for
-- "racing pace" and 318 for any bound that has to hold in the worst case.
--
-- That latency is the whole cost of this scheme, and it is paid in STUDS: at 255 studs/s, 0.10s puts
-- every opponent 25 studs behind where they actually are, which is why a rival pulling ahead still
-- renders behind you. Two things below cut it -- the buffer is now sized to the jitter actually
-- measured rather than a fixed guess (JITTER_*), and EXTRAP_ATTR trades the remainder for prediction.
local RENDER_DELAY = 0.10
-- Spectators have no local input to feel latency against, so buffer depth is nearly free: 0.25 rides
-- out several dropped unreliable packets in a row instead of dropping onto the prediction
-- coast, which reads as a stutter/snap.
local SPECTATE_RENDER_DELAY = 0.25
-- Seconds of delay retargeted per second. Snapping the delay would jump render time and lurch every
-- kart at once; slewing warps playback ~35% off real speed for a beat instead, which reads as nothing.
local RENDER_DELAY_SLEW = 0.35
local SNAPSHOT_BUFFER_MAX = 32       -- ~0.5s of 60Hz packets
-- Floor on retained snapshots, independent of the time horizon. Prediction reads the newest PAIR, so
-- dropping to one snapshot silently disables it; 4 leaves slack for a late or reordered packet.
-- Raised from 4 for the auto-prediction self-measurement, which reaches back a full horizon (~85 ms)
-- plus one snapshot to take a yaw rate from. 4 spans only ~100 ms at 30 Hz, so the lookback missed
-- about as often as it hit and the fraction never got a stable error to work from. 8 is ~233 ms, still
-- well inside SNAPSHOT_MAX_AGE, and the buffer is a handful of small tables per kart.
local MIN_SNAPSHOTS_KEPT = 8
-- ...but the floor must never preserve an ANCIENT pose. Not every sender streams continuously:
-- a parked training dummy goes silent once settled and only streams again when knocked, so its buffer
-- becomes [pose from minutes ago, pose from now]. Keeping the stale one to satisfy the count floor is
-- worse than having no history at all -- see MAX_INTERP_SPAN. This cap outranks the floor.
local SNAPSHOT_MAX_AGE = 0.5
-- Longest gap worth interpolating ACROSS. Two poses either side of a silence are not a segment the
-- kart travelled, they are two unrelated facts; lerping between them walks the kart smoothly over a
-- gap it actually crossed in one instant -- a dummy knocked 30 studs slides there over 4 seconds
-- instead of being knocked. Past this, treat the newer pose as a discontinuity and jump to it.
--
-- Must sit ABOVE SNAPSHOT_MAX_AGE, so this only ever fires on gaps pruning would have dropped anyway.
-- At 0.25 it fired on PACKET LOSS instead: 8 dropped poses at 30Hz is a 0.30s gap, and jumping that
-- is a 66-stud teleport -- turning a recoverable stutter into the worst artifact in the system.
-- Interpolating across a lossy gap looks slightly slow; jumping across it looks broken.
local MAX_INTERP_SPAN = 0.6
-- Sender→local clock mapping. Biased toward the least-delayed packet (wire jitter must not push the
-- render time late) but SLEW-LIMITED in both directions, which is the part that used to be missing:
-- this ratcheted instantly down to any new minimum, so one early packet stepped the offset -- and the
-- offset feeds the render clock 1:1, so a single lucky packet lurched every kart on the grid. Falling
-- at CLOCK_FALL keeps the floor-seeking bias (down is 10x faster than up) while making the timebase
-- continuous. RESYNC is still the escape hatch for a real clock jump, which no slew should chase.
local CLOCK_LEAK = 0.002
local CLOCK_FALL = 0.02
local CLOCK_RESYNC = 1
local CLOCK_DEBUG_ATTR = "Kart_ClockDebug"
-- A position jump past this is a teleport (respawn/unstuck): hard-snap, don't lerp.
local TELEPORT_THRESHOLD = 60
-- PREDICTION HORIZON. Dead reckoning is exact for a moment and garbage for a second, so the coast is
-- linear up to EXTRAP_LINEAR and then asymptotic: velocity decays with EXTRAP_DECAY_TAU rather than
-- being held, so displacement approaches v*(LINEAR+TAU) and stops there instead of running away.
--
-- The old rule was a hard cap at 0.2 s, which at this game's real peak (318 studs/s -- Default kart,
-- full coins, catch-up band, boost; NOT the ~220 the surrounding comments used to assume) is 64 studs
-- of pure guess. Worse, past the cap the coast FROZE, and EXTRAP_RECOVER is disabled above 10 studs/s,
-- so a fast kart held a 64-stud lie until the next packet -- and 64 is over ERROR_SMOOTH_MAX, so the
-- correction was then shown RAW. That is the packet-loss teleport, manufactured by the cap meant to
-- prevent it.
--
-- Sized so the asymptote lands just under ERROR_SMOOTH_MAX at peak speed: 318 * (0.10 + 0.03) = 41.3
-- studs. That is the invariant worth keeping -- however long the gap, the eventual correction is
-- always small enough to be absorbed rather than snapped. Retune ERROR_SMOOTH_MAX with this.
--
-- LINEAR MUST COVER THE WHOLE HEALTHY GAP, and 0.066 did not. The old note here read "two packet
-- intervals at 30 Hz, so ordinary prediction is untouched" -- but gapT is renderT - newest.t, and at
-- extrapolation 1 that is the one-way TRIP plus up to one packet interval, not the packet age alone.
-- Measured: trip 0.04 puts 22% of every packet cycle inside the decay, trip 0.06 puts 82%, trip 0.08
-- puts 100%. So the safety net meant for a starve was running in normal play on any ordinary
-- connection.
--
-- That buzzes, and it has to: the drawn pose is newest.pos + v * extrapTime(gapT), so continuity
-- across a packet boundary (where newest.t steps by one interval and newest.pos steps with it)
-- requires extrapTime to be AFFINE. Any sublinear stretch shows up as a packet-rate sawtooth of
-- exactly v * (gapT - extrapTime(gapT)) -- on every axis. Measured at racing pace: 0.2 studs at trip
-- 0.04, 2.4 at 0.06, 6.0 at 0.08. Y-judder reads as a kart vibrating; X/Z judder reads as one
-- lagging, which is why this hid for so long.
--
-- 0.10 covers trip + one 30 Hz interval up to a 67 ms trip, which zeroes the sawtooth outright there
-- and cuts it ~9x above it. Going further (0.13 -> asymptote 50.9 studs at peak) would need
-- ERROR_SMOOTH_MAX up near TELEPORT_THRESHOLD, so this is the knee, not a cap worth raising.
local EXTRAP_LINEAR = 0.10
local EXTRAP_DECAY_TAU = 0.03
-- A sender can stop streaming entirely (a settled dummy goes silent once still), so the coasted
-- overshoot must not become the parked pose — after the coast cap the view eases back onto the
-- newest snapshot over this window. Without it a downward last segment (UFO release settle)
-- parked the kart a few studs underground until the next packet.
local EXTRAP_RECOVER = 0.3
-- ...but ONLY for a sender that has actually stopped. Easing a MOVING kart back onto a snapshot that
-- is stale by construction draws it travelling BACKWARD along its own velocity: 0.2 * v studs of
-- reverse (36 at racing speed against 12 in the lobby), then a forward snap when the stale snapshot
-- is finally pruned. Holding the coast is wrong by at most the same distance and never reverses,
-- which is the half players actually see. Above this speed the recovery is off and the coast holds.
local EXTRAP_RECOVER_MAX_SPEED = 10
-- ADAPTIVE BUFFER. A fixed delay pays for the worst network you might have, on every network you
-- actually have. Size it to measured batch inter-arrival instead: hold the recent gaps, take a high
-- percentile (the standard target -- cover ~95% of arrivals, let the rare straggler coast), and add a
-- small margin. On a steady 30Hz stream that lands near 40 ms rather than 100, and the 60 ms saved is
-- 13 studs of lag removed for free -- no prediction, no artifacts, just not over-buffering.
local JITTER_WINDOW = 60          -- gaps retained (~2s at 30Hz)
local JITTER_PERCENTILE = 0.95
local JITTER_MARGIN = 0.010
local JITTER_MIN_DELAY = 0.035    -- never thinner than ~one packet; below this a single drop shows
local JITTER_MAX_DELAY = 0.140    -- never fatter than the old fixed value plus a little
local JITTER_MIN_SAMPLES = 20     -- until then, the old fixed delay

-- EXTRAPOLATION. Fraction of the remaining buffer traded for prediction: 0 = pure interpolation (old
-- behaviour, always late), 1 = render at present (never late, wrong through corners). Live-tunable
-- next to Kart_RenderDelay. Errors this buys back are second-order -- roughly 1 stud of turn error per
-- 100 ms at 60 deg/s -- against ~20 studs of lag removed, but it IS the setting that can look wrong,
-- so it ships partial.
local EXTRAP_ATTR = "Kart_Extrapolate"
-- 0.85 rather than 1.0: measured against a cornering kart, the last 15% buys ~1 stud of accuracy and
-- costs ~25% more correction jerk, because prediction error grows with the horizon while the lag it
-- removes is already nearly gone. 0.85 sits at the knee -- ~5 studs at 255 studs/s, under half a kart
-- length, with the drawn path still smoother than the pre-adaptive-buffer original.
-- ...and a fixed 0.85 then kept visibly snapping in play, which is the textbook failure mode rather
-- than a surprise: prediction buys 40-60 ms of freshness and pays for it with a correction snap every
-- time direction changes sharply, and a kart racer changes direction sharply at every corner and every
-- collision. But a FIXED fraction was always the wrong shape -- how far a kart can be predicted safely
-- depends on that kart's connection and on what it is doing right now, and the honest answer is
-- measurable rather than guessable. Hence the auto loop below; Kart_Extrapolate now only PINS it.
--
-- AUTO-PREDICTION. Leaving Kart_Extrapolate unset runs this, which is the shipped behaviour.
--
-- Every packet we re-run the prediction we WOULD have made for the instant it describes, from older
-- snapshots, and compare against the pose that actually arrived. That is an exact error signal for
-- free -- no extra bandwidth, no heuristics -- and the fraction is set from it.
--
-- Measured against this game's sim: with exact velocity + arc prediction, an 85 ms horizon costs
-- 0.0 studs on a straight, 0.3 accelerating, 0.5 through a steady corner, 0.7 on corner entry, 2.3 on
-- a hard brake -- and 21.7 on a wall impact. Everything except contact is under a stud. That is the
-- whole reason this is viable now and wasn't before: prediction used to run on velocity differentiated
-- off a 0.25-stud grid, so the horizon multiplied noise. It runs on the driver's own velocity now.
--
-- Budget in studs of prediction error we are willing to show. 2 sits well inside a kart length and
-- well inside ability hit radii (4-6), so a mispredicted kart is never far enough off to change an
-- outcome the server would disagree with.
local EXTRAP_ERROR_BUDGET = 2.0
-- The error estimate rises fast and decays slowly, so it behaves like a recent MAX rather than a mean.
-- A mean is the wrong statistic here: prediction quality is fine almost always and terrible for a few
-- packets around contact, and it is exactly those few that must move the fraction.
local EXTRAP_ERR_RISE = 0.05
local EXTRAP_ERR_FALL = 1.0
-- Fraction slew, per second, and deliberately ASYMMETRIC. The fraction feeds the render clock, so
-- stepping it would step the timebase -- the very thing RENDER_RATE_MIN/MAX exists to stop -- but the
-- two directions are not equally risky. Giving prediction UP must be gradual (it moves render time
-- forward, toward ground we haven't seen). Taking it AWAY is always safe: it moves render time back
-- toward poses that actually happened, and RENDER_RATE_MIN absorbs whatever the clock can't follow, so
-- the worst case is the kart briefly trailing rather than jumping.
--
-- Symmetric at 1.5/s the collision cut was decorative: 1 -> 0 took 0.67 s against a 0.35 s cut window,
-- so the fraction bottomed out around 0.88 and the impact was still predicted through. Releasing at
-- 6/s reaches zero in 0.17 s, comfortably inside the window it is supposed to serve.
local EXTRAP_ADAPT_RATE = 1.5
local EXTRAP_RELEASE_RATE = 6.0
-- A reported collision invalidates the velocity we would predict on, and the flag reaches us one trip
-- after the fact. Stop predicting outright for a beat rather than trying to model the impact.
local EXTRAP_COLLIDE_CUT = 0.35
-- LATENCY COMPENSATION. The buffer is only part of the lag: a pose is already one network trip old
-- when it lands, so rendering "at the newest packet" is still ~one-way-latency behind. That trip is
-- the LARGER share -- at 40 ms it is 8.8 studs of the ~12 that remain after the buffer is handed back.
--
-- One-way latency normally can't be measured from a one-way stream, but both ends share
-- GetServerTimeNow, and the wire carries send time as ms since Kart_PoseEpoch, so the client can
-- subtract the two directly. Ratcheted to the floor like the clock offset -- the minimum observed
-- trip is the honest one; anything above it is queueing, and predicting over queueing overshoots.
local POSE_EPOCH_ATTR = "Kart_PoseEpoch"
-- Leaks up at the same pace the clock offset does. An earlier 0.05 "so a worse route is followed
-- within seconds" was 25x too fast: the floor climbed between packets and got ratcheted back down by
-- the next quick one, and since the prediction horizon is built from it, that sawtooth moved the
-- render clock ~0.17 studs per frame -- stutter, from the timebase rather than the positions.
-- ...and the DOWNWARD move had the same defect in its purest form: it was instantaneous, so one
-- unusually quick packet stepped the horizon outright. Slew-limited now, same as the clock offset.
local LATENCY_LEAK = 0.004
local LATENCY_FALL = 0.02
local LATENCY_MAX = 0.25          -- never predict over more than this, however bad the connection
-- The render clock must advance like a clock: never backward, never in jumps. Every input feeding it
-- (jitter percentile, latency floor, the shared server clock re-syncing) moves in steps, and stepping
-- a TIMEBASE moves every kart at once, which reads as grid-wide stutter no per-kart position
-- smoothing can hide. Bound playback instead, and only hard-resync on a divergence no warp could close.
--
-- +-15% was NOT imperceptible, which is what the original claim got wrong: 15% is a whole gear of
-- apparent speed on a kart doing 255 studs/s, and because the inputs above used to step instantly the
-- clock sat ON a rail for long stretches rather than nudging between them -- so "opponents randomly
-- surge and drag" was the timebase, not the physics. Now that those inputs are slew-limited the clock
-- has far less to chase, so the rails can close to +-5%: still ~10x faster than any drift it must
-- track, and now genuinely below the threshold where a speed change reads as one.
local RENDER_RATE_MIN = 0.95
local RENDER_RATE_MAX = 1.05
-- Divergence is closed by WARPING, proportionally: rate = 1 + err/RENDER_CATCHUP, bounded above. The
-- previous rule clamped to the bounds and hard-snapped past 0.5s, but a timebase snap is a position
-- snap -- 0.5s is 110 studs at racing pace, the teleport you'd see rather than the desync it fixes.
-- Warping 0.5s away at 15% takes ~3s and is invisible; snapping it never is. The hard resync is kept
-- only for a divergence no amount of warping is a sane answer to (a real clock jump).
local RENDER_CATCHUP = 0.5
local RENDER_RESYNC = 1.0
-- A correction is absorbed into a decaying offset rather than shown. Deliberately NOT a lerp toward
-- the target: a first-order filter has steady-state error proportional to speed (v*tau), which at
-- racing pace would re-introduce the very lag this is removing. The offset decays to zero, so the
-- kart tracks its ideal path exactly once a correction has bled off.
local ERROR_SMOOTH_TAU = 0.08
-- Past this a disagreement is treated as a teleport and shown raw rather than smoothed. It is a
-- DISTANCE, so it shrinks as a time budget the faster the kart goes: at 255 studs/s the old 12 studs
-- was only 47 ms of prediction error, which a collision or hard brake clears easily -- so exactly the
-- moments prediction is worst were the moments smoothing switched itself off, and the correction
-- snapped. 30 covers ~118 ms at racing pace (94 ms at the 318 peak) while staying well under
-- TELEPORT_THRESHOLD, so a real respawn still snaps instead of sliding across the map.
--
-- The 4 studs of headroom over the coast asymptote are load-bearing: the invariant is that the
-- prediction coast can never produce a correction this smoothing refuses. That asymptote is
-- 318 * (EXTRAP_LINEAR + EXTRAP_DECAY_TAU) at peak speed, so this MUST be retuned whenever either
-- horizon constant moves -- 34 was the pair for LINEAR 0.066 (asymptote 30.5); LINEAR is 0.10 now, so
-- the asymptote is 41.3 and 34 would have put the single worst correction the system can generate back
-- on the snapping side of the gate. Still well under TELEPORT_THRESHOLD, so a real respawn snaps.
--
-- Precautionary rather than observed: simulating 0.4 s of total packet loss at racing pace, the
-- PER-FRAME correction stayed absorbed at 34 as well, because the absorber measures one frame of
-- disagreement (idealPos + v*dt vs the drawn pose) and never the accumulated divergence. The invariant
-- is about the worst case the shape permits, not the worst case that showed up in a sim.
local ERROR_SMOOTH_MAX = 44
-- Velocity derived from quantized positions carries ~+-7.5 studs/s of grid noise at 30Hz, which
-- becomes visible shimmer the moment it drives prediction. Filtered before use; the packet itself
-- doesn't carry velocity (PoseLite is position-only).
local VEL_SMOOTH_TAU = 0.06

-- Ground-tilt raycast re-sample interval for a kart we're merely watching go past; ~30Hz
-- (ChassisTilt smooths the normal) halves raycasts per visible kart. The kart a spectator is
-- actually FOLLOWING is sampled every frame instead -- it fills the screen, so its tilt gets the
-- same rate the driver's own sim runs at.
local GROUND_SAMPLE_INTERVAL = 1 / 30
-- TRAJECTORY PITCH. Below which the direction of travel is noise rather than a slope (a kart nudging
-- around the lobby), and above which it is trusted outright. Between them the two pitches cross-fade.
local TRAJ_PITCH_MIN_SPEED = 12
local TRAJ_PITCH_FULL_SPEED = 30
-- Cap on the normal's horizontal component, i.e. the steepest attitude this can ask for (~70 deg).
-- ChassisTilt clamps too; this keeps the rebuild below from ever taking a sqrt of a negative.
local MAX_TILT_COMPONENT = 0.94
-- Ease on the fitted plane, which only refreshes at GROUND_SAMPLE_INTERVAL. Short: it is bridging a
-- 33 ms sample gap, not damping a wobble -- the wobble is gone because the pitch no longer comes from
-- this at speed.
local FITTED_NORMAL_TAU = 0.05
-- Sanity net on a locally-resolved Y, NOT a tuning knob: local and wire describe the same delayed
-- instant so they agree in normal play, and a clamp that engages every frame is itself a
-- discontinuity (at 3 studs it fought a descending kart and rang). Loose enough to never bind on real
-- ground, tight enough that a plane fitted on ground the kart isn't over is a seam, not a fall.
local LOCAL_Y_MAX_DRIFT = 30
-- How fast a plane re-fit step is absorbed. Short: it is hiding a seam between two fits of the same
-- surface, not damping anything, and nothing accumulates behind it.
local GROUND_Y_SETTLE_TAU = 0.07

-- Tiered LOD: near (FX + 4-ray ground tilt), mid (same), far (no particles, no ground
-- sampling -- kart eases to flat, wheels + tilt smoothing stay on). FX currently run
-- through TILT_DIST; FX_DIST is kept for eventual near/mid FX tapering.
local FX_DIST = 120
local TILT_DIST = 350
local LOD_CHECK_INTERVAL = 0.25

local Net = require(ReplicatedStorage:WaitForChild("Net"))

local nextHandleId = 0

export type Handle = {
	onSnapshot: (snap: Types.Snapshot) -> (),
	detach: () -> (),
	failed: boolean?,
}

-- KartPoseBroadcast is now ONE batch per match layer per flush (PoseBatcher): a shared Base timestamp
-- and an array of packed per-kart poses. This single module-level dispatcher unpacks the array and fans
-- each pose to the right kart's handler by Slot (the PoseSlot attribute; each attach registers itself),
-- passing the batch Base. Our own slot has no handler (own kart uses OwnKartView), so it's dropped.
local poseHandlers: { [number]: (pl: any, base: number) -> () } = {}
local dispatcherConnected = false

-- Batch inter-arrival gaps. Measured HERE rather than per kart: one batch carries the whole grid, so
-- this is the actual delivery cadence the buffer has to absorb -- per-kart timing would just re-measure
-- the same packet N times.
local jitterGaps: { number } = {}
local jitterCursor = 0
local lastBatchAt: number? = nil
local jitterScratch: { number } = {}

-- One-way trip time, measured once per BATCH rather than per kart: every kart in a batch arrived in
-- the same packet, so they share a trip, and measuring it N times would just re-measure it.
local latencyFloor: number? = nil
local latencyAt: number? = nil

local function observeLatency(base: number, localNow: number)
	local epoch = workspace:GetAttribute(POSE_EPOCH_ATTR)
	if typeof(epoch) ~= "number" then
		return -- pre-publish server (or a place without the kart service): prediction covers buffer only
	end
	local trip = (workspace:GetServerTimeNow() - epoch) - base / 1000
	if trip ~= trip or trip < 0 or trip >= LATENCY_MAX then
		return
	end
	if latencyFloor == nil then
		latencyFloor = trip
	else
		local elapsed = math.max(localNow - (latencyAt or localNow), 0)
		latencyFloor = math.clamp(trip,
			latencyFloor - LATENCY_FALL * elapsed,
			latencyFloor + LATENCY_LEAK * elapsed)
	end
	latencyAt = localNow
end

-- The gap that covers JITTER_PERCENTILE of recent arrivals. nil until there's enough to mean anything.
-- Recomputed a few times a second, not per frame: sorting the window every frame both wasted the sort
-- and let the percentile flicker between neighbouring samples, and that flicker went straight into the
-- buffer target and out into the timebase.
local jitterCached: number? = nil
local jitterComputedAt = -math.huge
local JITTER_RECOMPUTE = 0.25

local function measuredJitter(atClock: number): number?
	if atClock - jitterComputedAt < JITTER_RECOMPUTE then
		return jitterCached
	end
	jitterComputedAt = atClock
	local n = #jitterGaps
	if n < JITTER_MIN_SAMPLES then
		jitterCached = nil
		return nil
	end
	table.clear(jitterScratch)
	table.move(jitterGaps, 1, n, 1, jitterScratch)
	table.sort(jitterScratch)
	local idx = math.clamp(math.ceil(n * JITTER_PERCENTILE), 1, n)
	jitterCached = jitterScratch[idx]
	return jitterCached
end

local function ensureDispatcher()
	if dispatcherConnected then return end
	dispatcherConnected = true
	Net.KartPoseBroadcast.On(function(batch)
		local arrivedAt = os.clock()
		if lastBatchAt then
			local gap = arrivedAt - lastBatchAt
			-- Ignore absurd gaps (alt-tab, a load hitch): they describe the client stalling, not the
			-- network, and would inflate the buffer for everyone else's benefit but nobody's.
			if gap < 1 then
				jitterCursor = (jitterCursor % JITTER_WINDOW) + 1
				jitterGaps[jitterCursor] = gap
			end
		end
		lastBatchAt = arrivedAt
		local base = batch.Base
		observeLatency(base, arrivedAt)
		for _, pl in batch.Poses do
			local handler = poseHandlers[pl.Slot]
			if handler then
				handler(pl, base)
			end
		end
	end)
end

-- Shared by every remote kart so they all render on ONE clock -- a per-kart delay would desync the
-- grid against itself mid-slew. Driven at RenderPriority.First so it settles before any kart's sync
-- bind (Camera-2) reads it this frame.
local activeRenderDelay = RENDER_DELAY
-- nil = auto (per-kart, measured). A number pins every kart to it -- the A/B knob.
local pinnedExtrapolation: number? = nil
-- Each attached kart publishes its current fraction here so renderDelay() can answer for the WHOLE
-- screen. Casts carry one aim time, but karts are now drawn at different instants, so the honest
-- answer is the LEAST-predicted one: rewinding further than a kart was predicted still resolves
-- against something the player saw, whereas rewinding less than they saw resolves against a world
-- that was never on screen. Conservative in the direction that can't invent hits.
local liveExtrapolation: { [number]: number } = {}
local delayDriverBound = false
local function ensureRenderDelayDriver()
	if delayDriverBound then return end
	delayDriverBound = true
	-- Kart_Extrapolate is deliberately NOT published with a default any more. Unset = auto (each kart
	-- runs its own measured fraction); setting it pins every kart to that number, which is what makes
	-- it useful for A/B testing -- 0 forces pure interpolation, 1 forces render-at-present.
	RunService:BindToRenderStep("KartRenderDelay", Enum.RenderPriority.First.Value, function(dt)
		local lp = Players.LocalPlayer
		local spectating = lp ~= nil and lp:GetAttribute(Zones.ATTR) == Zones.Zone.Spectate
		local target = if spectating then SPECTATE_RENDER_DELAY else RENDER_DELAY
		-- Drivers buy exactly the buffer their connection needs. Spectators keep the deep fixed one:
		-- they have no local input to feel latency against, so smoothness is worth more than currency.
		if not spectating then
			local jitter = measuredJitter(os.clock())
			if jitter then
				target = math.clamp(jitter + JITTER_MARGIN, JITTER_MIN_DELAY, JITTER_MAX_DELAY)
			end
		end
		-- Live tuning knob (same family as Kart_PoseHz): deeper = smoother but staler opponents.
		-- Pinning it also pins the adaptive sizing, which is what makes it useful for A/B testing.
		local override = workspace:GetAttribute("Kart_RenderDelay")
		if typeof(override) == "number" and override > 0 then
			target = override
		end
		local step = RENDER_DELAY_SLEW * dt
		activeRenderDelay = math.clamp(target, activeRenderDelay - step, activeRenderDelay + step)

		local ex = workspace:GetAttribute(EXTRAP_ATTR)
		pinnedExtrapolation = if typeof(ex) == "number" then math.clamp(ex, 0, 1) else nil
	end)
end

-- Effective prediction time for a gap of `gapT` -- linear, then asymptotic. See EXTRAP_LINEAR.
local function extrapTime(gapT: number): number
	if gapT <= EXTRAP_LINEAR then
		return gapT
	end
	return EXTRAP_LINEAR + EXTRAP_DECAY_TAU * (1 - math.exp(-(gapT - EXTRAP_LINEAR) / EXTRAP_DECAY_TAU))
end

-- Cubic Hermite between two snapshots, using each end's true velocity as the tangent. A straight lerp
-- is only ~0.3 studs off the real path on a normal corner (8.5-stud segments at 30Hz), so this is NOT
-- about positional accuracy -- it is about the DIRECTION of travel, which a chord steps by 8-32 deg at
-- every packet boundary. That discontinuity 30x a second is what makes a cornering opponent look
-- polygonal; a Hermite segment is C1 continuous across the join, so the motion is smooth.
--
-- TANGENT CLAMP: velocity and Δposition can disagree violently -- a collision between the two poses,
-- or a spoofed velocity (the broadcast doesn't validate it; PoseGuard bounds position, not velocity).
-- Unclamped, a tangent much larger than the segment sends the curve looping outside it. Bounding each
-- tangent's contribution to TANGENT_MAX x the chord degrades to a lerp in exactly those cases.
local TANGENT_MAX = 1.5

-- The attitude a kart climbing/descending a slope must be at, taken from the slope it is ACTUALLY
-- travelling rather than from geometry under it.
--
-- The 4-wheel plane fit is bistable at a ramp lip: between two samples the kart moves most of a
-- wheelbase, so wheels gain and lose the ramp and the fitted plane flips between flat and full ramp
-- angle. Smoothing that only trades wobble for mush, because the input itself is discontinuous.
-- The velocity is not -- it is the driver's own, replicated exactly, and interpolated C1 across the
-- segment. A kart going up a 20 deg ramp HAS a velocity 20 deg above horizontal; that is the pitch,
-- already measured, with no raycast and nothing to flip.
--
-- Roll still comes from the fitted plane: a banked corner is real geometry, and the direction of
-- travel is blind to it. So this takes pitch from one source and roll from the other and rebuilds a
-- unit normal from the two components.
local function trajectoryNormal(fitted: Vector3, vel: Vector3, yaw: number): Vector3
	local horiz = math.sqrt(vel.X * vel.X + vel.Z * vel.Z)
	local blend = math.clamp((horiz - TRAJ_PITCH_MIN_SPEED) / (TRAJ_PITCH_FULL_SPEED - TRAJ_PITCH_MIN_SPEED), 0, 1)
	if blend <= 0 then
		return fitted -- parked or crawling: the direction of travel says nothing about the surface
	end
	local travel = vel.Magnitude > 1e-3 and vel.Unit or nil
	if not travel then
		return fitted
	end
	-- Gram-Schmidt: the up-ish vector perpendicular to the travel direction, inside the vertical plane
	-- containing it. No trig and no sign convention to get backwards -- and it degenerates to yAxis
	-- exactly when the travel is level, which is what the flat should look like.
	local perp = Vector3.yAxis - travel * Vector3.yAxis:Dot(travel)
	if perp.Magnitude < 1e-3 then
		return fitted -- travelling straight up/down; there is no meaningful surface pitch
	end
	local nTraj = perp.Unit

	local fwd = MathUtil.forwardFromYaw(yaw)
	local right = Vector3.new(fwd.Z, 0, -fwd.X) -- SurfaceFollow's own convention
	local nf = nTraj:Dot(fwd) * blend + fitted:Dot(fwd) * (1 - blend)
	local nr = fitted:Dot(right)
	local mag2 = nf * nf + nr * nr
	local cap = MAX_TILT_COMPONENT * MAX_TILT_COMPONENT
	if mag2 > cap then
		local s = math.sqrt(cap / mag2)
		nf, nr = nf * s, nr * s
	end
	return (Vector3.yAxis * math.sqrt(math.max(1 - nf * nf - nr * nr, 0)) + fwd * nf + right * nr).Unit
end

-- Ground height at `pos` on the plane last fitted at `planeAt`. Exact on any flat surface, which is
-- what a ramp is, so the frames between raycasts track the slope instead of holding one height.
local function groundYAt(pos: Vector3, planeY: number, planeAt: Vector3, n: Vector3): number
	if n.Y <= 0.1 then
		return planeY -- near-vertical fit: walking it would divide the height away
	end
	return planeY - ((pos.X - planeAt.X) * n.X + (pos.Z - planeAt.Z) * n.Z) / n.Y
end

local function hermite(p0: Vector3, v0: Vector3, p1: Vector3, v1: Vector3, h: number, s: number): Vector3
	local chord = (p1 - p0).Magnitude
	local limit = TANGENT_MAX * chord
	local m0, m1 = v0 * h, v1 * h
	if chord > 1e-4 then
		if m0.Magnitude > limit then m0 = m0.Unit * limit end
		if m1.Magnitude > limit then m1 = m1.Unit * limit end
	else
		m0, m1 = Vector3.zero, Vector3.zero -- the kart didn't move; don't let a tangent invent motion
	end
	local s2 = s * s
	local s3 = s2 * s
	return p0 * (2 * s3 - 3 * s2 + 1)
		+ m0 * (s3 - 2 * s2 + s)
		+ p1 * (-2 * s3 + 3 * s2)
		+ m1 * (s3 - s2)
end

local RemoteKartView = {}

-- How far in the past opponents are currently drawn -- AFTER extrapolation, which is the whole point:
-- this is what the caster actually saw, and the ability cast path stamps casts with it so the server
-- rewinds to the same instant. Extrapolating to present and still claiming a 100 ms-old aim time would
-- have the server resolve hits against a world nobody was looking at. Never negative: predicting the
-- future is not the same as having seen it, and a cast may never be resolved ahead of the server.
function RemoteKartView.renderDelay(): number
	-- Both halves of the lag are handed back at the same rate, so what's left on screen is
	-- (trip + buffer) x (1 - extrapolation). At extrapolation 1 that is zero: the kart is drawn at
	-- the present and a cast aimed at it must be resolved against the present, not rewound.
	local ex = pinnedExtrapolation
	if ex == nil then
		-- Auto: answer for the least-predicted kart on screen (see liveExtrapolation).
		ex = 1
		local any = false
		for _, v in liveExtrapolation do
			any = true
			if v < ex then ex = v end
		end
		if not any then ex = 0 end
	end
	return math.max(((latencyFloor or 0) + activeRenderDelay) * (1 - ex), 0)
end

-- The raw buffer depth, for diagnostics that want to separate "how much buffer" from "how much of it
-- we gave back as prediction".
function RemoteKartView.bufferDelay(): number
	return activeRenderDelay
end

-- Measured one-way trip (nil until a batch has been timed against the shared clock).
function RemoteKartView.latency(): number?
	return latencyFloor
end

-- DIAGNOSTICS (workspace.Kart_ClockDebug). Per-kart clock health for the ClockDebug overlay: how far
-- behind the freshest pose we are actually drawing, and whether that is the intended render delay or
-- a desynced clock. Only written while the flag is on, so normal play pays one boolean test a frame.
export type ClockStat = { lag: number, depth: number, since: number, offset: number }
local clockStats: { [number]: ClockStat } = {}
local clockDebug = workspace:GetAttribute(CLOCK_DEBUG_ATTR) == true
workspace:GetAttributeChangedSignal(CLOCK_DEBUG_ATTR):Connect(function()
	clockDebug = workspace:GetAttribute(CLOCK_DEBUG_ATTR) == true
	if not clockDebug then
		table.clear(clockStats)
	end
end)

function RemoteKartView.clockStats(): { [number]: ClockStat }
	return clockStats
end

function RemoteKartView.attach(kartModel: Model, kartId: string): Handle
	nextHandleId = nextHandleId + 1
	-- Captured: nextHandleId is a module upvalue, so reading it later would give whatever the most
	-- recently attached kart got, not ours.
	local handleId = nextHandleId
	local syncBindName = "KartRemoteSync_" .. handleId
	local driverPinBindName = "KartDriverPin_" .. handleId

	local rootPart = kartModel:WaitForChild("Body", 30) :: BasePart?
	if not rootPart then
		warn("[RemoteKartView] Body did not replicate within timeout, attach failed")
		return { onSnapshot = function() end, detach = function() end, failed = true }
	end
	if not kartModel.PrimaryPart then
		kartModel.PrimaryPart = rootPart
	end

	-- The driver's seat (its KartSeatWeld pins the driver's HRP -- see DriverMount).
	local seatPart = kartModel:FindFirstChildOfClass("Seat")
	-- Name of the DriverMount seat weld (parented to the seat, Part1 = driver HRP).
	local SEAT_WELD_NAME = "KartSeatWeld"

	-- KartPoseBroadcast (Blink): this owner's pose updates, routed here by the module dispatcher
	-- (keyed on Owner). We overwrite Body.CFrame locally (anchored, so no replication), bypassing
	-- Roblox's ~20-30Hz anchored throttle that made remote karts look laggy. broadcastFolder (Events)
	-- is still used below for the vanilla KartAnimRelay.
	local ownerUserId = kartModel:GetAttribute("OwnerUserId")
	-- Pose-broadcast routing key (see kart.blink KartPose.Slot): the server sends this compact id
	-- instead of the UserId; we register our handler under it. Set server-side pre-parent, so present.
	local poseSlotAttr = kartModel:GetAttribute("PoseSlot")
	local poseSlot: number? = if typeof(poseSlotAttr) == "number" then poseSlotAttr else nil
	-- Anchor the broadcast quantizes position against (kart's spawn). Set server-side pre-parent, so
	-- it's replicated by the time Body is. Fallback to the current pose (≈ spawn at attach) only if a
	-- stale kart lacks it — a wrong origin just offsets this one remote kart, never gameplay.
	local poseOriginAttr = kartModel:GetAttribute("PoseOrigin")
	local poseOrigin: Vector3 = if typeof(poseOriginAttr) == "Vector3" then poseOriginAttr else rootPart.CFrame.Position
	local broadcastFolder = ReplicatedStorage:WaitForChild("Events", 30)

	-- Ride height/hitbox must come from the DISPLAYED model: a cosmetic skin swaps the model
	-- (e.g. Kart5 wearing the Kart8 body), whose wheel geometry differs from the base kartId's,
	-- so resolving off KartTemplates[kartId] sinks the kart. The replicated model's Name is the
	-- skin's template name; fall back to kartId when it isn't a skin.
	local templateModel = KartSkinConfig.findTemplate(ReplicatedStorage.KartTemplates, kartModel.Name)
		or KartSkinConfig.findTemplate(ReplicatedStorage.KartTemplates, kartId)
	local stats = KartConfigs.resolveForModel(kartId, templateModel or kartModel)
	local state = Tick.initialState(rootPart.CFrame, 0)
	local viewTrove = ModuleUtils.Trove.new()
	local cosmeticTrove: any? = nil
	local cosmeticsEnabled = false

	local synthInput: Types.Input = {
		tick = 0, steer = 0, throttle = false, brake = false, drift = false, slow = false,
	}
	local getInput = function() return synthInput end

	local function setCosmeticsEnabled(enabled: boolean)
		if cosmeticsEnabled == enabled then return end
		cosmeticsEnabled = enabled
		if not enabled then
			if cosmeticTrove then
				cosmeticTrove:Clean()
				cosmeticTrove = nil
			end
			return
		end
		local trove = viewTrove:Extend()
		cosmeticTrove = trove
		-- LOD only toggles the expensive particle FX (KartFX). ChassisTilt is attached
		-- permanently below: detaching it zeroes Body.PivotOffset and visibly flattens
		-- the kart when the viewer crosses the LOD threshold on a ramp.
		local fxHandle = KartFX.attach(kartModel, state, getInput)
		trove:Add(function() fxHandle.detach() end)
		-- Pipe flames driven by replicated boost state (BoostActive -> boostTimer) + drift.
		local nitroHandle = NitroFlames.attach(kartModel, state, false)
		trove:Add(function() nitroHandle.detach() end)
		local wheelTrailsHandle = WheelTrails.attach(kartModel, state, kartId)
		trove:Add(function() wheelTrailsHandle.detach() end)
		local fumesHandle = KartFumes.attach(kartModel, state)
		trove:Add(function() fumesHandle.detach() end)
		local slamHandle = TankSlam.attach(kartModel, state)
		trove:Add(function() slamHandle.detach() end)
		-- Rivals were silent: EngineAudio only ever attached to the own kart. The state written
		-- above carries everything its RPM model reads (velocity / onGround / drift / boostTimer),
		-- so it runs unchanged here in its remote mix. On the LOD trove deliberately — a whole grid
		-- of karts each holding engine loops is worth bounding, and this already tears down past
		-- TILT_DIST, well outside the ~150-stud audible field.
		local engineAudioHandle = EngineAudio.attach(kartModel, state, stats, true)
		trove:Add(function() engineAudioHandle.detach() end)
	end

	-- near / mid / far, set by updateCosmeticLOD, read by the render bind to gate
	-- the 4-wheel SurfaceFollow.
	local lodTier: string = "far"
	-- This is the kart a spectator is following, not one of the others in shot: it gets the driver's
	-- own sampling rate rather than the background throttle. Refreshed on the LOD tick, since it only
	-- changes when the watcher cycles targets.
	local focused = false

	-- GiantMode/MiniMode ride height. The sim reads state.hitboxScale, which a remote never has --
	-- the size arrives as the model's own scale, against the original the ability stashed. Without it
	-- a giant's resting height is computed for a normal kart and its wheels read as out of reach.
	local function currentSizeScale(): number
		local orig = kartModel:GetAttribute("Kart_OrigScale")
		if typeof(orig) ~= "number" or orig <= 0 then
			return 1
		end
		return kartModel:GetScale() / orig
	end

	local function updateCosmeticLOD()
		local lp = Players.LocalPlayer
		focused = lp ~= nil and typeof(ownerUserId) == "number"
			and MatchLayer.spectatedOwner(lp) == ownerUserId
		local focus = getLocalFocusPosition()
		if not focus or not kartModel.Parent then
			lodTier = "far"
			setCosmeticsEnabled(false)
			return
		end
		-- A followed kart is never background, whatever the camera's distance says: the spectator is
		-- looking straight at it, so it keeps every tier the local player's own kart would have.
		if focused then
			lodTier = "near"
			setCosmeticsEnabled(true)
			return
		end
		local d = (state.position - focus).Magnitude
		-- KartFX runs on both near AND mid (visible up to TILT_DIST) so remote karts
		-- keep their driving presence until they're true background.
		if d <= FX_DIST then
			lodTier = "near"
			setCosmeticsEnabled(true)
		elseif d <= TILT_DIST then
			lodTier = "mid"
			setCosmeticsEnabled(true)
		else
			lodTier = "far"
			setCosmeticsEnabled(false)
		end
	end

	-- Wheels always animate (cheap, useful at any distance).
	local wheelHandle = WheelAnimator.attach(kartModel, state, getInput, stats)
	viewTrove:Add(function() wheelHandle.detach() end)

	-- Collision FX permanent (not LOD-gated) so sparks/sound carry at any distance;
	-- triggered by the collided flag in KartPoseBroadcast.
	local collisionFxHandle = CollisionFX.attach(kartModel)
	viewTrove:Add(function() collisionFxHandle.detach() end)

	-- Face is model art, not an FX emitter, so it isn't LOD-gated either -- a kart going
	-- red across the track is exactly the read it exists for.
	local faceHandle = KartFace.attach(kartModel, state)
	viewTrove:Add(function() faceHandle.detach() end)

	-- Chassis tilt permanent too: LOD-detaching it sets PivotOffset to identity and
	-- flattens the kart at the threshold. Cheap (one bind), so always-on is free.
	-- Since it always runs and always overwrites Body.CFrame, ChassisTilt is the SINGLE
	-- writer: the render bind below only updates renderBasePose (the untilted target) and
	-- ChassisTilt writes base*tilt once, instead of both writing the welded assembly.
	local renderBasePose = rootPart.CFrame
	local tiltHandle = ChassisTilt.attach(kartModel, state, function() return renderBasePose end)
	viewTrove:Add(function() tiltHandle.detach() end)

	-- Each broadcast lands as a Snapshot; the render bind lerps the two straddling
	-- (now - RENDER_DELAY). Ordered by sender timestamp, not local arrival order.
	type Snapshot = {
		t: number,        -- send time on the server clock (batch Base - pose DTime), seconds
		pos: Vector3,
		vel: Vector3,     -- the driver's exact sim velocity AT this pose (no longer derived)
		yaw: number,
	}
	local snapshots: { Snapshot } = {}
	local lastSendTime: number = -math.huge
	local timeOffset: number? = nil  -- sender→local clock bridge, ratcheted to the latency floor
	local clockAt: number? = nil     -- when timeOffset was last updated, so the leak is rate-based
	local lastPacketAt: number = 0   -- local time of the newest pose, for the Kart_ClockDebug readout
	-- Prediction state. Velocity/yaw-rate are FILTERED estimates (the wire carries position only), and
	-- errorOffset is the not-yet-decayed part of the last correction.
	-- Velocity AT THE RENDERED INSTANT -- not at the newest packet. Those are ~a buffer apart, and the
	-- correction absorber uses this to work out where the kart should have travelled to this frame, so
	-- feeding it the newest packet's velocity charges the absorber for a difference that is just the
	-- buffer depth. Each render branch sets it alongside the position it draws.
	local renderVel: Vector3? = nil
	-- Auto-prediction state for THIS kart. predErr is the measured error at the live horizon (studs);
	-- wantExtrap is what that error says the fraction should be; autoExtrap is the slewed value the
	-- render clock actually uses; collideUntil suppresses prediction after a reported contact.
	local predErr = 0
	local wantExtrap = 0
	local autoExtrap = 0
	local collideUntil = 0
	local smoothYawRate: number? = nil
	local errorOffset = Vector3.zero
	local correctionPending = false
	local renderClock: number? = nil -- rate-limited render time; see RENDER_RATE_MIN/MAX

	local initialCFrame = rootPart.CFrame
	local _, initialYawValue = initialCFrame:ToOrientation()
	local renderPos = initialCFrame.Position
	-- Last frame's pose WITHOUT the correction offset folded in. The correction is measured against
	-- this rather than renderPos so it can't accumulate its own remainder -- see the absorber below.
	local idealPos = initialCFrame.Position
	local renderYaw = initialYawValue
	-- suspY is the rendered (cushioned) Y; renderPos.Y stays the raw target.
	local suspY = initialCFrame.Position.Y
	local suspYVel = 0
	-- Most-recent velocity (for wheel spin in WheelAnimator).
	local latestVel = 0
	-- Split of that same segment: no velocity rides the wire, and ChassisTilt's airborne arc pitch
	-- needs vertical and horizontal apart (latestVel is the full 3D magnitude).
	local latestVertVel = 0
	local latestAirVel = Vector3.zero
	-- Mini-turbo charge tier (0..3): rides the pose stream now, not an attribute. Latest-wins.
	local latestTier = 0
	-- ...and so do the three cosmetic bools that drive the flames, the drift jet and the jump flip.
	local latestDrift = false
	local latestOnGround = true
	local latestBoost = false
	-- Throttle timer for the 4-wheel ground tilt raycast (GROUND_SAMPLE_INTERVAL).
	local lastGroundSampleAt = 0
	-- What the raycast last fitted, kept apart from state.lastGroundNormal (the attitude ChassisTilt
	-- is actually given). The fit only refreshes on a sample; the attitude is rebuilt EVERY frame from
	-- it plus the trajectory, so the pitch moves at framerate off a continuous signal instead of
	-- stepping at the sample rate off a discontinuous one.
	local fittedNormal = Vector3.yAxis
	-- What the last raycast actually returned. fittedNormal chases it per frame so the ROLL is
	-- continuous too -- the fit only refreshes at GROUND_SAMPLE_INTERVAL, and a 30 Hz staircase in the
	-- roll would survive whatever we do to the pitch.
	local fittedTarget = Vector3.yAxis
	-- The plane the last raycast fitted: height, the XZ it was measured at, and its normal. Y is
	-- resolved off this every frame (groundYAt), so frames that didn't raycast still track the slope.
	-- The NORMAL kept here is the raw fit, not the eased fittedNormal -- easing is for how the body
	-- LOOKS; feeding it into the height walk would drift the geometry.
	local groundPlaneY: number? = nil
	local groundPlaneAt = Vector3.zero
	local groundPlaneN = Vector3.yAxis
	-- Absorbs the step when a re-fit disagrees with the plane it replaced. An OFFSET that decays, not
	-- a filter on the height: a filter settles with a standing error of (descent rate x tau), which on
	-- a ramp at racing speed is metres -- it sags into the LOCAL_Y_MAX_DRIFT clamp and rings against
	-- it. This is the same reason the positional correction above is an offset. Zero standing lag at
	-- any descent rate, because between re-fits there is nothing to correct.
	local groundYOffset = 0
	-- Which source drew the last frame's height, so a ground<->air switch can be absorbed rather than
	-- shown. nil = nothing drawn yet.
	local wasGroundedY: boolean? = nil
	local lastYTarget: number? = nil

	if typeof(ownerUserId) == "number" and poseSlot ~= nil then
		ensureDispatcher()
		ensureRenderDelayDriver()
		-- Blink guarantees field types, and the dispatcher already matched Slot, so no per-field
		-- validation here — just the ordering/interp bookkeeping the old listener did.
		local function onPose(pl, base)
			-- Per-pose send time on the server clock: batch Base minus this pose's age (DTime ms). Seq
			-- was dropped -- one server clock for every kart makes send time strictly increasing per
			-- kart, so it orders/dedups directly. Drop anything not newer (late/reordered batch).
			local sendTimeN = (base - pl.DTime) / 1000
			if sendTimeN <= lastSendTime then return end
			lastSendTime = sendTimeN
			-- Server-to-local clock offset. The absolute epoch cancels (this is a local↔server bridge),
			-- so only the SHAPE of the estimate matters -- and it has to be a floor, not a mean.
			-- `observed` is NOT the clock offset: it is offset + this packet's one-way latency + any
			-- hitch that delayed this handler. Averaging it (what this did) bakes MEAN latency into
			-- the offset permanently, and every spike pushes it later with a ~3.3s bleed-off at 1%
			-- per packet — at racing speed 0.1s of that is 22 studs of visible lag. Ratchet to the
			-- least-delayed packet seen instead and leak up only fast enough to track real drift.
			-- Same algorithm the server already uses to map the driver's clock (Inbound.poseSampleTime).
			local localNow = os.clock()
			local observed = localNow - sendTimeN
			if timeOffset == nil or math.abs(observed - timeOffset) > CLOCK_RESYNC then
				timeOffset = observed
			else
				local elapsed = math.max(localNow - (clockAt or localNow), 0)
				timeOffset = math.clamp(observed,
					timeOffset - CLOCK_FALL * elapsed,
					timeOffset + CLOCK_LEAK * elapsed)
			end
			clockAt = localNow
			lastPacketAt = localNow

			-- Truth just landed and it will disagree with whatever we predicted. The render bind
			-- measures that disagreement once, next frame, and bleeds it off rather than showing it.
			correctionPending = true

			-- Velocity (wheel spin) is derived from Δposition and steer (wheel turn) from yaw rate in
			-- the render bind / pullCosmeticState -- neither is sent. Position is i16 offsets from
			-- poseOrigin; yaw is u16; Flags packs Collided (bit0), DriftTier (bits1-2), then the
			-- cosmetic bools: Drifting (bit3), OnGround (bit4), BoostActive (bit5).
			local pos = MathUtil.decodePoseOffset(pl.PosX, pl.PosY, pl.PosZ, poseOrigin)
			local vel = MathUtil.decodePoseVel(pl.VelX, pl.VelY, pl.VelZ)
			local yaw = MathUtil.decodeYaw(pl.Yaw)
			local flags = pl.Flags
			local collided = (flags % 2) == 1
			latestTier = math.floor(flags / 2) % 4
			latestDrift = math.floor(flags / 8) % 2 == 1
			latestOnGround = math.floor(flags / 16) % 2 == 1
			latestBoost = math.floor(flags / 32) % 2 == 1

			-- Insert by t (usually an append; a stale packet could land mid-buffer).
			local snap: Snapshot = { t = sendTimeN, pos = pos, vel = vel, yaw = yaw }
			-- Velocity is now the driver's own, so there is nothing left to filter -- the old smoothing
			-- existed only because it was differentiated off a 0.25-stud grid. Yaw rate is still
			-- derived (steer isn't sent), stepped ONCE PER PACKET against the real inter-packet
			-- interval; it used to blend on the frame dt against a segment that only changes on
			-- arrival, which made the filter's time constant depend on the viewer's framerate.
			local newest = snapshots[#snapshots]

			-- SELF-MEASUREMENT. Re-run the prediction we WOULD have made for this instant, from the
			-- snapshot one full horizon back, and see how wrong it was. Measured AT the horizon rather
			-- than at one packet interval and scaled up: error grows with the square of the horizon, so
			-- scaling a 33 ms sample out to 85 ms would multiply its noise by ~7 as well as its signal.
			local horizon = (latencyFloor or 0) + activeRenderDelay
			if newest and horizon > 0.01 and #snapshots >= 2 then
				local target = sendTimeN - horizon
				local base: Snapshot?, after: Snapshot? = nil, nil
				for i = #snapshots, 1, -1 do
					if snapshots[i].t <= target then
						base, after = snapshots[i], snapshots[i + 1]
						break
					end
				end
				if base and after and after.t > base.t then
					local h = sendTimeN - base.t
					local rate = MathUtil.shortestArcDelta(after.yaw, base.yaw) / (after.t - base.t)
					local swept = rate * h
					local cv = if math.abs(swept) > 1e-4
						then MathUtil.yawRotate(base.vel, swept * 0.5)
						else base.vel
					local err = ((base.pos + cv * h) - pos).Magnitude
					local packetDt = math.max(sendTimeN - newest.t, 1e-3)
					-- Rises fast, decays slow: a recent MAX, not a mean. Prediction is fine almost
					-- always and awful for the few packets around contact, and those are the ones that
					-- have to move the fraction.
					local tau = if err > predErr then EXTRAP_ERR_RISE else EXTRAP_ERR_FALL
					predErr += (err - predErr) * (1 - math.exp(-packetDt / tau))
					-- Error scales with horizon^2, so the fraction that brings it to budget is the
					-- SQUARE ROOT of the ratio -- halving the fraction quarters the error.
					wantExtrap = if predErr > 1e-3
						then math.clamp(math.sqrt(EXTRAP_ERROR_BUDGET / predErr), 0, 1)
						else 1
				end
			end
			if collided then
				collideUntil = os.clock() + EXTRAP_COLLIDE_CUT
			end

			if newest and sendTimeN > newest.t then
				local segDt = sendTimeN - newest.t
				local segYawRate = MathUtil.shortestArcDelta(yaw, newest.yaw) / segDt
				local blend = 1 - math.exp(-segDt / VEL_SMOOTH_TAU)
				smoothYawRate = if smoothYawRate
					then smoothYawRate + (segYawRate - smoothYawRate) * blend
					else segYawRate
			end
			table.insert(snapshots, snap)
			-- Cap buffer size — drop oldest.
			while #snapshots > SNAPSHOT_BUFFER_MAX do
				table.remove(snapshots, 1)
			end

			if collided then
				if workspace:GetAttribute("Kart_CollisionLog") == true then
					print(string.format("[CollisionFX/Spectator] received collided=true for owner=%d", ownerUserId))
				end
				-- The pose stream carries only a collided BIT (no room for impact speed), so
				-- scale loudness by this kart's rendered speed — a stand-still nudge stays quiet.
				collisionFxHandle.trigger(latestVel)
				faceHandle.hit()
				-- No direction on the wire either, so recoil back along its own heading -- right for
				-- the wall/rear-end hits that dominate, and a plausible rock for the rest.
				ChassisTilt.jolt(kartModel, -MathUtil.forwardFromYaw(yaw), math.clamp(latestVel / 90, 0.2, 1))
			end
		end
		poseHandlers[poseSlot] = onPose
		viewTrove:Add(function()
			if poseHandlers[poseSlot] == onPose then
				poseHandlers[poseSlot] = nil
			end
		end)
	end

	-- Ability anim relay: the driver's one-shot KartAnim is rebroadcast here and
	-- stamped onto our state so the already-attached ChassisTilt plays the identical
	-- flip/spin. applyToState recomputes the os.clock deadline against our clock.
	if broadcastFolder and typeof(ownerUserId) == "number" then
		local animRelay = broadcastFolder:WaitForChild("KartAnimRelay", 5)
		if animRelay and animRelay:IsA("RemoteEvent") then
			viewTrove:Connect(animRelay.OnClientEvent, function(relayOwnerId, anim)
				if relayOwnerId ~= ownerUserId then return end
				if type(anim) ~= "table" then return end
				KartAnim.applyToState(state, anim)
			end)
		end
	end

	local lastYaw: number = initialYawValue
	local lastYawAt = os.clock()

	local function pullCosmeticState(now: number, posForCosmetics: Vector3, yawForCosmetics: number)
		state.position = posForCosmetics
		state.yaw = yawForCosmetics

		-- Velocity (wheel spin) is derived from Δposition in the render bind. velDirAngle isn't sent,
		-- so approximate it as facing -- spectator drift-slip visuals are cosmetic and minor.
		state.velocity = latestVel
		state.velDirAngle = yawForCosmetics
		state.verticalVel = latestVertVel
		state.airHorizontalVel = latestAirVel
		-- Publish speed as a LOCAL attribute (non-replicating) so consumers that read kart Speed on this
		-- client -- magnetizer, checkpoint arrow, Karts.getSpeed -- keep working now that the server no
		-- longer replicates Speed. Derived from Δposition; rounded (dedups the local set).
		kartModel:SetAttribute("Speed", math.round(latestVel))

		-- Contact pose, republished LOCALLY every frame (client SetAttribute doesn't replicate, same as
		-- Speed above). RemoteContactProvider reads Snap* to size kart-vs-kart contact, but the only
		-- writer was the server at respawn/unstuck -- so for a kart that is simply DRIVING the snap was
		-- stale, freshSnapPosition returned nil, and `rVelocity` fell back to Vector3.zero.
		--
		-- That meant every contact resolved against a target treated as STATIONARY, which inverts the
		-- rub-vs-bump gate in the commonest case in a race: running 250 behind someone doing 240 is a
		-- 10 studs/s closing speed -- a rub, full speed kept -- but measured against a stationary kart
		-- it reads 250 and lands as a bump. Publishing the interpolated pose and the driver's real
		-- velocity makes the closing speed true, which is what KartBumpMinClosing was tuned against.
		--
		-- Fresh every frame, so the staleness this file's own SNAP_MAX_AGE guard exists to catch can't
		-- arise from here.
		kartModel:SetAttribute("SnapPosition", posForCosmetics)
		kartModel:SetAttribute("SnapYaw", yawForCosmetics)
		kartModel:SetAttribute("SnapVelocity", renderVel or Vector3.zero)
		kartModel:SetAttribute("SnapYawRate", smoothYawRate or 0)
		kartModel:SetAttribute("SnapTimestamp", workspace:GetServerTimeNow())

		-- Effect-sync from the driver so spectators see the same FX. Off the POSE STREAM, not the
		-- replicated attributes: those sit behind Kart_ReplicateAttrs, and a missing OnGround attribute
		-- reads as `~= false` = grounded, which is what silently disabled every remote jump flip
		-- (ChassisTilt gates the trick on `not state.onGround`) along with the flames.
		state.drift = latestDrift
		state.onGround = latestOnGround
		state.boostTimer = if latestBoost then 1 else 0
		state.driftTier = latestTier
		-- Wall-ride: mirror the driver's roll-onto-wall (ChassisTilt reads these).
		state.wallRideActive = kartModel:GetAttribute("WallRide") == true
		local wallNormalAttr = kartModel:GetAttribute("WallRideNormal")
		state.wallRideNormal = if typeof(wallNormalAttr) == "Vector3" then wallNormalAttr else nil

		-- Steer (wheel turn) isn't sent -- estimate it from yaw rate (a turning kart has turned wheels).
		local dt = math.max(now - lastYawAt, 1 / 240)
		local yawDelta = MathUtil.shortestArcDelta(yawForCosmetics, lastYaw)
		synthInput.steer = math.clamp((yawDelta / dt) / 2.0, -1, 1)
		lastYaw = yawForCosmetics
		lastYawAt = now
	end

	-- Per-spectator ground tilt: sample at OUR rendered position, not the driver's.
	-- Extrapolation can offset renderPos, and the ground there can differ, so local
	-- sampling guarantees the tilt matches what this viewer sees.
	local groundRcParams = RaycastParams.new()
	groundRcParams.FilterType = Enum.RaycastFilterType.Exclude
	-- GOTCHA: exclude EVERY kart, not just this one, or the ground probe can hit a
	-- neighbour's anchored Body and return garbage normals. Rebuilt on Karts changes.
	local kartsFolder = workspace:WaitForChild("Karts", 30)
	local function rebuildGroundFilter()
		local exclude: { Instance } = { kartModel }
		if kartsFolder then
			for _, child in kartsFolder:GetChildren() do
				if child ~= kartModel then
					table.insert(exclude, child)
				end
			end
		end
		groundRcParams.FilterDescendantsInstances = exclude
	end
	rebuildGroundFilter()
	if kartsFolder then
		viewTrove:Connect(kartsFolder.ChildAdded, rebuildGroundFilter)
		viewTrove:Connect(kartsFolder.ChildRemoved, rebuildGroundFilter)
	end
	viewTrove:BindToRenderStep(syncBindName, Enum.RenderPriority.Camera.Value - 2, function(dt)
		if not kartModel.Parent then return end

		local now = os.clock()
		-- This kart's own prediction fraction. Slewed, never stepped: it feeds the render clock, and
		-- stepping a timebase moves the kart the same way stepping a position does.
		do
			local goal = if now < collideUntil then 0 else wantExtrap
			autoExtrap = math.clamp(goal,
				autoExtrap - EXTRAP_RELEASE_RATE * dt,
				autoExtrap + EXTRAP_ADAPT_RATE * dt)
		end
		local extrapolation = pinnedExtrapolation or autoExtrap
		liveExtrapolation[handleId] = extrapolation

		-- Render-time on the sender's clock. The buffer is held for jitter, but only the part we do
		-- NOT extrapolate is actually paid as lag: at extrapolation 1 this lands on present and the
		-- kart is drawn where it should be right now rather than where it was.
		local renderT_sender: number? = nil
		if timeOffset then
			-- (now - timeOffset) is the send time of a pose landing RIGHT NOW -- i.e. already one trip
			-- in the past. Prediction buys back both parts of the lag: the buffer we chose to hold, and
			-- the trip we never had a choice about. At extrapolation 1 this lands on the present.
			-- Driven off os.clock rather than GetServerTimeNow directly: the shared clock is what makes
			-- the trip measurable, but it can step as it re-syncs, and stepping the render target
			-- lurches every kart at once.
			local predictOver = (latencyFloor or 0) * extrapolation
			local targetT = (now - timeOffset)
				+ predictOver
				- activeRenderDelay * (1 - extrapolation)

			-- Follow the target as a RATE, not a position. The target is assembled from several
			-- independently-stepping estimates, so tracking it directly hands their combined jitter
			-- straight to the timebase; bounding how fast render time may run turns a step into a
			-- few frames of ~1% playback warp instead.
			if renderClock == nil or math.abs(targetT - renderClock) > RENDER_RESYNC then
				renderClock = targetT -- first frame, or a gap warping could never close
			else
				local err = targetT - renderClock
				local rate = math.clamp(1 + err / RENDER_CATCHUP, RENDER_RATE_MIN, RENDER_RATE_MAX)
				renderClock += dt * rate
			end
			renderT_sender = renderClock
		end

		-- `lag` is the number that matters: how far behind the freshest pose we are drawing. Healthy is
		-- ~activeRenderDelay. Materially above it means the clock is skewed or the buffer is starving,
		-- which reads in game as the kart being somewhere it isn't.
		if clockDebug and renderT_sender and typeof(ownerUserId) == "number" and #snapshots > 0 then
			clockStats[ownerUserId] = {
				lag = snapshots[#snapshots].t - renderT_sender,
				depth = #snapshots,
				since = now - lastPacketAt,
				offset = timeOffset or 0,
			}
		end

		local newRenderPos: Vector3 = renderPos
		local newRenderYaw: number = renderYaw

		if renderT_sender ~= nil and #snapshots > 0 then
			-- Find S1, S2 straddling renderT_sender (linear scan from newest; fine for <=32).
			local s1: Snapshot? = nil
			local s2: Snapshot? = nil
			for i = #snapshots, 1, -1 do
				local s = snapshots[i]
				if s.t <= renderT_sender then
					s1 = s
					s2 = snapshots[i + 1]
					break
				end
			end

			if s1 and s2 and (s2.t - s1.t) > MAX_INTERP_SPAN then
				-- The two poses straddle a silence, not a segment. Jump to the newer one: the kart got
				-- there in one event (a knock), and easing across the gap would replay that event in
				-- slow motion for as long as the sender happened to be quiet.
				newRenderPos = s2.pos
				newRenderYaw = s2.yaw
				renderVel = nil -- nothing about the gap describes how it is moving now
				smoothYawRate = nil
			elseif s1 and s2 then
				-- Interpolate between s1 and s2.
				local span = s2.t - s1.t
				local alpha = if span > 1e-4 then (renderT_sender - s1.t) / span else 0
				alpha = math.clamp(alpha, 0, 1)
				newRenderPos = hermite(s1.pos, s1.vel, s2.pos, s2.vel, span, alpha)
				newRenderYaw = s1.yaw + MathUtil.shortestArcDelta(s2.yaw, s1.yaw) * alpha
				-- Wheel spin / engine RPM / FX read the driver's OWN velocity now, interpolated across
				-- the segment, rather than Δposition over span. Same number the driver's own HUD shows,
				-- without the grid noise that used to shimmer the wheels and warble the engine.
				local segVel = s1.vel:Lerp(s2.vel, alpha)
				renderVel = segVel
				local facing = MathUtil.forwardFromYaw(newRenderYaw)
				local planar = Vector3.new(segVel.X, 0, segVel.Z)
				local fwdDot = planar.X * facing.X + planar.Z * facing.Z
				latestVel = if fwdDot >= 0 then planar.Magnitude else -planar.Magnitude
				latestVertVel = segVel.Y
				latestAirVel = planar
			elseif s1 then
				-- Past the newest snapshot. With extrapolation on this is the NORMAL path, not just the
				-- network-gap one: predict forward from the newest pose, over a horizon that goes
				-- asymptotic (extrapTime) so a stall can't fling the kart somewhere it never went.
				local newest = s1
				local prev = snapshots[#snapshots - 1]
				local gapT = renderT_sender - newest.t
				local extrapT = extrapTime(gapT)
				if prev and newest.t > prev.t then
					local segDt = newest.t - prev.t
					-- Velocity is the driver's own now, so prediction starts from an EXACT tangent
					-- rather than one differentiated off a 0.25-stud grid (~+-7.5 studs/s of noise,
					-- which prediction then multiplied by the horizon into visible shimmer). That is
					-- what makes the auto-prediction loop viable -- see EXTRAP_ERROR_BUDGET.
					local segYawRate = MathUtil.shortestArcDelta(newest.yaw, prev.yaw) / segDt
					local vel = newest.vel
					local yawRate = smoothYawRate or segYawRate
					-- Predict along the ARC, not the chord. The heading was already being swept by
					-- yawRate while the position was moved dead straight, so a cornering or drifting
					-- kart was predicted off its own line -- rotating on the spot while sliding wide.
					-- Rotating the velocity by half the swept angle is the standard chord
					-- approximation, exact to O((wt)^3) -- far inside anything a kart does over a
					-- 60 ms horizon. yawRotate leaves Y alone, so vertical velocity isn't turned.
					local swept = yawRate * extrapT
					local coastVel = if math.abs(swept) > 1e-4
						then MathUtil.yawRotate(vel, swept * 0.5)
						else vel
					local coastPos = newest.pos + coastVel * extrapT
					local coastYaw = newest.yaw + swept
					renderVel = coastVel
					local recover = if vel.Magnitude > EXTRAP_RECOVER_MAX_SPEED
						then 0
						else math.clamp((gapT - EXTRAP_LINEAR) / EXTRAP_RECOVER, 0, 1)
					newRenderPos = coastPos:Lerp(newest.pos, recover)
					newRenderYaw = coastYaw + MathUtil.shortestArcDelta(newest.yaw, coastYaw) * recover
					-- Never coast DOWNWARD past the last known pose -- but ONLY for a sender that has
					-- gone quiet (the same test `recover` makes: slow, and starving past EXTRAP_LINEAR).
					-- The case it exists for is a settling kart whose stream stops mid-descent, which
					-- would otherwise sink under the floor until the next packet.
					--
					-- Ungated it was the ramp-vibration bug. On a straight descent prediction error is
					-- ~0, so auto-extrapolation runs at 1 and THIS is the branch drawn every frame --
					-- meaning Y was pinned to the newest packet's Y while X/Z coasted on smoothly. Y
					-- then only moved when a packet landed: a 30 Hz staircase of (descent rate x packet
					-- interval), ~3 studs per step down a ramp at racing pace, each step half-absorbed
					-- and sprung back by the correction filter. A held Y is invisible for the fraction
					-- of a second a silent sender needs; held for the whole descent it is the artifact.
					if recover > 0 and newRenderPos.Y < newest.pos.Y then
						newRenderPos = Vector3.new(newRenderPos.X, newest.pos.Y, newRenderPos.Z)
					end
					local facing = MathUtil.forwardFromYaw(newest.yaw)
					local planar = Vector3.new(vel.X, 0, vel.Z)
					local fwdDot = planar.X * facing.X + planar.Z * facing.Z
					latestVel = if fwdDot >= 0 then planar.Magnitude else -planar.Magnitude
					latestVertVel = vel.Y
					latestAirVel = planar
				elseif newest.vel.Magnitude > 0 then
					-- Only one snapshot, so there's no pair to take a yaw rate from -- but its velocity
					-- is exact on its own, which is enough to coast on. Falling through to the raw pose
					-- would drop the prediction for one frame: a jump out and straight back.
					newRenderPos = newest.pos + newest.vel * extrapT
					newRenderYaw = newest.yaw + (smoothYawRate or 0) * extrapT
					renderVel = newest.vel
				else
					newRenderPos = newest.pos
					newRenderYaw = newest.yaw
				end
			else
				-- Before our oldest snapshot (just attached / buffer cleared): use oldest.
				local s = snapshots[1]
				newRenderPos = s.pos
				newRenderYaw = s.yaw
			end

			-- CORRECTION ABSORPTION. A prediction is wrong the moment the real pose arrives, and shown
			-- raw that disagreement is a visible twitch every packet. Carry the disagreement as an
			-- offset and decay it instead, so the kart slides onto the truth over ERROR_SMOOTH_TAU.
			--
			-- Note this is an OFFSET that decays to zero, NOT a lerp of position toward the target: a
			-- first-order filter on position settles with a standing error of v*tau, which at 220
			-- studs/s and tau 0.08 would be 17 studs -- re-creating the exact lag being removed here.
			if correctionPending then
				correctionPending = false
				-- Anchor on where the kart SHOULD have got to this frame, not where it was last frame:
				-- at 255 studs/s it legitimately travels ~4.3 studs per frame, and charging that to the
				-- error term makes every packet a 3.7-stud correction. That reads as a 30Hz sawtooth --
				-- measurably ~38x rougher than showing the correction raw, i.e. worse than no smoothing
				-- at all. Only the disagreement BEYOND normal motion is error.
				--
				-- Anchored on idealPos (the UNOFFSET pose drawn last frame), not renderPos. renderPos
				-- still carries the last correction, so measuring against it fed the offset its own
				-- undecayed remainder: offset_{n+1} = d*(offset_n - err) with d = exp(-(1/30)/TAU) ~= 0.66,
				-- i.e. a DC gain of ~2.9 instead of a decay. The absorber amplified. Steady state was ~2x
				-- the per-packet error, held on the wrong side of the truth and never settling -- worst
				-- exactly while a kart accelerated, so a rival boosting for the line was drawn further
				-- behind than even the buffer explained. Off idealPos the recurrence has no offset term
				-- at all, so it decays to zero the way the comment above always claimed it did.
				local expected = idealPos + (renderVel or Vector3.zero) * dt
				local jump = expected - newRenderPos
				-- Only absorb genuine correction-sized disagreements. A teleport (respawn / unstuck)
				-- must snap: smoothing one drags the kart across the map at prediction speed.
				errorOffset = if jump.Magnitude <= ERROR_SMOOTH_MAX then jump else Vector3.zero
			end
			-- The clean target for the next frame's correction measurement, captured before the offset
			-- is folded in below.
			idealPos = newRenderPos
			if errorOffset.Magnitude > 1e-4 then
				errorOffset *= math.exp(-dt / ERROR_SMOOTH_TAU)
				newRenderPos += errorOffset
			end

			-- Teleport guard for unstuck/respawn jumps (snap, don't lerp the gap).
			if (newRenderPos - renderPos).Magnitude > TELEPORT_THRESHOLD then
				errorOffset = Vector3.zero
				renderVel = nil
				smoothYawRate = nil
				renderClock = nil -- re-seed rather than warp across a respawn
				-- The vertical spring and the fitted plane are both anchored to where the kart WAS. Left
				-- alone, the spring would slide Y across the teleport (it only ever assigned through this
				-- path before, so this cost nothing to skip) and the plane would resolve a local Y from
				-- ground the kart is no longer over. Re-seed both; the next sample refits.
				suspY = newRenderPos.Y
				suspYVel = 0
				groundPlaneY = nil
				groundYOffset = 0
				wasGroundedY = nil
				lastYTarget = nil
			end
			renderPos = newRenderPos
			renderYaw = newRenderYaw

			-- Drop snapshots older than ~2x the active delay so the buffer stays bounded. Tracks
			-- activeRenderDelay, or a slew toward the deeper spectate buffer would prune the history
			-- it is about to need.
			--
			-- The COUNT floor is not belt-and-braces. This horizon is relative to renderT, and both of
			-- its terms moved: the buffer shrank (adaptive) and renderT moved forward (prediction). At
			-- 46 ms buffer / 85% extrapolation it retains 0.9-1.9 snapshots -- so `prev` is missing
			-- roughly half the time, and prediction below needs it. Losing it discards ~73 ms of
			-- prediction for one frame, a 16-stud jump out and back: the stutter.
			local horizon = renderT_sender - activeRenderDelay * 2
			local hardHorizon = renderT_sender - SNAPSHOT_MAX_AGE
			while #snapshots > 1
				and (snapshots[1].t < hardHorizon
					or (#snapshots > MIN_SNAPSHOTS_KEPT and snapshots[1].t < horizon))
			do
				table.remove(snapshots, 1)
			end
		else
			-- Bootstrap: no broadcasts yet; sit at the server-spawned pose.
			local cf = rootPart.CFrame
			local _, yawNow = cf:ToOrientation()
			renderPos = cf.Position
			idealPos = cf.Position -- or the first correction is measured against a pre-attach pose
			renderYaw = yawNow
		end

		-- Ground sampling, LOD-tiered: skipped at far to save 4 raycasts/frame/kart.
		-- ChassisTilt eases to flat at normal=yAxis, so it doesn't snap at the threshold.
		if lodTier == "far" then
			fittedTarget = Vector3.yAxis
			fittedNormal = Vector3.yAxis
			state.lastGroundNormal = Vector3.yAxis
			state.onGround = true
		elseif focused or now - lastGroundSampleAt >= GROUND_SAMPLE_INTERVAL then
			-- The sampler's wheel-hold budget is denominated in SIM TICKS, and we are not the sim: a
			-- focused kart samples every render frame, everything else on a wall-clock throttle. Left
			-- implicit, WheelHoldMaxTicks meant 6 frames — 200 ms at the 30 Hz throttle, ~25 ms at
			-- 240 fps — so the hold that bridges a wheel leaving a ramp lip changed length with the
			-- viewer's framerate, and the plane fit flipped under it. Spend the budget in seconds.
			local sampleDt = if lastGroundSampleAt > 0 then now - lastGroundSampleAt else stats.FixedDt
			lastGroundSampleAt = now
			-- Sample where the kart is DRAWN, which is what the header comment always claimed and the
			-- code didn't do. Sampling sampleSnap.pos was only "exact for the moment shown" back when
			-- rendering was pure interpolation; with prediction on, the drawn pose is a horizon ahead
			-- of any snapshot. Worse, sampleSnap alternates between branches -- s1 (a segment behind)
			-- while interpolating, newest while coasting -- so on a ramp lip the plane was re-fitted
			-- ~8 studs apart frame to frame and the tilt chased the flip. renderPos is continuous.
			local samplePos = renderPos
			local sampleYaw = renderYaw
			-- The SAME sampler the driver's own sim runs (SurfaceFollow.sample -- the legacy path --
			-- accepts a hit anywhere down the 515-stud probe, so one wheel off the edge of a corner
			-- fitted a plane through ground hundreds of studs below and rolled the kart to the 60 deg
			-- ChassisTilt clamp). sampleSuspension drops a wheel that can't reach and leans on the
			-- bounded 2-wheel synth instead, which is what makes the driver's own kart clip a corner
			-- flat. No look-ahead here on purpose: we are drawing a pose that already happened.
			-- rideUp = false because a remote's height comes off the wire, never off the footprint.
			local sample = SurfaceFollow.sampleSuspension(
				samplePos, sampleYaw, latestVel, sampleYaw, stats, groundRcParams,
				-- upNormal must be the RAW last fit, never the eased one. It is not cosmetic: the sampler
				-- measures each corner's reach against the TILTED body, so feeding it a normal that lags
				-- flatter than the real surface makes the downhill corners read as out-of-reach ledges.
				-- That drops them, the 2-live path substitutes a fixed lean, the body stays flat, and the
				-- next sample measures against that flat body again -- a latch that rides the whole slope
				-- level (SurfaceFollow's own note at the reach cutoff). It only latches while MOVING:
				-- parked, the ease converges and the loop is stable, which is exactly the stationary-is-
				-- fine / moving-is-flat split.
				state.wheelY, state.wheelHoldTicks, currentSizeScale(), fittedTarget, false,
				sampleDt / stats.FixedDt)
			-- nil normal means one of two different things, and flattening both is what popped a kart
			-- level for a frame mid-ledge: partialHit = "no plane measurable, keep what we had",
			-- everything missed = genuinely airborne, ease to flat.
			if sample.groundNormal then
				fittedTarget = sample.groundNormal
			elseif not sample.partialHit and not latestOnGround then
				-- Flatten ONLY when the driver agrees they are airborne. Our probe failing to find
				-- ground under a kart whose own sim says it is grounded is OUR miss -- the ray origin
				-- rides the wire Y so prediction can start it off the surface, the step-ceiling rejects
				-- ground more than Kart_StepClimbHeight above the body, geometry may not be streamed in
				-- yet. Slamming the target to yAxis on one of those snapped the kart level for a sample
				-- and back, which reads as the tilt resetting, and only at speed because a parked kart's
				-- probe never misses. Holding the last fit costs nothing: a genuinely airborne kart has
				-- the flag and still flattens.
				fittedTarget = Vector3.yAxis
			end
			-- NOT written to state.onGround. That is the driver's own answer (Flags bit4, set on every
			-- packet just above) and this one flickers: over a crest or a ramp lip our 4-wheel probe
			-- drops in and out between samples. It was overwriting the wire value every frame, so the
			-- flag ChassisTilt picks its tilt tau from -- grounded vs the takeoff/landing transition --
			-- flapped on exactly the geometry the flicker happens on.
			-- The spring's rest target, which this view computed and then threw away.
			local newPlaneY = sample.footprintGroundY
			if newPlaneY then
				local newAt = Vector3.new(samplePos.X, 0, samplePos.Z)
				-- Carry the disagreement rather than showing it: what the OUTGOING plane said the height
				-- was here, minus what the incoming one says. On one continuous surface that is ~0 (the
				-- re-fit agrees with the walk); at a real lip it is the genuine step, and absorbing it is
				-- what stops the body snapping as the fit crosses over.
				if groundPlaneY then
					groundYOffset += groundYAt(renderPos, groundPlaneY, groundPlaneAt, groundPlaneN)
						- groundYAt(renderPos, newPlaneY, newAt, fittedTarget)
				end
				groundPlaneY, groundPlaneAt, groundPlaneN = newPlaneY, newAt, fittedTarget
			end
		end

		-- Rebuild the attitude every frame: pitch off the trajectory (continuous by construction), roll
		-- off the eased plane fit (only geometry knows about banking). Grounded only -- airborne is
		-- already eased to flat by ChassisTilt, and a ballistic arc is not a surface. `far` karts keep
		-- the flat they were just given, so this can't un-flatten the background.
		if lodTier ~= "far" then
			local eased = fittedNormal:Lerp(fittedTarget, MathUtil.expAlpha(dt, FITTED_NORMAL_TAU))
			fittedNormal = if eased.Magnitude > 1e-3 then eased.Unit else fittedTarget
			-- Same grounded answer the height uses (the driver's, not our flickering sample), so the
			-- attitude and the height can never disagree about which regime the kart is in.
			state.lastGroundNormal = if latestOnGround
				then trajectoryNormal(fittedNormal, renderVel or Vector3.zero, renderYaw)
				else fittedNormal
		end

		-- Vertical suspension on the interpolated Y (state.onGround is set just
		-- above from the ground sample). Same asymmetric rule as OwnKartView:
		-- firm follow up, gravity-cushioned fall down, snap on teleport-scale
		-- jumps, follow exactly while airborne.
		do
			-- LOCAL Y, the same thing that makes the driver's own kart look right: their view never
			-- renders a network Y at all, it sits on the ground its own sample found. A remote's wire Y
			-- is quantised to a 0.25-stud grid (PoseLite.PosY is an i16 at POSE_POS_SCALE) -- constant
			-- and therefore invisible on the flat, but on a ramp it sweeps the grid and arrives as a
			-- 30 Hz buzz no interpolation can remove, because the steps are IN the samples.
			--
			-- GROUNDED comes off the wire (Flags bit4, the driver's own sim answer). WHERE the ground
			-- is, is entirely ours. That split matters: our local sample's onGround flickers over a
			-- crest, and a boolean that flickers switches the height between two sources frame to frame
			-- -- which is a stutter no smoothing downstream can see, let alone fix. The driver's flag
			-- already carries the sim's hysteresis, so it is the stable one.
			local grounded = latestOnGround and lodTier ~= "far" and groundPlaneY ~= nil
			local targetY
			if grounded then
				targetY = groundYAt(renderPos, groundPlaneY :: number, groundPlaneAt, groundPlaneN)
					+ stats.RestingYOffset * currentSizeScale()
				-- Sanity net only, and deliberately loose: local and wire describe the same delayed
				-- instant, so they agree in normal play. This exists for a plane fitted on the wrong
				-- surface (geometry not streamed in yet) and must never be the thing shaping the ride --
				-- a clamp that engages every frame IS a discontinuity.
				targetY = math.clamp(targetY, renderPos.Y - LOCAL_Y_MAX_DRIFT, renderPos.Y + LOCAL_Y_MAX_DRIFT)
			else
				targetY = renderPos.Y -- airborne: no ground to sit on, and the interpolation is smooth
			end

			-- Continuity across the ground/air switch. The two sources disagree by whatever the wire's
			-- quantisation and our plane fit differ by, so switching between them steps the body. Carry
			-- the step in the same decaying offset that absorbs a plane re-fit instead of showing it.
			if wasGroundedY ~= nil and wasGroundedY ~= grounded and lastYTarget then
				groundYOffset += lastYTarget - targetY
			end
			wasGroundedY = grounded
			lastYTarget = targetY

			if math.abs(groundYOffset) > 1e-4 then
				groundYOffset *= math.exp(-dt / GROUND_Y_SETTLE_TAU)
				targetY += groundYOffset
			else
				groundYOffset = 0
			end

			-- Drawn as resolved. NO spring: the height is already continuous (exact between re-fits,
			-- with every step carried by the offset above). A spring lags a constant-rate descent --
			-- 200 studs/s down a 20 deg ramp is 73 studs/s of vertical, 5.2 studs of standing lag --
			-- and then rings against the drift clamp, which was the up/down/up/down on a downslope.
			-- The driver's own sim only gets away with a spring because it feed-forwards the rest
			-- height's vertical velocity (Types.luau prevRestY/restYVelSmooth); groundedStep does not.
			suspY = targetY
			suspYVel = 0
		end
		local cushionedPos = Vector3.new(renderPos.X, suspY, renderPos.Z)

		-- Publish the untilted target pose for ChassisTilt (the single writer, Camera-1
		-- after this) -- no Body.CFrame write here, so the welded assembly moves once/frame.
		renderBasePose = CFrame.new(cushionedPos) * CFrame.fromOrientation(0, renderYaw, 0)

		-- Hitbox viz (H key) is own-kart-only; remote/bot karts never show it.

		pullCosmeticState(os.clock(), renderPos, renderYaw)
	end)

	-- (Removed) The anti-jitter watcher used to re-assert our pose over the server's ~20Hz
	-- replicated Body write (Inbound.luau PivotTos the kart). Now that ChassisTilt is the single
	-- writer and rewrites the full pose every frame, a server write is overwritten within a frame,
	-- so the extra per-kart CFrame write isn't worth it. Re-add (git) if server-pose flashing
	-- reappears -- or better, stop the server PivotTo from replicating (see Inbound.luau).

	-- Driver-character pin (spectator-only). The driver is welded to the server-owned Body
	-- so it renders at the current server pose and floats off our delayed kart. Re-apply
	-- the seat weld locally each frame to snap its HRP to OUR rendered seat. Runs at Camera
	-- (after ChassisTilt's Camera-1 re-pivot) so it uses the tilted seat CFrame; no-op when
	-- unmounted. OwnKartView renders in real time and never needs this.
	if seatPart then
		-- Cache the seat weld (created/destroyed as the driver mounts/unmounts) so the
		-- per-frame pin doesn't FindFirstChild it every frame while seated (the common case).
		local seatWeld: Weld? = nil
		viewTrove:BindToRenderStep(driverPinBindName, Enum.RenderPriority.Camera.Value, function()
			if not kartModel.Parent then return end
			local weld = seatWeld
			if not weld or weld.Parent ~= seatPart then
				weld = seatPart:FindFirstChild(SEAT_WELD_NAME) :: Weld?
				seatWeld = weld
			end
			if not weld or not weld:IsA("Weld") or weld.Part0 ~= seatPart then return end
			local hrp = weld.Part1
			if hrp and hrp.Parent then
				-- Same constraint the weld enforces: hrp = seat * C0 * C1:Inverse(), with the rider
				-- turned onto the turret's bearing on a kart that has one (riderC0 is a no-op
				-- otherwise). The weld's own C0 stays the server's, so this reads the same base every
				-- frame however far the turret has swung.
				local c0 = TurretAnimator.riderC0(kartModel, seatPart, weld.C0)
				hrp.CFrame = seatPart.CFrame * c0 * weld.C1:Inverse()
			end
		end)
	end

	local lodRunning = true
	viewTrove:Add(function()
		lodRunning = false
		setCosmeticsEnabled(false)
	end)
	updateCosmeticLOD()
	task.spawn(function()
		while lodRunning and kartModel.Parent do
			updateCosmeticLOD()
			task.wait(LOD_CHECK_INTERVAL)
		end
	end)

	local detached = false
	local function detach()
		if detached then return end
		detached = true
		if typeof(ownerUserId) == "number" then
			clockStats[ownerUserId] = nil
		end
		-- Must not linger: renderDelay() takes the MINIMUM across this table, so a stale entry from a
		-- destroyed kart would pin every cast's rewind to a kart that is no longer on screen.
		liveExtrapolation[handleId] = nil
		viewTrove:Clean()
	end

	return { onSnapshot = function(_snap) end, detach = detach }
end

return RemoteKartView
