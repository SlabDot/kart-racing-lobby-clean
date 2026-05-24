--!strict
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

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")

local KART_PROBE_TAG = "KartProbe"

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Tick"))
local Wallcast = require(Kart:WaitForChild("Wallcast"))
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local ZapClient = require(ReplicatedStorage:WaitForChild("ZapClient"))

local InputGather = require(script.Parent:WaitForChild("InputGather"))
local DebugHUD = require(script.Parent:WaitForChild("DebugHUD"))
local WheelAnimator = require(script.Parent:WaitForChild("WheelAnimator"))
local KartCamera = require(script.Parent:WaitForChild("KartCamera"))
local ChassisTilt = require(script.Parent:WaitForChild("ChassisTilt"))
local KartFX = require(script.Parent:WaitForChild("KartFX"))
local RemoteContactProvider = require(script.Parent:WaitForChild("RemoteContactProvider"))
local Debug = require(script.Parent:WaitForChild("Debug"))
local DebugViz = require(script.Parent:WaitForChild("DebugViz"))
local KartDebug = require(script.Parent:WaitForChild("KartDebug"))

-- Cap on sim ticks per Heartbeat so a single long hitch doesn't burn CPU
-- catching up indefinitely. Anything dropped is silently skipped — the kart
-- just doesn't move during the hitch, which is correct.
local MAX_SIM_TICKS_PER_HEARTBEAT = 4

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
	local latestInput: Types.Input? = nil
	local clientTick = 0

	local function publishContactAttributes()
		local cosA = math.cos(state.velDirAngle)
		local sinA = math.sin(state.velDirAngle)
		local velVec = Vector3.new(-cosA * state.velocity, 0, sinA * state.velocity)
		kartModel:SetAttribute("SnapPosition", state.position)
		kartModel:SetAttribute("SnapYaw", state.yaw)
		kartModel:SetAttribute("SnapVelocity", velVec)
		kartModel:SetAttribute("SnapTimestamp", os.clock())
	end

	local function syncCharacterToSeat()
		if not seatPart or not seatPart.Parent then return end
		local character = Players.LocalPlayer.Character
		if not character then return end
		local hrp = character:FindFirstChild("HumanoidRootPart") :: BasePart?
		if not hrp then return end
		hrp.CFrame = seatPart.CFrame + Vector3.new(0, 1.5, 0)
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
		state.wallHitFlag = false
		state.pendingImpulse = Vector3.zero
		state.pendingSeparation = Vector3.zero
		state.collidedThisTick = false
		state.justLeftGround = false
		state.lastGroundNormal = Vector3.yAxis
		state.groundYBias = 0
		state.bounceStunTicksRemaining = 0
		state.sustainTimer = 0
		state.sustainBonus = 0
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
		local fwd = Vector3.new(-math.cos(state.yaw), 0, math.sin(state.yaw))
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
	local tiltHandle = ChassisTilt.attach(kartModel, state)
	local fxHandle = KartFX.attach(kartModel, state, getInput)
	KartCamera.start(kartModel, state, stats)
	viewTrove:Add(function() wheelHandle.detach() end)
	viewTrove:Add(function() tiltHandle.detach() end)
	viewTrove:Add(function() fxHandle.detach() end)
	viewTrove:Add(function() KartCamera.stop() end)

	InputGather.coinDeltaCallback = function(delta)
		ZapClient.KartCoinDelta.Fire(delta)
	end
	viewTrove:Add(function() InputGather.coinDeltaCallback = nil end)
	InputGather.unstuckCallback = function()
		ZapClient.KartUnstuckRequest.Fire(true)
	end
	viewTrove:Add(function() InputGather.unstuckCallback = nil end)
	viewTrove:Add(ZapClient.KartUnstuckResult.SetCallback(showUnstuckResult))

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
	-- Alpha-lerp between prev and current physics states. alpha rises
	-- through the current sim window as the accumulator fills, then resets
	-- to 0 when fixedStep snapshots prev = state and advances state. Result:
	-- one Body.CFrame write per render frame, smoothly interpolated, frame-
	-- rate independent.
	viewTrove:BindToRenderStep(poseBindName, Enum.RenderPriority.Camera.Value - 2, function()
		if not kartModel.Parent or not rootPart.Parent then return end
		local alpha = math.clamp(accumulator / stats.FixedDt, 0, 1)
		local renderPos = prevPos:Lerp(state.position, alpha)
		local renderYaw = prevYaw + MathUtil.shortestArcDelta(state.yaw, prevYaw) * alpha
		kartModel:PivotTo(CFrame.new(renderPos) * CFrame.fromOrientation(0, renderYaw, 0))
		syncCharacterToSeat()
	end)

	-- ===== Debug viz =====
	-- Minimal wall debug viz (Debug.Viz = true). Three arrows + status:
	--   ORANGE arrow  yaw — where kart body is facing
	--   YELLOW arrow  velocity — where kart is actually moving
	--   RED arrow     wall force — direction of wall push (only on contact)
	-- Plus a forward sweep ray (red if hits a wall, grey if clear) and
	-- overlap contact spheres at wall touch points.
	local vizBindName = "KartOwnViz_" .. nextHandleId

	-- Single RaycastParams reused per frame for the wall probes. Exclude self
	-- + characters (same set the integrator excludes).
	local wallProbeRcp = RaycastParams.new()
	wallProbeRcp.FilterType = Enum.RaycastFilterType.Exclude
	wallProbeRcp.IgnoreWater = true

	local function probeRay(originPos: Vector3, direction: Vector3, length: number, labelPrefix: string)
		wallProbeRcp.FilterDescendantsInstances = { kartModel,
			Players.LocalPlayer and Players.LocalPlayer.Character or nil }
		local dir = direction.Unit * length
		local hit = workspace:Raycast(originPos, dir, wallProbeRcp)
		if not hit then
			DebugViz.drawLine(originPos, originPos + dir,
				Color3.fromRGB(120, 120, 120), 0.06, nil, labelPrefix .. " (clear)")
			return
		end
		local isWallLike = hit.Normal.Y <= 0.7
		local color = if isWallLike then Color3.fromRGB(255, 60, 60) else Color3.fromRGB(60, 255, 100)
		local tag = if isWallLike then "WALL" else "floor"
		local partName = if hit.Instance then hit.Instance.Name else "?"
		DebugViz.drawLine(originPos, hit.Position, color, 0.1, nil,
			string.format("%s %s %s nY=%.2f d=%.1f", labelPrefix, tag, partName, hit.Normal.Y, hit.Distance))
		DebugViz.drawSphere(hit.Position, 0.35, color, 0.2, nil)
		DebugViz.drawArrow(hit.Position, hit.Normal * 2.5, color, nil)
	end

	-- One-time HUD setup (idempotent).
	KartDebug.setup()

	viewTrove:BindToRenderStep(vizBindName, Enum.RenderPriority.Camera.Value + 10, function()
		if not Debug.Viz or not kartModel.Parent then return end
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

	-- onSnapshot is a no-op now (the controller still calls it for any
	-- legacy code paths that haven't been pruned yet).
	return { onSnapshot = function(_snap) end, detach = detach }
end

return OwnKartView
