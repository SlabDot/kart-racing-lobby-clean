--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: OwnKartView
--[[
	Driver-side view for the local player's network-owned kart. Runs the Tick
	integrator at a fixed 60Hz step, writes Body.CFrame each step (replicated to
	peers by the engine), publishes pose attributes for other clients'
	RemoteContactProvider, and re-bootstraps from Body.CFrame on the server's
	UnstuckTick. No server reconcile, replay buffer, or render chase.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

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
local DriverAnimator = require(script.Parent:WaitForChild("DriverAnimator"))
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
local EngineAudio = require(script.Parent:WaitForChild("EngineAudio"))
local BoostAudio = require(script.Parent:WaitForChild("BoostAudio"))
local KartHUD = require(script.Parent:WaitForChild("KartHUD"))
local CollisionFX = require(script.Parent:WaitForChild("CollisionFX"))
local RemoteContactProvider = require(script.Parent:WaitForChild("RemoteContactProvider"))
local KartDebug = require(script.Parent:WaitForChild("KartDebug"))
local OwnKartViewUnstuck = require(script.Parent:WaitForChild("OwnKartView_Unstuck"))
local DebugFlags = require(Kart:WaitForChild("DebugFlags"))

-- Cap sim ticks per Heartbeat so one long hitch doesn't burn CPU catching up;
-- dropped ticks are skipped (the kart just doesn't move during the hitch).
local MAX_SIM_TICKS_PER_HEARTBEAT = 4

-- UnreliableRemoteEvent for high-frequency driver-to-server pose updates.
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

-- Build marker: proves which version of this file Studio actually loaded.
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

	-- Kart-vs-kart contact provider feeding the integrator's bump resolver.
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
	-- Render interpolation phase is driven by the SIM ACCUMULATOR (canonical
	-- fix-your-timestep), not wall-clock-since-the-last-tick. Ticks fire whenever the
	-- accumulator crosses FixedDt, so their wall-clock spacing is jittered by frame
	-- timing; dividing that uneven spacing by a fixed FixedDt made the interp phase
	-- advance unevenly (a ~40% per-tick velocity ripple = "snappy"). The accumulator
	-- tracks sub-tick phase EXACTLY. `lastHeartbeatClock` stamps when the post-loop
	-- accumulator was sampled so the render bind can add the elapsed sub-frame time —
	-- keeping it zero-added-latency (the reason the old code went wall-clock).
	local lastHeartbeatClock = os.clock()
	local latestInput: Types.Input? = nil
	local clientTick = 0
	-- Monotonic outbound pose sequence; spectators discard out-of-order broadcasts
	-- (KartPoseBroadcast is Unreliable).
	local outSeq = 0

	-- Wall-hit / collision pulse counters: spectators trigger one-frame VFX on the
	-- value CHANGE, so we never have to flip a bool back.
	local wallHitPulse = 0
	local collidedPulse = 0
	-- Forward-declared so publishContactAttributes captures it as an upvalue;
	-- without this it resolves as nil global and indexing .trigger errors.
	local collisionFxHandle: CollisionFX.Handle? = nil
	local function publishContactAttributes()
		-- Local-only attributes for this client's RemoteContactProvider; client-set
		-- attrs don't replicate, so cross-client pose goes via KartPoseUpdate below.
		local cosA = math.cos(state.velDirAngle)
		local sinA = math.sin(state.velDirAngle)
		local velVec = Vector3.new(-cosA * state.velocity, 0, sinA * state.velocity)
		kartModel:SetAttribute("SnapPosition", state.position)
		kartModel:SetAttribute("SnapYaw", state.yaw)
		kartModel:SetAttribute("SnapVelocity", velVec)
		-- Server clock so a spectator computes a correct time-since-snapshot.
		kartModel:SetAttribute("SnapTimestamp", workspace:GetServerTimeNow())
		kartModel:SetAttribute("Drifting", state.drift)
		kartModel:SetAttribute("DriftTier", state.driftTier)
		kartModel:SetAttribute("OnGround", state.onGround)
		kartModel:SetAttribute("BoostActive", state.boostTimer > 0)
		-- Wall-ride state for cosmetics and spectator mirroring; normal is the wall face.
		kartModel:SetAttribute("WallRide", state.wallRideActive)
		kartModel:SetAttribute("WallRideNormal", state.wallRideNormal)
		if state.wallHitFlag then
			wallHitPulse += 1
			kartModel:SetAttribute("WallHitPulse", wallHitPulse)
			-- Wall bonk fires collision FX too (its cooldown prevents stacking).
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
		-- Stream pose to the server. Tilt is per-client cosmetic (ChassisTilt's
		-- PivotOffset), computed locally on each spectator, not sent over the wire.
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
				state.ramUntil ~= nil and workspace:GetServerTimeNow() < (state.ramUntil :: number)
			)
		end
	end

	-- Re-seed predicted state from the live Body on a server teleport (unstuck/
	-- respawn) so the integrator doesn't carry pre-warp velocity through the snap.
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
		-- Re-seed the sim-suspension spring at the warped pose so it doesn't spring.
		state.chassisY = cf.Position.Y
		state.chassisYVel = 0
		state.smoothNormal = Vector3.yAxis
		local y0 = cf.Position.Y
		state.wheelY = { y0, y0, y0, y0 }
		state.wheelHoldTicks = { 0, 0, 0, 0 }
		state.rampSlopeTicks = 0
		-- Reset ramp tracking so a teleport can't fake a launch or rollback.
		state.rampTickCount = 0
		state.lastGroundInstance = nil
		state.wallRideActive = false
		state.wallRideNormal = nil
		state.wallRideGrace = 0
	end

	viewTrove:Connect(kartModel:GetAttributeChangedSignal("UnstuckTick"), rebootstrapFromBody)

	-- Server owns the Coins counter; mirror it into local state for HUD/FX.
	viewTrove:Connect(kartModel:GetAttributeChangedSignal("Coins"), function()
		local n = kartModel:GetAttribute("Coins")
		if typeof(n) == "number" then state.coins = n end
	end)
	local coinsAttr = kartModel:GetAttribute("Coins")
	if typeof(coinsAttr) == "number" then state.coins = coinsAttr end

	-- Server sets CatchupBonus (rubber-band top-speed bonus) by race position; mirror it.
	viewTrove:Connect(kartModel:GetAttributeChangedSignal("CatchupBonus"), function()
		local n = kartModel:GetAttribute("CatchupBonus")
		state.catchupBonus = if typeof(n) == "number" then n else 0
	end)
	local catchupAttr = kartModel:GetAttribute("CatchupBonus")
	state.catchupBonus = if typeof(catchupAttr) == "number" then catchupAttr else 0

	-- Seed boost magnitude so KartFX has a value on the first boost frame.
	if snapshotBoostMagnitudeFallback > 0 then
		state.boostMagnitude = math.max(state.boostMagnitude, 0)
	end

	-- Sim runs at 60Hz on Heartbeat; the RenderStep bind interpolates between the
	-- last two states by the accumulator fraction (fix-your-timestep).
	local prevPos = state.position
	local prevYaw = state.yaw

	-- Stuck diagnostic: after STUCK_TICKS_BEFORE_DIAG ticks of meaningful input with
	-- ~no motion, dump once what the integrator saw. Resets when the kart moves.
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

		-- Abilities-driven per-tick mutations (pull, speed floor, no-collide expiry).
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
	end

	-- Expose stuckTicks so the viz can show it.
	local function getStuckTicks() return stuckTicks end

	-- ===== Cosmetics =====
	local getInput = function() return latestInput end
	local wheelHandle = WheelAnimator.attach(kartModel, state, getInput, stats)
	-- Player (R15 driver) sit/steer/brake animation, run locally; replicates to peers.
	local driverAnimHandle = DriverAnimator.attach(kartModel, state, getInput, kartId)
	local tiltHandle = ChassisTilt.attach(kartModel, state)
	local fxHandle = KartFX.attach(kartModel, state, getInput)
	-- Boost flames (drift release / panels / NitroBoost) fire off boost state.
	local nitroHandle = NitroFlames.attach(kartModel, state, true)
	-- Mario-style tier-colored drift sparks.
	local driftSparksHandle = DriftSparks.attach(kartModel, state)
	-- Stationary engine-rev audio (state.revActive / Space while stopped).
	local revFxHandle = RevFX.attach(kartModel, state)
	-- Moving engine loops (drive / reverse) + drift skid, driven by signed speed.
	local engineAudioHandle = EngineAudio.attach(kartModel, state, stats)
	-- Boost/nitro audio: tiered drift-release kick + sustained boost loop.
	local boostAudioHandle = BoostAudio.attach(kartModel, state, stats)
	-- Speedometer — drives the authored StarterGui.KartHUD.
	local speedHudHandle = KartHUD.attach(state, stats)
	collisionFxHandle = CollisionFX.attach(kartModel)
	local abilityHandle = AbilityClient.attach(state)
	KartCamera.start(kartModel, state, stats)
	viewTrove:Add(function() wheelHandle.detach() end)
	viewTrove:Add(function() driverAnimHandle.detach() end)
	viewTrove:Add(function() tiltHandle.detach() end)
	viewTrove:Add(function() fxHandle.detach() end)
	viewTrove:Add(function() nitroHandle.detach() end)
	viewTrove:Add(function() driftSparksHandle.detach() end)
	viewTrove:Add(function() revFxHandle.detach() end)
	viewTrove:Add(function() engineAudioHandle.detach() end)
	viewTrove:Add(function() boostAudioHandle.detach() end)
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
		OwnKartViewUnstuck.showUnstuckResult({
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
		-- Stamp when this (post-loop) accumulator was sampled, so the render bind can add
		-- the elapsed sub-frame time to it for a zero-latency interpolation phase.
		lastHeartbeatClock = os.clock()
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
		-- Interpolation phase = how far into the current tick interval we are, from the
		-- SIM ACCUMULATOR (exact sub-tick leftover) plus the sub-frame time elapsed since
		-- it was sampled. Even spacing → no per-tick velocity ripple, and zero added
		-- latency. (The old wall-clock-since-last-tick alpha rippled because tick spacing
		-- isn't evenly FixedDt.)
		local alpha = math.clamp((accumulator + (os.clock() - lastHeartbeatClock)) / stats.FixedDt, 0, 1)
		local targetPos = prevPos:Lerp(state.position, alpha)
		local renderYaw = prevYaw + MathUtil.shortestArcDelta(state.yaw, prevYaw) * alpha

		local targetY = targetPos.Y
		if state.simSusp then
			-- Sim-suspension: state.position.Y IS the critically-damped chassisY,
			-- already smooth and authoritative (baked into Body.CFrame, replicates
			-- to spectators). The render layer must NOT re-filter it — just use the
			-- interpolated Y. Retires the asymmetric render-only suspension band-aid.
			renderY = targetY
			renderYVel = 0
		elseif not state.onGround then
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
		-- Either the X master viz flag (Kart_Viz) OR the P ground-Y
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
