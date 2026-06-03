--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: RemoteKartView
--[[
	Spectator-side view for someone else's kart.

	Sync model: Body is anchored everywhere. The driver runs Tick locally
	and publishes the post-tick pose as kartModel attributes (SnapPosition,
	SnapYaw, SnapVelocity, SnapTimestamp). Those attributes replicate to us
	via Roblox's built-in attribute channel. Each render frame we lerp our
	local Body.CFrame toward the latest snap pose with a short time
	constant — smooth motion without a snapshot queue.

	HRP sync: handled by a real Weld on the server in DriverMount (HRP
	Part1, anchored seat Part0). The seat moves with the kart on every
	machine via the server's PivotTo replication, and the weld pulls the
	rider along automatically — no per-frame HRP.CFrame writes here.

	Cosmetics (wheels, tilt, FX) read state.* — we synthesize state.velocity
	and synthInput.steer from the published attributes + Body yaw rate.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Tick"))
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))
local Types = require(Kart:WaitForChild("Types"))
local SurfaceFollow = require(Kart:WaitForChild("Surface"):WaitForChild("SurfaceFollow"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))
local SuspensionPhysics = require(Kart:WaitForChild("SuspensionPhysics"))
local KartAnim = require(Kart:WaitForChild("KartAnim"))

local WheelAnimator = require(script.Parent:WaitForChild("WheelAnimator"))
local ChassisTilt = require(script.Parent:WaitForChild("ChassisTilt"))
local KartFX = require(script.Parent:WaitForChild("KartFX"))
local NitroFlames = require(script.Parent:WaitForChild("NitroFlames"))
local DriftSparks = require(script.Parent:WaitForChild("DriftSparks"))
local CollisionFX = require(script.Parent:WaitForChild("CollisionFX"))

-- Exponential-smoothing time constants. ~30ms feels tight (1 - e^(-1/2) ~=
-- Snapshot-interpolation buffer.
--
-- We render each remote kart at (now - RENDER_DELAY) by interpolating
-- between the two received snapshots that straddle that moment. The
-- 100ms fixed delay means we always have future-relative-to-render-time
-- snapshots to interpolate INTO, so smooth playback is guaranteed
-- regardless of network jitter, packet drops, or out-of-order delivery.
--
-- Trade vs. the old extrapolation+smoothing approach:
--   + Eliminates jitter: small per-packet timing variance is absorbed
--   + Eliminates overshoot: never predict forward, only blend past data
--   + Robust to packet loss: as long as the buffer has data straddling
--     the render time, gaps are invisible
--   - Adds 100ms of fixed visible latency over the network RTT floor
local RENDER_DELAY = 0.10            -- seconds; render 100ms in the past
local SNAPSHOT_BUFFER_MAX = 32       -- ~0.5s of 60Hz packets
-- If a snapshot's position jumps further than this from the last,
-- it's a teleport (respawn / unstuck) and we hard-snap rather than
-- smoothly interpolate through 60 studs.
local TELEPORT_THRESHOLD = 60
-- If the buffer is older than this much, fall back to extrapolation
-- (driver might be lagging hard or disconnected).
local STALE_BUFFER_S = 0.5
-- When the snapshot buffer starves (a network gap), coast forward at most this
-- long from the newest snapshot before holding, so a stall can't fling the kart
-- far past where it actually is. ~0.2s ≈ 12 frames: long enough to ride out a
-- typical jitter burst, short enough that a real stop doesn't overshoot. This is
-- what stops remote karts from freezing then snapping forward ("teleporting").
local MAX_EXTRAPOLATION = 0.2
-- Re-sample interval for the spectator's 4-wheel ground tilt raycast. The sample
-- doesn't need 60Hz (ChassisTilt smooths the normal), so ~30Hz halves the raycast
-- load per visible kart with no visible difference.
local GROUND_SAMPLE_INTERVAL = 1 / 30

-- Render-side vertical suspension, mirroring OwnKartView. Snapshots carry the
-- driver's hard-snapped (raycast) Y, so a stud-scale step lands as a near-instant
-- vertical jump in the interpolated pose. We absorb it the same asymmetric way:
-- follow a rising ground firmly (no wheel clip), but let the body FALL under
-- gravity over a sudden drop (cushioned droop) instead of teleporting down. Keeps
-- spectated karts as smooth over bumps as the local one.

-- Tiered LOD distances. Each threshold turns OFF a category of work
-- that isn't visible at that range, so we don't waste raycasts /
-- particle frames on karts the player can barely see anyway.
--
--   < FX_DIST       (near)  — full quality: particle FX + 4-ray ground tilt
--   < TILT_DIST     (mid)   — particle FX still on + 4-ray ground tilt
--   >= TILT_DIST    (far)   — no particles, no ground sampling
--                              (kart eases visually to flat, but wheels
--                              and chassis tilt smoothing stay running)
--
-- FX_DIST is currently the same threshold as the "mid" tier boundary
-- for ground sampling, so it doesn't gate FX directly anymore — FX
-- run all the way up to TILT_DIST. It still exists as a label for
-- when distance-dependent FX tuning may eventually want to taper
-- particle rates / sizes between near/mid.
local FX_DIST = 120
local TILT_DIST = 350
local LOD_CHECK_INTERVAL = 0.25

local nextHandleId = 0

export type Handle = {
	onSnapshot: (snap: Types.Snapshot) -> (),
	detach: () -> (),
	failed: boolean?,
}

local RemoteKartView = {}

function RemoteKartView.attach(kartModel: Model, kartId: string): Handle
	nextHandleId = nextHandleId + 1
	local syncBindName = "KartRemoteSync_" .. nextHandleId

	local rootPart = kartModel:WaitForChild("Body", 30) :: BasePart?
	if not rootPart then
		warn("[RemoteKartView] Body did not replicate within timeout, attach failed")
		return { onSnapshot = function() end, detach = function() end, failed = true }
	end
	if not kartModel.PrimaryPart then
		kartModel.PrimaryPart = rootPart
	end

	-- KartPoseBroadcast listener: every other client's pose update lands
	-- here at 60Hz (server rebroadcasts on each KartPoseUpdate it gets).
	-- Filter by OwnerUserId so this kart only consumes its own driver's
	-- broadcasts. We overwrite Body.CFrame locally — anchored part, so
	-- this write doesn't replicate, just updates the visual. Bypasses
	-- Roblox's ~20-30Hz anchored replication throttling that was the
	-- main "remote karts look laggy / snap forward" cause.
	local ownerUserId = kartModel:GetAttribute("OwnerUserId")
	local broadcastFolder = ReplicatedStorage:WaitForChild("Events", 30)
	local broadcastRemote: UnreliableRemoteEvent? = nil
	if broadcastFolder then
		local found = broadcastFolder:WaitForChild("KartPoseBroadcast", 30)
		if found and found:IsA("UnreliableRemoteEvent") then
			broadcastRemote = found
		end
	end

	local templateModel = ReplicatedStorage.KartTemplates:FindFirstChild(kartId) :: Model?
	local stats = KartConfigs.resolveForModel(kartId, templateModel or kartModel)
	local state = Tick.initialState(rootPart.CFrame, 0)
	local viewTrove = ModuleUtils.Trove.new()
	local cosmeticTrove: any? = nil
	local cosmeticsEnabled = false

	local synthInput: Types.Input = {
		tick = 0, steer = 0, throttle = false, brake = false, drift = false, slow = false,
	}
	local getInput = function() return synthInput end

	-- ===== Cosmetic LOD =====
	local function getLocalFocusPosition(): Vector3?
		local localPlayer = Players.LocalPlayer
		local character = localPlayer and localPlayer.Character
		local hrp = character and character:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then return hrp.Position end
		local camera = workspace.CurrentCamera
		if camera then return camera.CFrame.Position end
		return nil
	end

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
		-- ChassisTilt deliberately NOT in this LOD trove (see permanent
		-- attach below). LOD only toggles the expensive distance-only
		-- particle effects (KartFX), not the chassis tilt — which on
		-- detach was zeroing Body.PivotOffset and visibly flattening
		-- the remote kart when the local viewer drifted in/out of 90
		-- studs from it (= "kart tilt sometimes goes back to default
		-- then returns" on ramps).
		local fxHandle = KartFX.attach(kartModel, state, getInput)
		trove:Add(function() fxHandle.detach() end)
		-- Boost flames driven by replicated boost state (BoostActive -> boostTimer).
		local nitroHandle = NitroFlames.attach(kartModel, state, false)
		trove:Add(function() nitroHandle.detach() end)
		local driftSparksHandle = DriftSparks.attach(kartModel, state)
		trove:Add(function() driftSparksHandle.detach() end)
	end

	-- Set by updateCosmeticLOD every LOD_CHECK_INTERVAL, read by the
	-- render bind to decide whether to do the 4-wheel SurfaceFollow.
	-- "near" / "mid" / "far".
	local lodTier: string = "far"

	local function updateCosmeticLOD()
		local focus = getLocalFocusPosition()
		if not focus or not kartModel.Parent then
			lodTier = "far"
			setCosmeticsEnabled(false)
			return
		end
		local d = (state.position - focus).Magnitude
		-- Tier classification kept for the ground-sample LOD switch in
		-- the render bind. KartFX (drift trails / dust) is enabled on
		-- BOTH near AND mid — visible from up to TILT_DIST so the
		-- driving "presence" of remote karts stays readable until they
		-- become true background ambience.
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

	-- Collision FX permanently attached (not LOD-gated like the cosmetic
	-- trail/drift FX) so collision sparks/sound are visible & audible
	-- whether the spectator is up close or 100+ studs away. Triggered
	-- by the collided flag in KartPoseBroadcast.
	local collisionFxHandle = CollisionFX.attach(kartModel)
	viewTrove:Add(function() collisionFxHandle.detach() end)

	-- Chassis tilt also permanent (not LOD-gated). Previously this lived
	-- in setCosmeticsEnabled, but its detach sets Body.PivotOffset to
	-- identity → the kart visibly flattens when the local viewer crosses
	-- the 90-stud LOD threshold. Tilt is cheap (one RenderStep bind, no
	-- particle work) so always-on costs effectively nothing.
	local tiltHandle = ChassisTilt.attach(kartModel, state)
	viewTrove:Add(function() tiltHandle.detach() end)

	-- ===== Snapshot buffer =====
	-- Each broadcast lands here as a Snapshot. The render bind picks the
	-- two snapshots straddling (now_local - RENDER_DELAY) and lerps
	-- between them. Sequence numbers discard out-of-order packets; the
	-- sender's timestamp (sendT) is used to ORDER snapshots in the
	-- buffer (we don't trust local arrival order on UnreliableRemoteEvent).
	type Snapshot = {
		t: number,        -- sender's os.clock() at send time
		seq: number,      -- sender's monotonic counter
		pos: Vector3,
		yaw: number,
		vel: number,
	}
	local snapshots: { Snapshot } = {}
	local lastSeq: number = -math.huge
	local timeOffset: number? = nil  -- (local_now − sender_t) on first packet — used to map sender clock to local clock

	local initialCFrame = rootPart.CFrame
	local _, initialYawValue = initialCFrame:ToOrientation()
	local renderPos = initialCFrame.Position
	local renderYaw = initialYawValue
	-- Suspension state. suspY is the rendered (cushioned) Y; renderPos.Y stays the
	-- raw interpolation target. Both are upvalues so the anti-jitter watcher below
	-- re-asserts the SAME cushioned pose the render bind wrote.
	local suspY = initialCFrame.Position.Y
	local suspYVel = 0
	-- Tracks the position our render-step PivotTo most recently wrote.
	-- Used by the body.CFrame change watcher to detect replication
	-- writes from the server (which now ALSO writes body.CFrame each
	-- KartPoseUpdate so server-side scripts see fresh positions).
	local lastSelfWritePos: Vector3 = initialCFrame.Position
	-- Most-recent velocity (for wheel spin in WheelAnimator).
	local latestVel = 0
	-- Throttle timer for the 4-wheel ground tilt raycast (GROUND_SAMPLE_INTERVAL).
	local lastGroundSampleAt = 0
	-- Tracks the hitbox-viz debug flag so we only FindFirstChild on change.
	local lastHitboxOn = false

	if broadcastRemote and typeof(ownerUserId) == "number" then
		viewTrove:Connect(broadcastRemote.OnClientEvent, function(broadcastOwnerId, pos, yawValue, vel, steer, collided, seq, sendT)
			if broadcastOwnerId ~= ownerUserId then return end
			if typeof(pos) ~= "Vector3" or typeof(yawValue) ~= "number" then return end
			local seqN = if typeof(seq) == "number" then seq else 0
			-- Drop out-of-order packets (UnreliableRemoteEvent makes no
			-- ordering guarantee). Without this an older packet arriving
			-- after a newer one would briefly set the kart back in time.
			if seqN <= lastSeq then return end
			lastSeq = seqN
			local sendTimeN = if typeof(sendT) == "number" then sendT else os.clock()
			-- Sender-clock-to-local-clock offset: locked on first packet,
			-- then small drift correction toward more recent samples so
			-- we tolerate clock skew across machines without compounding.
			local localNow = os.clock()
			if timeOffset == nil then
				timeOffset = localNow - sendTimeN
			else
				-- ~1% per packet drift correction — keeps clocks loosely in sync
				timeOffset = timeOffset * 0.99 + (localNow - sendTimeN) * 0.01
			end

			latestVel = if typeof(vel) == "number" then vel else 0
			state.velocity = latestVel
			synthInput.steer = if typeof(steer) == "number" then math.clamp(steer, -1, 1) else 0

			-- Insert sorted by t. With sequence-ordered receipt this is
			-- almost always an append, but a stale packet that slipped
			-- through could insert mid-buffer.
			local snap: Snapshot = { t = sendTimeN, seq = seqN, pos = pos, yaw = yawValue, vel = latestVel }
			table.insert(snapshots, snap)
			-- Cap buffer size — drop oldest.
			while #snapshots > SNAPSHOT_BUFFER_MAX do
				table.remove(snapshots, 1)
			end

			if collided == true then
				if workspace:GetAttribute("Kart_CollisionLog") == true then
					print(string.format(
						"[CollisionFX/Spectator] received collided=true for owner=%d",
						broadcastOwnerId))
				end
				collisionFxHandle.trigger()
			end
		end)
	end

	-- Ability animation relay: the driver fires a one-shot cosmetic anim it
	-- staged (KartAnim) through the server, which rebroadcasts it here. We stamp
	-- the same os.clock-deadline fields the driver's ChassisTilt reads onto THIS
	-- synthetic state, so our already-attached ChassisTilt plays the identical
	-- flip / spin / balloon-tilt. os.clock is per-process, so applyToState
	-- recomputes the deadline against our local clock; network latency only
	-- phase-shifts the start, which reads as natural lag. pullCosmeticState below
	-- never touches these fields, so the stamped window survives until it expires.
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

	-- ===== Cosmetic state pull =====
	local lastYaw: number = initialYawValue
	local lastYawAt = os.clock()

	local function pullCosmeticState(now: number, posForCosmetics: Vector3, yawForCosmetics: number)
		state.position = posForCosmetics
		state.yaw = yawForCosmetics

		-- Velocity for WheelAnimator's spin rate. Prefer the broadcast
		-- value (set by the KartPoseBroadcast handler above) — it ships
		-- with every pose update and matches the driver's actual speed.
		-- SnapVelocity attribute is the legacy fallback but doesn't
		-- replicate (client-set attribute), so on a server with the
		-- broadcast working it's always nil for spectators.
		if latestVel ~= 0 then
			state.velocity = latestVel
			state.velDirAngle = yawForCosmetics
		else
			local snapVel = kartModel:GetAttribute("SnapVelocity")
			if typeof(snapVel) == "Vector3" then
				local speed = snapVel.Magnitude
				local cosY = math.cos(yawForCosmetics)
				local sinY = math.sin(yawForCosmetics)
				local fwd = Vector3.new(-cosY, 0, sinY)
				local dot = fwd.X * snapVel.X + fwd.Z * snapVel.Z
				state.velocity = if dot >= 0 then speed else -speed
				state.velDirAngle = if speed > 0.1 then math.atan2(snapVel.Z, -snapVel.X) else yawForCosmetics
			else
				state.velocity = 0
				state.velDirAngle = yawForCosmetics
			end
		end

		-- Effect-sync attributes published by the driver's OwnKartView. KartFX
		-- gates on state.drift / state.onGround / state.boostTimer; pulling
		-- these here lets spectators see the same FX the driver sees.
		state.drift = kartModel:GetAttribute("Drifting") == true
		state.onGround = kartModel:GetAttribute("OnGround") ~= false
		state.boostTimer = if kartModel:GetAttribute("BoostActive") == true then 1 else 0
		local tierAttr = kartModel:GetAttribute("DriftTier")
		state.driftTier = if typeof(tierAttr) == "number" then tierAttr else 0
		-- Wall-ride: mirror the driver's roll-onto-wall (ChassisTilt reads these).
		state.wallRideActive = kartModel:GetAttribute("WallRide") == true
		local wallNormalAttr = kartModel:GetAttribute("WallRideNormal")
		state.wallRideNormal = if typeof(wallNormalAttr) == "Vector3" then wallNormalAttr else nil

		-- Steer comes from the broadcast handler now (synthInput.steer is
		-- set there directly). Fallback to yaw-rate-derived estimate if
		-- the buffer is empty (no broadcasts received yet).
		local newestT = if #snapshots > 0 then snapshots[#snapshots].t else nil
		if newestT == nil or (timeOffset and now - (newestT + timeOffset) > 0.5) then
			local dt = math.max(now - lastYawAt, 1 / 240)
			local yawDelta = MathUtil.shortestArcDelta(yawForCosmetics, lastYaw)
			local yawRate = yawDelta / dt
			synthInput.steer = math.clamp(yawRate / 2.0, -1, 1)
		end
		lastYaw = yawForCosmetics
		lastYawAt = now
	end

	-- ===== Render =====
	-- Per-spectator local tilt: run the same 4-wheel SurfaceFollow
	-- sample the driver does, but at the spectator's *rendered* kart
	-- position. Why per-client instead of broadcasting the driver's
	-- normal: extrapolation can put renderPos slightly ahead/behind
	-- the driver's actual position, and the ground under those two
	-- spots can differ (turns, slope changes, road segment seams).
	-- Sampling locally guarantees the tilt matches the ground under
	-- the kart the spectator is actually seeing, not where the driver
	-- claims to be a ping ago.
	local groundRcParams = RaycastParams.new()
	groundRcParams.FilterType = Enum.RaycastFilterType.Exclude
	-- IMPORTANT: must exclude *every* kart in workspace, not just this
	-- one. Otherwise the 4-wheel ground probe can hit another kart's
	-- anchored Body (CanQuery=true) and return that as the "ground" —
	-- yields garbage normals when two karts are close. Rebuilt on each
	-- ChildAdded / ChildRemoved on workspace.Karts.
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
		-- Render-time on the sender's clock: we want to display the kart
		-- as it was RENDER_DELAY seconds ago, so we always have a future
		-- snapshot to interpolate INTO (no extrapolation, no overshoot).
		local renderT_sender: number? = nil
		if timeOffset then
			renderT_sender = (now - timeOffset) - RENDER_DELAY
		end

		local sampleSnap: Snapshot? = nil      -- snapshot whose pose we'll use for tilt / wheel anim
		local newRenderPos: Vector3 = renderPos
		local newRenderYaw: number = renderYaw

		if renderT_sender ~= nil and #snapshots > 0 then
			-- Find the two snapshots S1, S2 with S1.t <= renderT_sender <= S2.t.
			-- Linear scan from the end (most recent) is fast enough for
			-- ≤32 snapshots; could binary search if buffer grows.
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

			if s1 and s2 then
				-- Interpolate between s1 and s2.
				local span = s2.t - s1.t
				local alpha = if span > 1e-4 then (renderT_sender - s1.t) / span else 0
				alpha = math.clamp(alpha, 0, 1)
				newRenderPos = s1.pos:Lerp(s2.pos, alpha)
				newRenderYaw = s1.yaw + MathUtil.shortestArcDelta(s2.yaw, s1.yaw) * alpha
				sampleSnap = s1
			elseif s1 then
				-- renderT is past the newest snapshot: a network gap starved the
				-- buffer. Freezing here (then snapping to the next packet) is the
				-- "remote kart teleports" jump. COAST instead: extrapolate from the
				-- newest snapshot along the velocity + yaw-rate estimated from the
				-- last two, capped at MAX_EXTRAPOLATION so a long gap can't fling it.
				-- The next packet corrects the small remaining error smoothly.
				local newest = s1
				local prev = snapshots[#snapshots - 1]
				local extrapT = math.min(renderT_sender - newest.t, MAX_EXTRAPOLATION)
				if prev and newest.t > prev.t then
					local segDt = newest.t - prev.t
					newRenderPos = newest.pos + (newest.pos - prev.pos) / segDt * extrapT
					newRenderYaw = newest.yaw + MathUtil.shortestArcDelta(newest.yaw, prev.yaw) / segDt * extrapT
				else
					newRenderPos = newest.pos
					newRenderYaw = newest.yaw
				end
				sampleSnap = newest
			else
				-- renderT is before our oldest snapshot — we just attached
				-- or buffer was cleared. Use oldest available.
				local s = snapshots[1]
				newRenderPos = s.pos
				newRenderYaw = s.yaw
				sampleSnap = s
			end

			-- Teleport guard: if the chosen target jumped far from where
			-- we currently render, snap instead of lerping over big gap.
			-- Buffer-driven snaps come from unstuck / respawn, not normal
			-- motion.
			if (newRenderPos - renderPos).Magnitude > TELEPORT_THRESHOLD then
				renderPos = newRenderPos
				renderYaw = newRenderYaw
			else
				renderPos = newRenderPos
				renderYaw = newRenderYaw
			end

			-- Drop snapshots older than ~2× RENDER_DELAY so the buffer
			-- doesn't grow without bound on a long session.
			local horizon = renderT_sender - RENDER_DELAY * 2
			while #snapshots > 1 and snapshots[1].t < horizon do
				table.remove(snapshots, 1)
			end
		else
			-- Bootstrap: no broadcasts yet. Sit at the current Body.CFrame
			-- (server-spawned pose). When the first broadcast arrives the
			-- snapshot path takes over.
			local cf = rootPart.CFrame
			local _, yawNow = cf:ToOrientation()
			renderPos = cf.Position
			renderYaw = yawNow
		end

		-- Ground sampling — LOD-tiered. Skipped at "far" tier to save 4
		-- raycasts per frame per distant kart (8 distant karts = 32
		-- rays/frame freed up). ChassisTilt smooths to flat naturally
		-- when normal = yAxis, so the kart visibly eases to upright as
		-- it crosses the TILT_DIST threshold instead of snapping.
		if lodTier == "far" then
			state.lastGroundNormal = Vector3.yAxis
			state.onGround = true
		elseif now - lastGroundSampleAt >= GROUND_SAMPLE_INTERVAL then
			lastGroundSampleAt = now
			-- Throttled to ~30Hz (ChassisTilt smooths the normal); ~halves raycasts.
			-- Sample ground at the snapshot's authoritative position
			-- (not renderPos — with interpolation we always have an
			-- accurate "where the driver was at that moment" so tilt
			-- is exact). Fall back to renderPos if buffer is empty.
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
			if not state.onGround then
				-- Airborne: snapshot interpolation already smooths the motion; snap.
				suspY = targetY
				suspYVel = 0
			else
				suspY, suspYVel = SuspensionPhysics.groundedStep(suspY, suspYVel, targetY, dt)
			end
		end
		local cushionedPos = Vector3.new(renderPos.X, suspY, renderPos.Z)

		-- Yaw-only PivotTo. ChassisTilt at priority Camera-1 will set
		-- Body.PivotOffset to apply the tilt visually after this write.
		kartModel:PivotTo(CFrame.new(cushionedPos) * CFrame.fromOrientation(0, renderYaw, 0))

		-- Cache the position we just wrote so the property watcher below
		-- can distinguish "our PivotTo" from "Roblox replicated a
		-- server-side body.CFrame on us". Compare positions (cheaper
		-- and tolerant of float wobble vs comparing whole CFrames).
		lastSelfWritePos = cushionedPos

		-- Hitbox viz: toggle the _hitboxViz part's transparency from
		-- workspace.Kart_HitboxViz (H key in InputGather). Local-only.
		-- Hitbox viz (H key, debug). Only touch the part when the flag is on or
		-- just turned off, so the common (off) case skips the per-frame FindFirstChild.
		local hitboxOn = workspace:GetAttribute("Kart_HitboxViz") == true
		if hitboxOn or hitboxOn ~= lastHitboxOn then
			local hitboxViz = kartModel:FindFirstChild("_hitboxViz") :: BasePart?
			if hitboxViz then
				hitboxViz.Transparency = if hitboxOn then 0.4 else 1
			end
		end
		lastHitboxOn = hitboxOn

		pullCosmeticState(os.clock(), renderPos, renderYaw)
	end)

	-- Anti-jitter watcher. The server writes body.CFrame on every
	-- KartPoseUpdate (so server-side queries see fresh positions);
	-- Roblox replicates that CFrame to spectators between our render
	-- frames. Normally the next render-step PivotTo (priority Camera-2)
	-- overwrites it before render, but a missed frame would briefly
	-- show the server value. This signal-driven check re-asserts our
	-- intended pose the instant a non-self write lands, so even a
	-- render hitch can't surface the replicated CFrame visually.
	--
	-- Epsilon must exceed normal float roundtrip on PivotTo writes
	-- (~0.01 studs); set comfortably above to avoid feedback loops.
	local POS_EPSILON = 0.5
	viewTrove:Connect(rootPart:GetPropertyChangedSignal("CFrame"), function()
		if (rootPart.Position - lastSelfWritePos).Magnitude < POS_EPSILON then return end
		-- External write detected — restore the smoothed (cushioned) pose. Rebuild
		-- it from the same upvalues the render bind used so the suspension Y holds.
		local cushionedPos = Vector3.new(renderPos.X, suspY, renderPos.Z)
		kartModel:PivotTo(CFrame.new(cushionedPos) * CFrame.fromOrientation(0, renderYaw, 0))
		lastSelfWritePos = cushionedPos
	end)

	-- ===== LOD loop =====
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
		viewTrove:Clean()
	end

	return { onSnapshot = function(_snap) end, detach = detach }
end

return RemoteKartView
