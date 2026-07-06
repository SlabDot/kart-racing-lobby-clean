	--!strict
	-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
	--@title: RemoteKartView
	--[[
	Spectator view of someone else's kart. Body is anchored; the driver publishes its
	post-tick pose at 60Hz via KartPoseBroadcast, and each render frame we draw the kart
	at (now - RENDER_DELAY) by interpolating the two straddling snapshots. The driver's
	character is welded to the server-owned Body, so we re-pin its HRP to the seat locally
	each frame (driver-pin bind) to track the delayed pose. Cosmetics read state.*.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Sim"):WaitForChild("Tick"))
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
local Types = require(Kart:WaitForChild("Types"))
local SurfaceFollow = require(Kart:WaitForChild("Sim"):WaitForChild("Surface"):WaitForChild("SurfaceFollow"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local SuspensionPhysics = require(Kart:WaitForChild("Sim"):WaitForChild("SuspensionPhysics"))
local KartAnim = require(Kart:WaitForChild("KartAnim"))

local WheelAnimator = require(script.Parent.Parent:WaitForChild("Animation"):WaitForChild("WheelAnimator"))
local ChassisTilt = require(script.Parent.Parent:WaitForChild("Animation"):WaitForChild("ChassisTilt"))
local KartFX = require(script.Parent.Parent:WaitForChild("Effects"):WaitForChild("KartFX"))
local NitroFlames = require(script.Parent.Parent:WaitForChild("Effects"):WaitForChild("NitroFlames"))
local DriftSparks = require(script.Parent.Parent:WaitForChild("Effects"):WaitForChild("DriftSparks"))
local CollisionFX = require(script.Parent.Parent:WaitForChild("Effects"):WaitForChild("CollisionFX"))
local getLocalFocusPosition = require(script.Parent:WaitForChild("RemoteKartView_FocusPosition"))

-- Render each kart RENDER_DELAY in the past so there's always a future snapshot to
-- interpolate INTO -- absorbs jitter / packet loss / reordering at the cost of fixed
-- latency, and never extrapolates forward.
local RENDER_DELAY = 0.10
local SNAPSHOT_BUFFER_MAX = 32       -- ~0.5s of 60Hz packets
-- A position jump past this is a teleport (respawn/unstuck): hard-snap, don't lerp.
local TELEPORT_THRESHOLD = 60
-- On a buffer starve (network gap), coast forward at most this long from the newest
-- snapshot before holding, so a stall can't fling the kart past where it is. This is
-- what stops remote karts freezing then snapping forward.
local MAX_EXTRAPOLATION = 0.2
-- Spectator ground-tilt raycast re-sample interval; ~30Hz (ChassisTilt smooths the
-- normal) halves raycasts per visible kart.
local GROUND_SAMPLE_INTERVAL = 1 / 30

-- Tiered LOD: near (FX + 4-ray ground tilt), mid (same), far (no particles, no ground
-- sampling -- kart eases to flat, wheels + tilt smoothing stay on). FX currently run
-- through TILT_DIST; FX_DIST is kept for eventual near/mid FX tapering.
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

	-- KartPoseBroadcast: this owner's 60Hz pose updates. We overwrite Body.CFrame
	-- locally (anchored, so no replication), bypassing Roblox's ~20-30Hz anchored
	-- throttle that made remote karts look laggy.
	local ownerUserId = kartModel:GetAttribute("OwnerUserId")
	local broadcastFolder = ReplicatedStorage:WaitForChild("Events", 30)
	local broadcastRemote: UnreliableRemoteEvent? = nil
	if broadcastFolder then
		local found = broadcastFolder:WaitForChild("KartPoseBroadcast", 30)
		if found and found:IsA("UnreliableRemoteEvent") then
			broadcastRemote = found
		end
	end

	-- Ride height/hitbox must come from the DISPLAYED model: a cosmetic skin swaps the model
	-- (e.g. Kart5 wearing the Kart8 body), whose wheel geometry differs from the base kartId's,
	-- so resolving off KartTemplates[kartId] sinks the kart. The replicated model's Name is the
	-- skin's template name; fall back to kartId when it isn't a skin.
	local templateModel = (ReplicatedStorage.KartTemplates:FindFirstChild(kartModel.Name)
		or ReplicatedStorage.KartTemplates:FindFirstChild(kartId)) :: Model?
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
		-- Boost flames driven by replicated boost state (BoostActive -> boostTimer).
		local nitroHandle = NitroFlames.attach(kartModel, state, false)
		trove:Add(function() nitroHandle.detach() end)
		local driftSparksHandle = DriftSparks.attach(kartModel, state)
		trove:Add(function() driftSparksHandle.detach() end)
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

	-- Chassis tilt permanent too: LOD-detaching it sets PivotOffset to identity and
	-- flattens the kart at the threshold. Cheap (one bind), so always-on is free.
	local tiltHandle = ChassisTilt.attach(kartModel, state)
	viewTrove:Add(function() tiltHandle.detach() end)

	-- Each broadcast lands as a Snapshot; the render bind lerps the two straddling
	-- (now - RENDER_DELAY). Ordered by sender timestamp, not local arrival order.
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
	-- suspY is the rendered (cushioned) Y; renderPos.Y stays the raw target. Upvalues
	-- so the anti-jitter watcher can re-assert the same cushioned pose.
	local suspY = initialCFrame.Position.Y
	local suspYVel = 0
	-- Position our render PivotTo last wrote, so the CFrame watcher can tell our
	-- write from a server replication write.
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
			-- Drop out-of-order packets; an older one arriving late would set the kart back.
			if seqN <= lastSeq then return end
			lastSeq = seqN
			local sendTimeN = if typeof(sendT) == "number" then sendT else os.clock()
			-- Sender-to-local clock offset: locked on first packet, then drift-corrected so
			-- we tolerate clock skew without compounding.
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

			-- Insert by t (usually an append; a stale packet could land mid-buffer).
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

		-- Velocity for WheelAnimator. Prefer the broadcast value; SnapVelocity is the
		-- legacy fallback but doesn't replicate (client-set attr).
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

		-- Effect-sync attributes from the driver so spectators see the same FX.
		state.drift = kartModel:GetAttribute("Drifting") == true
		state.onGround = kartModel:GetAttribute("OnGround") ~= false
		state.boostTimer = if kartModel:GetAttribute("BoostActive") == true then 1 else 0
		local tierAttr = kartModel:GetAttribute("DriftTier")
		state.driftTier = if typeof(tierAttr) == "number" then tierAttr else 0
		-- Wall-ride: mirror the driver's roll-onto-wall (ChassisTilt reads these).
		state.wallRideActive = kartModel:GetAttribute("WallRide") == true
		local wallNormalAttr = kartModel:GetAttribute("WallRideNormal")
		state.wallRideNormal = if typeof(wallNormalAttr) == "Vector3" then wallNormalAttr else nil

		-- Steer comes from the broadcast; fall back to a yaw-rate estimate if the
		-- buffer is empty.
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
		-- Render-time on the sender's clock: display the kart as of RENDER_DELAY ago.
		local renderT_sender: number? = nil
		if timeOffset then
			renderT_sender = (now - timeOffset) - RENDER_DELAY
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
			elseif s1 then
				-- Past the newest snapshot (network gap). COAST from it along the last segment's
				-- velocity/yaw-rate, capped at MAX_EXTRAPOLATION, instead of freezing+snapping.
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

			-- Drop snapshots older than ~2x RENDER_DELAY so the buffer stays bounded.
			local horizon = renderT_sender - RENDER_DELAY * 2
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
			local simSusp = workspace:GetAttribute("Kart_SimSusp") == true
			if simSusp or not state.onGround then
				-- simSusp: already smooth. Airborne: snapshot interp already smooths.
				suspY = targetY
				suspYVel = 0
			else
				suspY, suspYVel = SuspensionPhysics.groundedStep(suspY, suspYVel, targetY, dt)
			end
		end
		local cushionedPos = Vector3.new(renderPos.X, suspY, renderPos.Z)

		-- Yaw-only PivotTo; ChassisTilt (Camera-1) applies the visual tilt after this.
		kartModel:PivotTo(CFrame.new(cushionedPos) * CFrame.fromOrientation(0, renderYaw, 0))

		-- Cache what we wrote so the CFrame watcher can tell our PivotTo from a server
		-- replication write (compare positions, tolerant of float wobble).
		lastSelfWritePos = cushionedPos

		-- Hitbox viz (H key, debug), local-only. Only touch the part when the flag is on
		-- or just turned off, so the common off case skips a per-frame FindFirstChild.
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

	-- Anti-jitter: the server also writes Body.CFrame each update and Roblox can
	-- replicate it between our render frames. This re-asserts our pose the instant a
	-- non-self write lands, so a render hitch can't surface the server value.
	-- Epsilon must exceed PivotTo's float roundtrip (~0.01) to avoid a feedback loop.
	local POS_EPSILON = 0.5
	viewTrove:Connect(rootPart:GetPropertyChangedSignal("CFrame"), function()
		if (rootPart.Position - lastSelfWritePos).Magnitude < POS_EPSILON then return end
		-- External write: restore the cushioned pose from the same upvalues the render
		-- bind used so the suspension Y holds.
		local cushionedPos = Vector3.new(renderPos.X, suspY, renderPos.Z)
		kartModel:PivotTo(CFrame.new(cushionedPos) * CFrame.fromOrientation(0, renderYaw, 0))
		lastSelfWritePos = cushionedPos
	end)

	-- Driver-character pin (spectator-only). The driver is welded to the server-owned Body
	-- so it renders at the current server pose and floats off our delayed kart. Re-apply
	-- the seat weld locally each frame to snap its HRP to OUR rendered seat. Runs at Camera
	-- (after ChassisTilt's Camera-1 re-pivot) so it uses the tilted seat CFrame; no-op when
	-- unmounted. OwnKartView renders in real time and never needs this.
	if seatPart then
		viewTrove:BindToRenderStep(driverPinBindName, Enum.RenderPriority.Camera.Value, function()
			if not kartModel.Parent then return end
			local weld = seatPart:FindFirstChild(SEAT_WELD_NAME)
			if not weld or not weld:IsA("Weld") or weld.Part0 ~= seatPart then return end
			local hrp = weld.Part1
			if hrp and hrp.Parent then
				-- Same constraint the weld enforces: hrp = seat * C0 * C1:Inverse().
				hrp.CFrame = seatPart.CFrame * weld.C0 * weld.C1:Inverse()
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
