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

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Utilities = Shared:WaitForChild("Utilities")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Tick"))
local Wallcast = require(Kart:WaitForChild("Wallcast"))
local KartConfigs = require(Kart:WaitForChild("KartConfigs"))
local Types = require(Kart:WaitForChild("Types"))
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local ZapClient = require(ReplicatedStorage:WaitForChild("ZapClient"))

local InputGather = require(script.Parent:WaitForChild("InputGather"))
local DebugHUD = require(script.Parent:WaitForChild("DebugHUD"))
local WheelAnimator = require(script.Parent:WaitForChild("WheelAnimator"))
local KartCamera = require(script.Parent:WaitForChild("KartCamera"))
local ChassisTilt = require(script.Parent:WaitForChild("ChassisTilt"))
local KartFX = require(script.Parent:WaitForChild("KartFX"))
local RemoteContactProvider = require(script.Parent:WaitForChild("RemoteContactProvider"))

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

	-- ===== Fixed-step predictor / writer =====
	local function fixedStep()
		clientTick = clientTick + 1
		local input = InputGather.snapshot()
		input.tick = clientTick
		latestInput = input

		Wallcast.setCurrentKart(rootPart, overlapProbe)
		contactProvider.captureContacts(state)
		Tick.run(state, input, world, stats)

		-- Write the post-tick pose to the Body locally. Body is anchored,
		-- so this write doesn't replicate — every other client receives the
		-- position via the SnapPosition/SnapYaw attributes published below.
		kartModel:PivotTo(CFrame.new(state.position) * CFrame.fromOrientation(0, state.yaw, 0))

		publishContactAttributes()
		syncCharacterToSeat()
		DebugHUD.update(state)
	end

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

	-- ===== Heartbeat =====
	viewTrove:Connect(RunService.Heartbeat, function(dt)
		accumulator = math.min(accumulator + dt, stats.FixedDt * MAX_SIM_TICKS_PER_HEARTBEAT)
		while accumulator >= stats.FixedDt do
			accumulator = accumulator - stats.FixedDt
			if not kartModel.Parent or not rootPart.Parent then break end
			fixedStep()
		end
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
