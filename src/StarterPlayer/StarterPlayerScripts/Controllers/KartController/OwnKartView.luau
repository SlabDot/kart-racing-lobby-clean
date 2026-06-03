--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: OwnKartView
--[[
	Driver-side view for the local player's kart under the network-ownership
	sync model.

	The server has given this client physics ownership of the kart Body. We
	run the Tick integrator at a fixed step (60 Hz), write Body.CFrame each
	step, and the Roblox engine replicates those writes to every other
	client at native rate with built-in receive-side smoothing. No snapshot
	round-trip, no server reconcile, no replay buffer, no render chase.

	Things we still do client-side:
	  * Fixed-step accumulator drives Tick.run(state, input, world, stats).
	  * Pose write: PivotTo to the post-tick CFrame.
	  * Publish "Velocity" / "Yaw" attributes so RemoteContactProvider on
	    other clients can run their kart-vs-kart contact predictor against
	    a known velocity (not derived from Body.CFrame deltas).
	  * Listen for the server's UnstuckTick attribute to re-bootstrap state
	    from Body.CFrame after a server-driven teleport.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Tick"))
local Wallcast = require(Kart:WaitForChild("Wall"):WaitForChild("Wallcast"))
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))
local SuspensionPhysics = require(Kart:WaitForChild("SuspensionPhysics"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local KartRemotes = (function()
	-- Vanilla RemoteEvent lookup helpers. Replace the prior ZapClient
	-- require — the codegen step was fragile and silently broke any
	-- event whose codegen lagged the IDL.
	local function eventsFolder(): Folder
		return ReplicatedStorage:WaitForChild("Events") :: Folder
	end
	local function wait(name: string): RemoteEvent
		return eventsFolder():WaitForChild(name) :: RemoteEvent
	end
	return {
		CoinDelta = function() return wait("KartCoinDelta") end,
		UnstuckRequest = function() return wait("KartUnstuckRequest") end,
		UnstuckResult = function() return wait("KartUnstuckResult") end,
	}
end)()

local InputGather = require(script.Parent:WaitForChild("InputGather"))
local DebugHUD = require(script.Parent:WaitForChild("DebugHUD"))
local WheelAnimator = require(script.Parent:WaitForChild("WheelAnimator"))
local AbilityClient = require(script.Parent:WaitForChild("AbilityClient"))
local Karts = require(ReplicatedStorage:WaitForChild("Shared")
	:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Karts"))
local Effects = require(ReplicatedStorage:WaitForChild("Shared")
	:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Effects"))
local KartCamera = require(script.Parent:WaitForChild("KartCamera"))
local ChassisTilt = require(script.Parent:WaitForChild("ChassisTilt"))
local KartFX = require(script.Parent:WaitForChild("KartFX"))
local NitroFlames = require(script.Parent:WaitForChild("NitroFlames"))
local DriftSparks = require(script.Parent:WaitForChild("DriftSparks"))
local RevFX = require(script.Parent:WaitForChild("RevFX"))
local SpeedHUD = require(script.Parent:WaitForChild("SpeedHUD"))
local CollisionFX = require(script.Parent:WaitForChild("CollisionFX"))
local RemoteContactProvider = require(script.Parent:WaitForChild("RemoteContactProvider"))
local KartDebug = require(script.Parent:WaitForChild("KartDebug"))
local DebugFlags = require(Kart:WaitForChild("DebugFlags"))

-- Cap on sim ticks per Heartbeat so a single long hitch doesn't burn CPU
-- catching up indefinitely. Anything dropped is silently skipped — the kart
-- just doesn't move during the hitch, which is correct.
local MAX_SIM_TICKS_PER_HEARTBEAT = 4

-- Vanilla UnreliableRemoteEvent for high-frequency driver-to-server pose
-- updates. Created server-side in KartService/Net/Inbound.luau. We use a
-- plain remote (not Zap) because the Zap-generated client is regenerated
-- by hand-running the plugin, and the pose hot path can't quietly noop
-- when the codegen is behind the IDL.
local eventsFolder = ReplicatedStorage:WaitForChild("Events", 30)
local kartPoseRemote: UnreliableRemoteEvent? = nil
if eventsFolder then
	local found = eventsFolder:WaitForChild("KartPoseUpdate", 30)
	if found and found:IsA("UnreliableRemoteEvent") then
		kartPoseRemote = found
	end
end
if not kartPoseRemote then
	warn("[OwnKartView] KartPoseUpdate remote missing — peers will see frozen karts")
end

local function showUnstuckResult(result)
	local success = result.Success == true
	local reason = tostring(result.Reason or "Failed")
	local text = reason
	if reason == "Cooldown" then
		text = string.format("Cooldown %.1fs", tonumber(result.CooldownRemaining) or 0)
	end
	local ok = pcall(function()
		StarterGui:SetCore("SendNotification", {
			Title = if success then "Kart unstuck" else "Unstuck failed",
			Text = text,
			Duration = 2,
		})
	end)
	if not ok then
		if success then print("[Kart] Unstuck succeeded") else warn("[Kart] Unstuck failed: " .. text) end
	end
end

local function inferBoostMagnitudeFallback(): number
	local maxPower = 0
	for _, inst in workspace:GetDescendants() do
		local power = inst:GetAttribute("BoostPower")
		if typeof(power) == "number" and power > maxPower then
			maxPower = power
		end
	end
	return maxPower
end

local nextHandleId = 0

export type Handle = {
	onSnapshot: (snap: Types.Snapshot) -> (),
	detach: () -> (),
	failed: boolean?,
}

local OwnKartView = {}

-- Build marker, do not remove — proves which version of this file is
-- actually loaded in Studio. If the error you're seeing references a
-- line that doesn't match the current source, this print will be
-- silent and you're running cached code.
print("[OwnKartView] BUILD: collision-fx-fix-v2 loaded")

function OwnKartView.attach(kartModel: Model, kartId: string): Handle
	nextHandleId = nextHandleId + 1
	local poseBindName = "KartOwnRender_" .. nextHandleId

	local rootPart = kartModel:WaitForChild("Body", 5) :: BasePart?
	if not rootPart then
		warn("[OwnKartView] Body did not replicate within timeout, attach failed")
		return { onSnapshot = function() end, detach = function() end, failed = true }
	end
	local overlapProbe = kartModel:WaitForChild("_overlapProbe", 5) :: BasePart?
	if not overlapProbe then
		warn("[OwnKartView] _overlapProbe did not replicate within timeout, attach failed")
		return { onSnapshot = function() end, detach = function() end, failed = true }
	end
	local seatPart = kartModel:FindFirstChildOfClass("Seat")
	if not kartModel.PrimaryPart then
		kartModel.PrimaryPart = rootPart
	end

	local templateModel = ReplicatedStorage.KartTemplates:FindFirstChild(kartId) :: Model?
	local stats = KartConfigs.resolveForModel(kartId, templateModel or kartModel)
	local state = Tick.initialState(rootPart.CFrame, 0)

	local snapshotBoostMagnitudeFallback = inferBoostMagnitudeFallback()
	local viewTrove = ModuleUtils.Trove.new()

	-- Kart-kart contact provider. Reads other karts' position/velocity
	-- attributes to feed the integrator's bump resolver.
	local contactProvider = RemoteContactProvider.new({
		kartModel = kartModel,
		rootPart = rootPart,
		stats = stats,
		trove = viewTrove,
	})
	local world: Types.World = {
		rcParams = contactProvider.makeRaycastParams(),
		overlapParams = contactProvider.makeOverlapParams(),
		isClient = true,
		preTickContacts = contactProvider.preTickContacts,
		getKartContact = contactProvider.getKartContact,
	}
	contactProvider.onFiltersChanged(function()
		world.rcParams = contactProvider.makeRaycastParams()
		world.overlapParams = contactProvider.makeOverlapParams()
	end)

	local accumulator = 0
	-- Wall-clock of the most recent fixedStep, used to interpolate the render
	-- pose. The Heartbeat `accumulator` can't drive the render alpha: Heartbeat
	-- runs AFTER RenderStep within a frame, so the render bind would read last
	-- frame's leftover, giving ~1-tick latency at 60/30 fps and a sawtooth at
	-- odd framerates. Measuring elapsed time since the last tick at RENDER time
	-- is framerate-independent and smooth (mirrors RemoteKartView).
	local lastTickClock = os.clock()
	local latestInput: Types.Input? = nil
	local clientTick = 0
	-- Outbound pose sequence — monotonically incrementing. Server forwards
	-- it; spectators use it to discard out-of-order broadcasts (the
	-- KartPoseBroadcast is UnreliableRemoteEvent → can deliver out of
	-- order on lossy networks, briefly setting the kart back in time).
	local outSeq = 0

	-- Per-tick wall-hit / collision pulse counters. Spectators detect the
	-- attribute value change (not its absolute number) and trigger a
	-- one-frame VFX. Saves having to flip a boolean back to false.
	local wallHitPulse = 0
	local collidedPulse = 0
	-- Forward-declared so publishContactAttributes below captures it as
	-- an upvalue. The actual assignment happens further down in attach()
	-- (CollisionFX.attach call). Without this forward declaration the
	-- name resolves as global (nil) at function-define time and we get
	-- "attempt to index nil with 'trigger'" on first collision.
	local collisionFxHandle: CollisionFX.Handle? = nil
	local function publishContactAttributes()
		-- Local-only attributes (RemoteContactProvider on this client reads
		-- these for kart-vs-kart contact prediction). Client-set attributes
		-- do NOT replicate to other clients; cross-client pose sync goes via
		-- the KartPoseUpdate Unreliable event below.
		local cosA = math.cos(state.velDirAngle)
		local sinA = math.sin(state.velDirAngle)
		local velVec = Vector3.new(-cosA * state.velocity, 0, sinA * state.velocity)
		kartModel:SetAttribute("SnapPosition", state.position)
		kartModel:SetAttribute("SnapYaw", state.yaw)
		kartModel:SetAttribute("SnapVelocity", velVec)
		-- Synced server clock so a spectator's RemoteContactProvider computes a
		-- correct time-since-snapshot (os.clock() is per-process, not shared).
		kartModel:SetAttribute("SnapTimestamp", workspace:GetServerTimeNow())
		kartModel:SetAttribute("Drifting", state.drift)
		kartModel:SetAttribute("DriftTier", state.driftTier)
		kartModel:SetAttribute("OnGround", state.onGround)
		kartModel:SetAttribute("BoostActive", state.boostTimer > 0)
		-- Wall-ride state for cosmetics (chassis bank toward the wall) and so
		-- spectators can mirror it. Normal is the wall's outward face; nil/none
		-- when not riding.
		kartModel:SetAttribute("WallRide", state.wallRideActive)
		kartModel:SetAttribute("WallRideNormal", state.wallRideNormal)
		if state.wallHitFlag then
			wallHitPulse += 1
			kartModel:SetAttribute("WallHitPulse", wallHitPulse)
			-- Wall bonk also fires the collision FX (sparks + thud).
			-- The CollisionFX module's internal cooldown prevents
			-- stacking when wall contact is sustained.
			if collisionFxHandle then collisionFxHandle.trigger() end
			if workspace:GetAttribute("Kart_CollisionLog") == true then
				print("[CollisionFX] WALL HIT → trigger()")
			end
		end
		if state.collidedThisTick then
			collidedPulse += 1
			kartModel:SetAttribute("CollidedPulse", collidedPulse)
			-- Kart-vs-kart collision burst.
			if collisionFxHandle then collisionFxHandle.trigger() end
			if workspace:GetAttribute("Kart_CollisionLog") == true then
				print("[CollisionFX] KART HIT → trigger()")
			end
		end
		-- Stream pose to the server via Unreliable event. Server applies
		-- yaw-only Body.CFrame; chassis tilt is per-client cosmetic via
		-- ChassisTilt's Body.PivotOffset and is computed locally on
		-- each spectator (not sent over the wire) so the tilt matches
		-- the ground under the *rendered* kart position rather than the
		-- driver's possibly-extrapolation-delayed actual position.
		local steerInput = if latestInput then latestInput.steer else 0
		outSeq = outSeq + 1
		local sendT = os.clock()
		if kartPoseRemote then
			kartPoseRemote:FireServer(
				state.position,
				state.yaw,
				state.velDirAngle,
				state.velocity,
				state.drift,
				state.onGround,
				state.boostTimer > 0,
				steerInput,
				state.collidedThisTick == true,
				outSeq,
				sendT,
				state.driftTier,
				state.ramUntil ~= nil and os.clock() < (state.ramUntil :: number)
			)
		end
	end

	-- Re-bootstrap predicted state from the live Body whenever the server
	-- teleports us (unstuck / respawn). Avoids the integrator carrying
	-- pre-warp velocity through the snap.
	local function rebootstrapFromBody()
		if not rootPart.Parent then return end
		local cf = rootPart.CFrame
		state.position = cf.Position
		local _, yaw, _ = cf:ToOrientation()
		state.yaw = yaw
		state.velDirAngle = yaw
		state.velocity = 0
		state.verticalVel = 0
		state.airHorizontalVel = nil
		state.onGround = false
		state.drift = false
		state.driftDir = 0
		state.driftCharge = 0
		state.driftTier = 0
		state.prevDriftInput = false
		state.wallHitFlag = false
		state.pendingImpulse = Vector3.zero
		state.pendingSeparation = Vector3.zero
		state.collidedThisTick = false
		state.justLeftGround = false
		state.lastGroundNormal = Vector3.yAxis
		state.bounceStunTicksRemaining = 0
		state.sustainTimer = 0
		state.sustainBonus = 0
		state.wallRideActive = false
		state.wallRideNormal = nil
		state.wallRideGrace = 0
	end

	viewTrove:Connect(kartModel:GetAttributeChangedSignal("UnstuckTick"), rebootstrapFromBody)

	-- Coin attribute push: server is authoritative for the Coins counter,
	-- so reflect changes into our local state for HUD/FX.
	viewTrove:Connect(kartModel:GetAttributeChangedSignal("Coins"), function()
		local n = kartModel:GetAttribute("Coins")
		if typeof(n) == "number" then state.coins = n end
	end)
	local coinsAttr = kartModel:GetAttribute("Coins")
	if typeof(coinsAttr) == "number" then state.coins = coinsAttr end

	-- Mirror boost-magnitude fallback so KartFX has something to draw on the
	-- first boost frame.
	if snapshotBoostMagnitudeFallback > 0 then
		state.boostMagnitude = math.max(state.boostMagnitude, 0)
	end

	-- ===== Fixed-step predictor =====
	-- Sim runs at 60 Hz on Heartbeat. PivotTo lives in the RenderStep bind
	-- below and interpolates between the last two physics states based on
	-- the accumulator fraction — the textbook "fix your timestep" pattern.
	-- Visual stays smooth even when Heartbeat dt jitters between 14–18 ms.
	local prevPos = state.position
	local prevYaw = state.yaw

	-- Stuck diagnostic. Counts consecutive sim ticks where the player gave a
	-- non-neutral input but state.position barely moved. After a threshold,
	-- prints a one-shot diagnostic of what the integrator saw (overlapping
	-- parts + their wall/floor classification + key state fields). Counter
	-- resets the moment the kart actually moves.
	local stuckTicks = 0
	local stuckDiagPrinted = false
	local STUCK_TICKS_BEFORE_DIAG = 30        -- ~0.5 s of attempted motion blocked
	local STUCK_MIN_DELTA = 0.05               -- studs/tick considered "moved"
	local STUCK_INPUT_EPSILON = 0.1

	local function isMeaningfulInput(input: Types.Input?): boolean
		if input == nil then return false end
		return input.throttle or input.brake or math.abs(input.steer) > STUCK_INPUT_EPSILON
	end

	local function printStuckDiagnostic(input: Types.Input)
		local CollectionService = game:GetService("CollectionService")
		warn("[StuckDiag] ===== Kart stuck despite input, dumping state =====")
		print(string.format(
			"[StuckDiag] tick=%d pos=(%.2f, %.2f, %.2f) yaw=%.3f",
			input.tick, state.position.X, state.position.Y, state.position.Z, state.yaw))
		print(string.format(
			"[StuckDiag] state: onGround=%s v=%.2f vY=%.2f velDirAngle=%.3f drift=%s wallHit=%s collided=%s",
			tostring(state.onGround), state.velocity, state.verticalVel or 0,
			state.velDirAngle, tostring(state.drift),
			tostring(state.wallHitFlag), tostring(state.collidedThisTick)))
		print(string.format(
			"[StuckDiag] state: bounceStun=%d surfaceName=%s lastGroundNormal=(%.2f, %.2f, %.2f)",
			state.bounceStunTicksRemaining or 0,
			state.surfaceName or "nil",
			state.lastGroundNormal.X, state.lastGroundNormal.Y, state.lastGroundNormal.Z))
		print(string.format(
			"[StuckDiag] input: thr=%s brk=%s drift=%s steer=%.2f",
			tostring(input.throttle), tostring(input.brake),
			tostring(input.drift), input.steer))

		-- Live ground raycast.
		local groundOrigin = state.position + Vector3.new(0, 4, 0)
		local groundRes = workspace:Raycast(groundOrigin, Vector3.new(0, -50, 0), world.rcParams)
		if groundRes then
			print(string.format(
				"[StuckDiag] ground ray HIT: %s d=%.2f normal=(%.2f, %.2f, %.2f)",
				groundRes.Instance.Name,
				(groundRes.Position - state.position).Magnitude,
				groundRes.Normal.X, groundRes.Normal.Y, groundRes.Normal.Z))
		else
			print("[StuckDiag] ground ray MISS (no floor within 50 studs)")
		end

		-- Forward probe (same direction as integrator's sweep).
		local fwd = MathUtil.forwardFromYaw(state.yaw)
		local fwdOrigin = state.position + Vector3.new(0, 0.5, 0)
		local fwdRes = workspace:Raycast(fwdOrigin, fwd * 8, world.rcParams)
		if fwdRes then
			local isWall = fwdRes.Normal.Y <= 0.7
			print(string.format(
				"[StuckDiag] FWD ray HIT: %s d=%.2f normal=(%.2f, %.2f, %.2f) classified=%s",
				fwdRes.Instance.Name, fwdRes.Distance,
				fwdRes.Normal.X, fwdRes.Normal.Y, fwdRes.Normal.Z,
				if isWall then "WALL" else "floor"))
		else
			print("[StuckDiag] FWD ray clear")
		end

		-- Overlapping parts + isWallPart classification (same logic as server).
		if overlapProbe and overlapProbe.Parent then
			local parts = workspace:GetPartsInPart(overlapProbe, world.overlapParams)
			print(string.format("[StuckDiag] %d part(s) overlapping the probe:", #parts))
			for _, part in parts do
				if part == overlapProbe then continue end
				if CollectionService:HasTag(part, "KartProbe") then continue end
				local toPart = part.Position - state.position
				local classification = "WALL"
				local nY = 0
				if toPart.Magnitude > 0.01 then
					local rcp = RaycastParams.new()
					rcp.FilterType = Enum.RaycastFilterType.Include
					rcp.FilterDescendantsInstances = { part }
					local hit = workspace:Raycast(state.position, toPart * 2, rcp)
					if hit then
						nY = hit.Normal.Y
						if hit.Normal.Y > 0.7 then classification = "floor/slope" end
					else
						classification = "WALL (raycast missed — kart may be inside part)"
					end
				end
				print(string.format(
					"[StuckDiag]   - %s at (%.1f, %.1f, %.1f) sz=(%.1f, %.1f, %.1f) -> %s (nY=%.2f)",
					part.Name,
					part.Position.X, part.Position.Y, part.Position.Z,
					part.Size.X, part.Size.Y, part.Size.Z,
					classification, nY))
			end
		end
		warn("[StuckDiag] ===== end =====")
	end

	local function fixedStep()
		clientTick = clientTick + 1
		local input = InputGather.snapshot()
		input.tick = clientTick
		latestInput = input

		prevPos = state.position
		prevYaw = state.yaw

		Wallcast.setCurrentKart(rootPart, overlapProbe)
		contactProvider.captureContacts(state)
		Tick.run(state, input, world, stats)

		-- Abilities-driven per-tick state mutations (pull, speed floor,
		-- no-collide expiry). Reads Effect_* attributes the server stamps
		-- via Abilities.Util.Effects.
		Effects.apply(state, kartModel, stats)

		-- Stuck tracking: input wanted motion, but state.position didn't move.
		local moved = (state.position - prevPos).Magnitude
		if isMeaningfulInput(input) and moved < STUCK_MIN_DELTA then
			stuckTicks = stuckTicks + 1
			if stuckTicks == STUCK_TICKS_BEFORE_DIAG and not stuckDiagPrinted then
				stuckDiagPrinted = true
				printStuckDiagnostic(input)
			end
		else
			if stuckDiagPrinted and moved > STUCK_MIN_DELTA * 4 then
				print(string.format("[StuckDiag] unstuck after %d ticks", stuckTicks))
				stuckDiagPrinted = false
			end
			stuckTicks = 0
		end

		publishContactAttributes()
		DebugHUD.update(state)
		-- Anchor the render interpolation to this tick (the last of any catch-up
		-- burst), so the pose bind lerps prev→current over the real elapsed time.
		lastTickClock = os.clock()
	end

	-- Expose stuckTicks so the viz can show it.
	local function getStuckTicks() return stuckTicks end

	-- ===== Cosmetics =====
	local getInput = function() return latestInput end
	local wheelHandle = WheelAnimator.attach(kartModel, state, getInput, stats)
	local tiltHandle = ChassisTilt.attach(kartModel, state)
	local fxHandle = KartFX.attach(kartModel, state, getInput)
	-- Boost flames (drift release / panels / NitroBoost) fire off boost state.
	local nitroHandle = NitroFlames.attach(kartModel, state, true)
	-- Mario-style tier-colored drift sparks.
	local driftSparksHandle = DriftSparks.attach(kartModel, state)
	-- Stationary engine-rev audio (state.revActive / Space while stopped).
	local revFxHandle = RevFX.attach(kartModel, state)
	-- Bottom-center speedometer.
	local speedHudHandle = SpeedHUD.attach(state, stats)
	collisionFxHandle = CollisionFX.attach(kartModel)
	local abilityHandle = AbilityClient.attach(state)
	KartCamera.start(kartModel, state, stats)
	viewTrove:Add(function() wheelHandle.detach() end)
	viewTrove:Add(function() tiltHandle.detach() end)
	viewTrove:Add(function() fxHandle.detach() end)
	viewTrove:Add(function() nitroHandle.detach() end)
	viewTrove:Add(function() driftSparksHandle.detach() end)
	viewTrove:Add(function() revFxHandle.detach() end)
	viewTrove:Add(function() speedHudHandle.detach() end)
	viewTrove:Add(function() if collisionFxHandle then collisionFxHandle.detach() end end)
	viewTrove:Add(function() abilityHandle.detach() end)
	viewTrove:Add(function() KartCamera.stop() end)

	local coinRemote = KartRemotes.CoinDelta()
	local unstuckReq = KartRemotes.UnstuckRequest()
	local unstuckResult = KartRemotes.UnstuckResult()
	InputGather.coinDeltaCallback = function(delta)
		coinRemote:FireServer(delta)
	end
	viewTrove:Add(function() InputGather.coinDeltaCallback = nil end)
	InputGather.unstuckCallback = function()
		unstuckReq:FireServer(true)
	end
	viewTrove:Add(function() InputGather.unstuckCallback = nil end)
	local unstuckConn = unstuckResult.OnClientEvent:Connect(function(success, reason, cooldownRemaining)
		showUnstuckResult({
			Success = success,
			Reason = reason,
			CooldownRemaining = cooldownRemaining,
		})
	end)
	viewTrove:Add(function() unstuckConn:Disconnect() end)

	-- ===== Heartbeat: sim only =====
	viewTrove:Connect(RunService.Heartbeat, function(dt)
		accumulator = math.min(accumulator + dt, stats.FixedDt * MAX_SIM_TICKS_PER_HEARTBEAT)
		while accumulator >= stats.FixedDt do
			accumulator = accumulator - stats.FixedDt
			if not kartModel.Parent or not rootPart.Parent then break end
			fixedStep()
		end
	end)

	-- ===== Render: write pose to Body =====
	-- Yaw-only PivotTo. Tilt is applied separately by ChassisTilt
	-- (attached above), which sets Body.PivotOffset = tilt:Inverse() at
	-- render priority Camera-1, AFTER this write. Net Body.CFrame =
	-- yaw_only * tilt, but Model:GetPivot() stays yaw-only so KartCamera
	-- reads clean yaw. Trying to bake tilt into this PivotTo races
	-- ChassisTilt at the same frame — don't.
	--
	-- Render-side suspension ("amortizoare"). The integrator hard-snaps
	-- state.position.Y to the raycast every tick, so over stud-scale steps —
	-- where ground-sticking keeps the kart "grounded" but the sampled ground Y
	-- jumps — the body would teleport vertically. We absorb that here, ASYMMETRY
	-- is the whole trick because a single linear filter can't both track a slope
	-- without lag AND cushion a step:
	--   * Ground RISES (up-bump / climb): follow firmly via SUSP_UP_TAU so the
	--     wheels never sink into the rising ground and slopes get ~no lag. The
	--     tight tau still takes the hard edge off a step over ~3 frames.
	--   * Ground DROPS (cresting a bump, stud-step down, a ledge the integrator
	--     still calls grounded): don't snap down — let the body FALL under
	--     SUSP_GRAVITY, an accelerating droop that reads as shock travel, clamped
	--     so it never sinks past the new ground. renderYVel persists across
	--     frames, so a continuous downslope saturates the velocity and tracks the
	--     ground exactly (no float), while a sudden drop eases in from rest.
	-- When airborne the air branch already integrates real gravity, so we follow
	-- it exactly and zero the suspension so the next landing eases in cleanly.
	local renderY = prevPos.Y
	local renderYVel = 0
	local Y_TAU = 0.015

	-- Welded debug "tilt rod" — a single tall thin Part on the kart's
	-- left side, rigidly attached to Body. Because it's part of the
	-- kart's rigid assembly, whatever tilt the PivotTo applies to Body
	-- the rod inherits visibly. When the chassis is upright the rod
	-- points straight up; when the kart leans on a bank the rod tips
	-- with it. Created lazily on first P-toggle.
	local tiltRods: { Part } = {}
	local function ensureTiltRods()
		if #tiltRods > 0 then return end
		-- Horizontal bar lying along the kart's local forward axis (X).
		-- When the kart is flat the bar is parallel to the ground; when
		-- the kart pitches, the bar visibly tips out of horizontal so
		-- the tilt is easy to read against the world. Offset places it
		-- 1 stud above the chassis on the side. 10 studs long so even
		-- a few degrees of pitch is clearly visible at the ends.
		local sideOffset = Vector3.new(0, 1, -4)
		local p = Instance.new("Part")
		p.Name = "_kartTiltRod"
		p.Anchored = false
		p.CanCollide = false
		p.CanQuery = false
		p.CanTouch = false
		p.Massless = true
		p.Material = Enum.Material.Neon
		p.Color = Color3.fromRGB(255, 230, 60)
		p.Size = Vector3.new(10, 0.3, 0.3)
		p.CFrame = rootPart.CFrame * CFrame.new(sideOffset)
		p.Parent = kartModel
		local w = Instance.new("Weld")
		w.Part0 = rootPart
		w.Part1 = p
		w.C0 = CFrame.new(sideOffset)
		w.Parent = p
		table.insert(tiltRods, p)
		print("[KartDebug] Tilt rod created — horizontal bar along kart forward, tips with chassis pitch.")
	end
	local function destroyTiltRods()
		for _, p in tiltRods do p:Destroy() end
		table.clear(tiltRods)
	end
	local lastDebugOn = false
	viewTrove:Add(destroyTiltRods)
	viewTrove:BindToRenderStep(poseBindName, Enum.RenderPriority.Camera.Value - 2, function(dt)
		if not kartModel.Parent or not rootPart.Parent then return end
		-- Elapsed time since the last sim tick (not the post-Heartbeat leftover),
		-- so the interpolation is smooth and framerate-independent.
		local alpha = math.clamp((os.clock() - lastTickClock) / stats.FixedDt, 0, 1)
		local targetPos = prevPos:Lerp(state.position, alpha)
		local renderYaw = prevYaw + MathUtil.shortestArcDelta(state.yaw, prevYaw) * alpha

		local targetY = targetPos.Y
		if not state.onGround then
			-- Airborne: real physics already smooth. Follow exactly; reset susp.
			local yAlpha = MathUtil.expAlpha(dt, Y_TAU)
			renderY = renderY + (targetY - renderY) * yAlpha
			renderYVel = 0
		else
			renderY, renderYVel = SuspensionPhysics.groundedStep(renderY, renderYVel, targetY, dt)
		end
		local renderPos = Vector3.new(targetPos.X, renderY, targetPos.Z)
		kartModel:PivotTo(CFrame.new(renderPos) * CFrame.fromOrientation(0, renderYaw, 0))

		-- Show/hide the welded debug rods based on the P toggle. They
		-- visually expose Body.PivotOffset (set by ChassisTilt) so the
		-- tilt is easy to verify in-world.
		local debugOn = workspace:GetAttribute("Kart_GroundY") == true
		if debugOn ~= lastDebugOn then
			lastDebugOn = debugOn
			if debugOn then
				ensureTiltRods()
			else
				destroyTiltRods()
			end
		end

		-- Hitbox viz: toggle the _hitboxViz part's transparency based on
		-- workspace.Kart_HitboxViz (H key in InputGather). Local-only
		-- transparency change; per-client toggle.
		local hitboxOn = workspace:GetAttribute("Kart_HitboxViz") == true
		local hitboxViz = kartModel:FindFirstChild("_hitboxViz") :: BasePart?
		if hitboxViz then
			hitboxViz.Transparency = if hitboxOn then 0.4 else 1
		end
	end)

	-- ===== Debug viz =====
	-- Minimal wall debug viz (workspace:SetAttribute("Kart_Viz", true)). Three arrows + status:
	--   ORANGE arrow  yaw — where kart body is facing
	--   YELLOW arrow  velocity — where kart is actually moving
	--   RED arrow     wall force — direction of wall push (only on contact)
	-- Plus a forward sweep ray (red if hits a wall, grey if clear) and
	-- overlap contact spheres at wall touch points.
	local vizBindName = "KartOwnViz_" .. nextHandleId

	-- One-time HUD setup (idempotent).
	KartDebug.setup()

	viewTrove:BindToRenderStep(vizBindName, Enum.RenderPriority.Camera.Value + 10, function()
		if not kartModel.Parent then return end
		-- Either the F3 master viz flag (Kart_Viz) OR the P ground-Y
		-- flag (Kart_GroundY) keeps the viz call alive. Each individual
		-- block inside KartDebug.update gates itself on the right flag,
		-- so this only decides "is anyone interested at all".
		local vizOn = DebugFlags.read("Viz")
		local groundOn = workspace:GetAttribute("Kart_GroundY") == true
		if not vizOn and not groundOn then return end
		KartDebug.update({
			state = state,
			stats = stats,
			input = latestInput,
			kartModel = kartModel,
			overlapProbe = overlapProbe,
			world = world,
			stuckTicks = getStuckTicks(),
		})
	end)

	-- Publish initial pose so peers' RemoteContactProvider sees a valid
	-- position before the first tick fires.
	publishContactAttributes()

	local detached = false
	local function detach()
		if detached then return end
		detached = true
		viewTrove:Clean()
	end

	return { onSnapshot = function(_snap) end, detach = detach }
end

return OwnKartView
