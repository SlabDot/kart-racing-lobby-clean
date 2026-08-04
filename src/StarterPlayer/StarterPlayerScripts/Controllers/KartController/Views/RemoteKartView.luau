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

-- Render each kart RENDER_DELAY in the past so there's always a future snapshot to
-- interpolate INTO -- absorbs jitter / packet loss / reordering at the cost of fixed
-- latency, and never extrapolates forward.
local RENDER_DELAY = 0.10
-- Spectators have no local input to feel latency against, so buffer depth is nearly free: 0.25 rides
-- out several dropped unreliable packets in a row instead of dropping onto the MAX_EXTRAPOLATION
-- coast, which reads as a stutter/snap.
local SPECTATE_RENDER_DELAY = 0.25
-- Seconds of delay retargeted per second. Snapping the delay would jump render time and lurch every
-- kart at once; slewing warps playback ~35% off real speed for a beat instead, which reads as nothing.
local RENDER_DELAY_SLEW = 0.35
local SNAPSHOT_BUFFER_MAX = 32       -- ~0.5s of 60Hz packets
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
local function ensureDispatcher()
	if dispatcherConnected then return end
	dispatcherConnected = true
	Net.KartPoseBroadcast.On(function(batch)
		local base = batch.Base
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
local delayDriverBound = false
local function ensureRenderDelayDriver()
	if delayDriverBound then return end
	delayDriverBound = true
	RunService:BindToRenderStep("KartRenderDelay", Enum.RenderPriority.First.Value, function(dt)
		local lp = Players.LocalPlayer
		local spectating = lp ~= nil and lp:GetAttribute(Zones.ATTR) == Zones.Zone.Spectate
		local target = if spectating then SPECTATE_RENDER_DELAY else RENDER_DELAY
		-- Live tuning knob (same family as Kart_PoseHz): deeper = smoother but staler opponents.
		local override = workspace:GetAttribute("Kart_RenderDelay")
		if typeof(override) == "number" and override > 0 then
			target = override
		end
		local step = RENDER_DELAY_SLEW * dt
		activeRenderDelay = math.clamp(target, activeRenderDelay - step, activeRenderDelay + step)
	end)
end

local RemoteKartView = {}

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
	local timeOffset: number? = nil  -- (local_now − sender_t) on first packet — used to map sender clock to local clock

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
			-- Server-to-local clock offset: locked on first packet, then drift-corrected so we tolerate
			-- clock skew without compounding. The absolute epoch cancels here (it's a local↔server bridge).
			local localNow = os.clock()
			if timeOffset == nil then
				timeOffset = localNow - sendTimeN
			else
				-- ~1% per packet drift correction — keeps clocks loosely in sync
				timeOffset = timeOffset * 0.99 + (localNow - sendTimeN) * 0.01
			end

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
		-- Render-time on the sender's clock: display the kart as of activeRenderDelay ago (deeper
		-- while spectating; see SPECTATE_RENDER_DELAY).
		local renderT_sender: number? = nil
		if timeOffset then
			renderT_sender = (now - timeOffset) - activeRenderDelay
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

			if s1 and s2 then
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
				end
			elseif s1 then
				-- Past the newest snapshot (network gap). COAST from it along the last segment's
				-- velocity/yaw-rate, capped at MAX_EXTRAPOLATION, instead of freezing+snapping.
				local newest = s1
				local prev = snapshots[#snapshots - 1]
				local gapT = renderT_sender - newest.t
				local extrapT = math.min(gapT, MAX_EXTRAPOLATION)
				if prev and newest.t > prev.t then
					local segDt = newest.t - prev.t
					local coastPos = newest.pos + (newest.pos - prev.pos) / segDt * extrapT
					local coastYaw = newest.yaw + MathUtil.shortestArcDelta(newest.yaw, prev.yaw) / segDt * extrapT
					local recover = math.clamp((gapT - MAX_EXTRAPOLATION) / EXTRAP_RECOVER, 0, 1)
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

			-- Teleport guard for unstuck/respawn jumps (snap, don't lerp the gap).
			if (newRenderPos - renderPos).Magnitude > TELEPORT_THRESHOLD then
				renderPos = newRenderPos
				renderYaw = newRenderYaw
			else
				renderPos = newRenderPos
				renderYaw = newRenderYaw
			end

			-- Drop snapshots older than ~2x the active delay so the buffer stays bounded. Tracks
			-- activeRenderDelay, or a slew toward the deeper spectate buffer would prune the history
			-- it is about to need.
			local horizon = renderT_sender - activeRenderDelay * 2
			while #snapshots > 1 and snapshots[1].t < horizon do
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
		viewTrove:Clean()
	end

	return { onSnapshot = function(_snap) end, detach = detach }
end

return RemoteKartView
