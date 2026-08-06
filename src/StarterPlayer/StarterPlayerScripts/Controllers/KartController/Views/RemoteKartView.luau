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
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Sim"):WaitForChild("Tick"))
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
local KartSkinConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("KartSkinConfig"))
local Types = require(Kart:WaitForChild("Types"))
local SurfaceFollow = require(Kart:WaitForChild("Sim"):WaitForChild("Surface"):WaitForChild("SurfaceFollow"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local SuspensionPhysics = require(Kart:WaitForChild("Sim"):WaitForChild("SuspensionPhysics"))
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
-- That latency is the whole cost of this scheme, and it is paid in STUDS: at 220 studs/s, 0.10s puts
-- every opponent 22 studs behind where they actually are, which is why a rival pulling ahead still
-- renders behind you. Two things below cut it -- the buffer is now sized to the jitter actually
-- measured rather than a fixed guess (JITTER_*), and EXTRAP_ATTR trades the remainder for prediction.
local RENDER_DELAY = 0.10
-- Spectators have no local input to feel latency against, so buffer depth is nearly free: 0.25 rides
-- out several dropped unreliable packets in a row instead of dropping onto the MAX_EXTRAPOLATION
-- coast, which reads as a stutter/snap.
local SPECTATE_RENDER_DELAY = 0.25
-- Seconds of delay retargeted per second. Snapping the delay would jump render time and lurch every
-- kart at once; slewing warps playback ~35% off real speed for a beat instead, which reads as nothing.
local RENDER_DELAY_SLEW = 0.35
local SNAPSHOT_BUFFER_MAX = 32       -- ~0.5s of 60Hz packets
-- Floor on retained snapshots, independent of the time horizon. Prediction reads the newest PAIR, so
-- dropping to one snapshot silently disables it; 4 leaves slack for a late or reordered packet.
local MIN_SNAPSHOTS_KEPT = 4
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
-- Sender→local clock mapping. Mirrors POSE_CLOCK_LEAK / POSE_CLOCK_RESYNC in KartService/Net/Inbound:
-- the offset ratchets DOWN to the least-delayed packet and leaks up slowly, so wire jitter can't
-- push the render time late. RESYNC is the escape hatch for a real clock jump or a step change in
-- latency, which the floor alone would take minutes to follow.
local CLOCK_LEAK = 0.002
local CLOCK_RESYNC = 1
local CLOCK_DEBUG_ATTR = "Kart_ClockDebug"
-- A position jump past this is a teleport (respawn/unstuck): hard-snap, don't lerp.
local TELEPORT_THRESHOLD = 60
-- On a buffer starve (network gap), coast forward at most this long from the newest
-- snapshot before holding, so a stall can't fling the kart past where it is. This is
-- what stops remote karts freezing then snapping forward.
local MAX_EXTRAPOLATION = 0.2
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
-- removes is already nearly gone. 0.85 sits at the knee -- ~4 studs at 220 studs/s, under half a kart
-- length, with the drawn path still smoother than the pre-adaptive-buffer original.
local EXTRAP_DEFAULT = 0.85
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
local LATENCY_LEAK = 0.004
local LATENCY_MAX = 0.25          -- never predict over more than this, however bad the connection
-- The render clock must advance like a clock: never backward, never in jumps. Every input feeding it
-- (jitter percentile, latency floor, the shared server clock re-syncing) moves in steps, and stepping
-- a TIMEBASE moves every kart at once, which reads as grid-wide stutter no per-kart position
-- smoothing can hide. Bound playback to +-15% of real time instead -- imperceptible as speed, total
-- as a stutter fix -- and only hard-resync on a divergence no warp could close.
local RENDER_RATE_MIN = 0.85
local RENDER_RATE_MAX = 1.15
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
-- DISTANCE, so it shrinks as a time budget the faster the kart goes: at 220 studs/s the old 12 studs
-- was only 55 ms of prediction error, which a collision or hard brake clears easily -- so exactly the
-- moments prediction is worst were the moments smoothing switched itself off, and the correction
-- snapped. 30 covers ~136 ms of error while staying well under TELEPORT_THRESHOLD, so a real respawn
-- still snaps instead of sliding across the map.
local ERROR_SMOOTH_MAX = 30
-- Velocity derived from quantized positions carries ~+-7.5 studs/s of grid noise at 30Hz, which
-- becomes visible shimmer the moment it drives prediction. Filtered before use; the packet itself
-- doesn't carry velocity (PoseLite is position-only).
local VEL_SMOOTH_TAU = 0.06

-- Spectator ground-tilt raycast re-sample interval; ~30Hz (ChassisTilt smooths the
-- normal) halves raycasts per visible kart.
local GROUND_SAMPLE_INTERVAL = 1 / 30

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
		local leak = LATENCY_LEAK * math.max(localNow - (latencyAt or localNow), 0)
		latencyFloor = math.min(trip, latencyFloor + leak)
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
local activeExtrapolation = EXTRAP_DEFAULT
local delayDriverBound = false
local function ensureRenderDelayDriver()
	if delayDriverBound then return end
	delayDriverBound = true
	-- Published so the knob is visible and tunable in the explorer without a deploy, same as
	-- Kart_RenderDelay. 0 restores the old always-interpolate behaviour exactly.
	if workspace:GetAttribute(EXTRAP_ATTR) == nil then
		workspace:SetAttribute(EXTRAP_ATTR, EXTRAP_DEFAULT)
	end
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
		activeExtrapolation = math.clamp(if typeof(ex) == "number" then ex else EXTRAP_DEFAULT, 0, 1)
	end)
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
	return math.max(((latencyFloor or 0) + activeRenderDelay) * (1 - activeExtrapolation), 0)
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
	local syncBindName = "KartRemoteSync_" .. nextHandleId
	local driverPinBindName = "KartDriverPin_" .. nextHandleId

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

	local function updateCosmeticLOD()
		local focus = getLocalFocusPosition()
		if not focus or not kartModel.Parent then
			lodTier = "far"
			setCosmeticsEnabled(false)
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
		yaw: number,
	}
	local snapshots: { Snapshot } = {}
	local lastSendTime: number = -math.huge
	local timeOffset: number? = nil  -- sender→local clock bridge, ratcheted to the latency floor
	local clockAt: number? = nil     -- when timeOffset was last updated, so the leak is rate-based
	local lastPacketAt: number = 0   -- local time of the newest pose, for the Kart_ClockDebug readout
	-- Prediction state. Velocity/yaw-rate are FILTERED estimates (the wire carries position only), and
	-- errorOffset is the not-yet-decayed part of the last correction.
	local smoothVel: Vector3? = nil
	local smoothYawRate: number? = nil
	local errorOffset = Vector3.zero
	local correctionPending = false
	local renderClock: number? = nil -- rate-limited render time; see RENDER_RATE_MIN/MAX

	local initialCFrame = rootPart.CFrame
	local _, initialYawValue = initialCFrame:ToOrientation()
	local renderPos = initialCFrame.Position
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
	-- Throttle timer for the 4-wheel ground tilt raycast (GROUND_SAMPLE_INTERVAL).
	local lastGroundSampleAt = 0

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
				timeOffset = math.min(observed, timeOffset + CLOCK_LEAK * elapsed)
			end
			clockAt = localNow
			lastPacketAt = localNow

			-- Truth just landed and it will disagree with whatever we predicted. The render bind
			-- measures that disagreement once, next frame, and bleeds it off rather than showing it.
			correctionPending = true

			-- Velocity (wheel spin) is derived from Δposition and steer (wheel turn) from yaw rate in
			-- the render bind / pullCosmeticState -- neither is sent. Position is i16 offsets from
			-- poseOrigin; yaw is u16; Flags packs Collided (bit0) + DriftTier (bits1-2).
			local pos = MathUtil.decodePoseOffset(pl.PosX, pl.PosY, pl.PosZ, poseOrigin)
			local yaw = MathUtil.decodeYaw(pl.Yaw)
			local flags = pl.Flags
			local collided = (flags % 2) == 1
			latestTier = math.floor(flags / 2) % 4

			-- Insert by t (usually an append; a stale packet could land mid-buffer).
			local snap: Snapshot = { t = sendTimeN, pos = pos, yaw = yaw }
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

		-- Effect-sync attributes from the driver so spectators see the same FX.
		state.drift = kartModel:GetAttribute("Drifting") == true
		state.onGround = kartModel:GetAttribute("OnGround") ~= false
		state.boostTimer = if kartModel:GetAttribute("BoostActive") == true then 1 else 0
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
			local predictOver = (latencyFloor or 0) * activeExtrapolation
			local targetT = (now - timeOffset)
				+ predictOver
				- activeRenderDelay * (1 - activeExtrapolation)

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

		local sampleSnap: Snapshot? = nil      -- snapshot whose pose we'll use for tilt / wheel anim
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
				sampleSnap = s2
				smoothVel = nil -- nothing about the gap describes how it is moving now
				smoothYawRate = nil
			elseif s1 and s2 then
				-- Interpolate between s1 and s2.
				local span = s2.t - s1.t
				local alpha = if span > 1e-4 then (renderT_sender - s1.t) / span else 0
				alpha = math.clamp(alpha, 0, 1)
				newRenderPos = s1.pos:Lerp(s2.pos, alpha)
				newRenderYaw = s1.yaw + MathUtil.shortestArcDelta(s2.yaw, s1.yaw) * alpha
				sampleSnap = s1
				-- Derive wheel-spin speed from the segment (velocity is no longer sent): signed by
				-- whether the motion aligns with facing. Matches what the wheels should show.
				if span > 1e-4 then
					local seg = s2.pos - s1.pos
					local facing = MathUtil.forwardFromYaw(newRenderYaw)
					local fwdDot = seg.X * facing.X + seg.Z * facing.Z
					latestVel = if fwdDot >= 0 then seg.Magnitude / span else -(seg.Magnitude / span)
					latestVertVel = seg.Y / span
					latestAirVel = Vector3.new(seg.X / span, 0, seg.Z / span)
					-- Keep the prediction estimate warm even while interpolating. The render target
					-- crosses between interpolating and predicting constantly (jitter moves the newest
					-- snapshot relative to renderT); a filter that only ran on the predict side would
					-- start every crossing from a cold, stale velocity.
					local blend = 1 - math.exp(-dt / VEL_SMOOTH_TAU)
					local segYawRate = MathUtil.shortestArcDelta(s2.yaw, s1.yaw) / span
					smoothVel = if smoothVel then smoothVel:Lerp(seg / span, blend) else seg / span
					smoothYawRate = if smoothYawRate
						then smoothYawRate + (segYawRate - smoothYawRate) * blend
						else segYawRate
				end
			elseif s1 then
				-- Past the newest snapshot. With extrapolation on this is the NORMAL path, not just the
				-- network-gap one: predict forward from the newest pose, still capped at
				-- MAX_EXTRAPOLATION so a stall can't fling the kart somewhere it never went.
				local newest = s1
				local prev = snapshots[#snapshots - 1]
				local gapT = renderT_sender - newest.t
				local extrapT = math.min(gapT, MAX_EXTRAPOLATION)
				if prev and newest.t > prev.t then
					local segDt = newest.t - prev.t
					-- Raw segment velocity carries the position grid's quantization (~+-7.5 studs/s at
					-- 30Hz on a 0.25-stud grid). Interpolation hides it -- it only ever lands between two
					-- real poses -- but prediction MULTIPLIES it by the horizon, turning it into visible
					-- shimmer. Filter before predicting; the filter lag costs far less than the noise.
					local segVel = (newest.pos - prev.pos) / segDt
					local segYawRate = MathUtil.shortestArcDelta(newest.yaw, prev.yaw) / segDt
					local blend = 1 - math.exp(-dt / VEL_SMOOTH_TAU)
					smoothVel = if smoothVel then smoothVel:Lerp(segVel, blend) else segVel
					smoothYawRate = if smoothYawRate
						then smoothYawRate + (segYawRate - smoothYawRate) * blend
						else segYawRate
					local coastPos = newest.pos + smoothVel * extrapT
					local coastYaw = newest.yaw + smoothYawRate * extrapT
					local recover = if smoothVel.Magnitude > EXTRAP_RECOVER_MAX_SPEED
						then 0
						else math.clamp((gapT - MAX_EXTRAPOLATION) / EXTRAP_RECOVER, 0, 1)
					newRenderPos = coastPos:Lerp(newest.pos, recover)
					newRenderYaw = coastYaw + MathUtil.shortestArcDelta(newest.yaw, coastYaw) * recover
					-- Never coast DOWNWARD past the last known pose: sparse far-LOD streams starve the
					-- buffer between packets, and extrapolating a descending segment (UFO release settle)
					-- puts the kart under the floor until the next packet corrects it. Descent is the only
					-- direction that reads as broken; a brief Y-hold mid-fall is invisible by comparison.
					if newRenderPos.Y < newest.pos.Y then
						newRenderPos = Vector3.new(newRenderPos.X, newest.pos.Y, newRenderPos.Z)
					end
					local seg = newest.pos - prev.pos
					local facing = MathUtil.forwardFromYaw(newest.yaw)
					local fwdDot = seg.X * facing.X + seg.Z * facing.Z
					latestVel = if fwdDot >= 0 then seg.Magnitude / segDt else -(seg.Magnitude / segDt)
					latestVertVel = seg.Y / segDt
					latestAirVel = Vector3.new(seg.X / segDt, 0, seg.Z / segDt)
				elseif smoothVel then
					-- No second snapshot to derive a fresh segment from, but the filtered estimate is
					-- still good. Coasting on it holds the prediction; falling through to the raw pose
					-- would drop it for exactly one frame, which is a jump out and straight back.
					newRenderPos = newest.pos + smoothVel * extrapT
					newRenderYaw = newest.yaw + (smoothYawRate or 0) * extrapT
				else
					newRenderPos = newest.pos
					newRenderYaw = newest.yaw
				end
				sampleSnap = newest
			else
				-- Before our oldest snapshot (just attached / buffer cleared): use oldest.
				local s = snapshots[1]
				newRenderPos = s.pos
				newRenderYaw = s.yaw
				sampleSnap = s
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
				-- at 220 studs/s it legitimately travels ~3.7 studs per frame, and charging that to the
				-- error term makes every packet a 3.7-stud correction. That reads as a 30Hz sawtooth --
				-- measurably ~38x rougher than showing the correction raw, i.e. worse than no smoothing
				-- at all. Only the disagreement BEYOND normal motion is error.
				local expected = renderPos + (smoothVel or Vector3.zero) * dt
				local jump = expected - newRenderPos
				-- Only absorb genuine correction-sized disagreements. A teleport (respawn / unstuck)
				-- must snap: smoothing one drags the kart across the map at prediction speed.
				errorOffset = if jump.Magnitude <= ERROR_SMOOTH_MAX then jump else Vector3.zero
			end
			if errorOffset.Magnitude > 1e-4 then
				errorOffset *= math.exp(-dt / ERROR_SMOOTH_TAU)
				newRenderPos += errorOffset
			end

			-- Teleport guard for unstuck/respawn jumps (snap, don't lerp the gap).
			if (newRenderPos - renderPos).Magnitude > TELEPORT_THRESHOLD then
				errorOffset = Vector3.zero
				smoothVel = nil
				smoothYawRate = nil
				renderClock = nil -- re-seed rather than warp across a respawn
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
			renderYaw = yawNow
		end

		-- Ground sampling, LOD-tiered: skipped at far to save 4 raycasts/frame/kart.
		-- ChassisTilt eases to flat at normal=yAxis, so it doesn't snap at the threshold.
		if lodTier == "far" then
			state.lastGroundNormal = Vector3.yAxis
			state.onGround = true
		elseif now - lastGroundSampleAt >= GROUND_SAMPLE_INTERVAL then
			lastGroundSampleAt = now
			-- Throttled to ~30Hz (ChassisTilt smooths the normal); ~halves raycasts.
			-- Sample at the snapshot's authoritative position (exact for the moment shown),
			-- falling back to renderPos if the buffer is empty.
			local samplePos = if sampleSnap then sampleSnap.pos else renderPos
			local sampleYaw = if sampleSnap then sampleSnap.yaw else renderYaw
			local sample = SurfaceFollow.sample(samplePos, sampleYaw, latestVel, sampleYaw, stats, groundRcParams)
			state.lastGroundNormal = sample.groundNormal or Vector3.yAxis
			state.onGround = sample.onGround
		end

		-- Vertical suspension on the interpolated Y (state.onGround is set just
		-- above from the ground sample). Same asymmetric rule as OwnKartView:
		-- firm follow up, gravity-cushioned fall down, snap on teleport-scale
		-- jumps, follow exactly while airborne.
		do
			local targetY = renderPos.Y
			-- With sim-suspension the driver's chassisY is already baked into the interpolated
			-- Y, so a second suspension here only adds lag -- use it directly. Legacy: cushion.
			-- Default MUST match Tick.luau (~= false), or grounded remotes get double-filtered.
			local simSusp = workspace:GetAttribute("Kart_SimSusp") ~= false
			if simSusp or not state.onGround then
				-- simSusp: already smooth. Airborne: snapshot interp already smooths.
				suspY = targetY
				suspYVel = 0
			else
				suspY, suspYVel = SuspensionPhysics.groundedStep(suspY, suspYVel, targetY, dt)
			end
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
		viewTrove:Clean()
	end

	return { onSnapshot = function(_snap) end, detach = detach }
end

return RemoteKartView
