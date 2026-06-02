--!strict
--@title: KartController
--@author: wharkk
--@date: 05/09/26
--[[@description:
	Driver-side kart runtime. Discovers the kart via the local
	Humanoid's SeatPart property: when the player sits in a Seat
	parented under workspace.Karts, attaches; on stand-up or
	character death, detaches.

	Owns physics at fixed 60 Hz: runs Tick.run on the live state
	each fixedStep, writes the model's pivot from state.position /
	state.yaw, and zeros AssemblyLinearVelocity / AngularVelocity
	each tick to absorb any residual engine motion (Body is
	Anchored=false + Massless=true + CanCollide=false, so the
	per-tick pivot write is the only authoritative mover). The
	driver's NetworkOwner of Body means these writes auto-replicate
	to the server and out to all other clients.

	Pivot via kartModel:PivotTo (not direct Body.CFrame write) so
	ChassisTilt's per-render PivotOffset survives. PivotTo computes
	Body.CFrame = newPivot * PivotOffset:Inverse(), preserving the
	tilt baked into PivotOffset.

	Body attribute writes per tick: Speed, Steer, DriftActive,
	Grounded, SlipAngle, VerticalVel. Used by KartService's FallZone
	sampling (Grounded), HUD, and any future remote-kart
	visualizer. Replicate via standard attribute replication.

	Coins: server-authoritative. Body's "Coins" attribute is owned
	by KartService; this controller mirrors it into state.coins
	each tick so Tick.run sees the right value for top-speed bonus.

	Sub-modules: WheelAnimator, KartCamera, ChassisTilt, KartFX
	are singletons that fully re-bind on .start(model, state, ...)
	and clear on .stop(). attachToKart calls .start() with the new
	(model, state); detachFromKart calls .stop().

	Replicated-truth model: kartModel:PivotTo each fixedStep is the
	60 Hz replicated pose. There is no separate render-interp layer
	in this design (dropped per Phase 2A choice C: 60 Hz is smooth
	enough; sub-tick interp would re-replicate Body.CFrame and
	defeat the rate). If sub-tick smoothness becomes an issue
	post-ship, add a local-only visual layer separate from
	replicated Body, do NOT re-introduce render-rate Body writes.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local Tick = require(Kart:WaitForChild("Tick"))
local KartStats = require(Kart:WaitForChild("KartStats"))
local Types = require(Kart:WaitForChild("Types"))
local Network = require(Shared:WaitForChild("Network"))
local StatsOverrides = require(Kart:WaitForChild("StatsOverrides"))

local InputGather = require(script:WaitForChild("InputGather"))
local DebugHUD = require(script:WaitForChild("DebugHUD"))
local WheelAnimator = require(script:WaitForChild("WheelAnimator"))
local KartCamera = require(script:WaitForChild("KartCamera"))
local ChassisTilt = require(script:WaitForChild("ChassisTilt"))
local KartFX = require(script:WaitForChild("KartFX"))

local MAX_ACCUMULATOR = 0.25

local KartController = {}

local kartModel: Model? = nil
local rootPart: BasePart? = nil
local state: Types.KartState? = nil
local world: Types.World? = nil
local stats: KartStats.Stats? = nil
local clientTick = 0
local accumulator = 0
local latestInput: Types.Input? = nil
local subModulesActive = false
-- Set to true while RoundService has the kart locked (loading / countdown).
-- Transitions only via the KartDriveEnable remote; survives across attach/detach.
local driveLocked = false
-- StarterGui.KartHUD speed readout. Resolved once at Init; nil-tolerant.
local hudSpeedLabel: TextLabel? = nil

local function buildIgnoreList(): { Instance }
	local ignore: { Instance } = {}
	if kartModel then table.insert(ignore, kartModel) end
	local localPlayer = Players.LocalPlayer
	if localPlayer and localPlayer.Character then
		table.insert(ignore, localPlayer.Character)
	end
	return ignore
end

local function makeRaycastParams(): RaycastParams
	local rcp = RaycastParams.new()
	rcp.FilterType = Enum.RaycastFilterType.Exclude
	rcp.FilterDescendantsInstances = buildIgnoreList()
	rcp.IgnoreWater = false
	return rcp
end

local function makeOverlapParams(): OverlapParams
	local olp = OverlapParams.new()
	olp.FilterType = Enum.RaycastFilterType.Exclude
	olp.FilterDescendantsInstances = buildIgnoreList()
	return olp
end

local detachFromKart: () -> ()
local attachToKart: (Model) -> ()

function attachToKart(model: Model)
	if kartModel == model then return end
	if kartModel then detachFromKart() end

	local body = model:WaitForChild("Body", 5)
	if not body or not body:IsA("BasePart") then
		warn("[KartController] attachToKart: Body missing")
		return
	end
	if not model.PrimaryPart then
		model.PrimaryPart = body :: BasePart
	end

	kartModel = model
	rootPart = body :: BasePart

	local rp = rootPart :: BasePart
	local initialCoins = rp:GetAttribute("Coins")
	state = Tick.initialState(rp.CFrame, if typeof(initialCoins) == "number" then initialCoins else 0)
	world = {
		rcParams = makeRaycastParams(),
		overlapParams = makeOverlapParams(),
	}
	stats = StatsOverrides.withSizeOverrides(StatsOverrides.parse(model), model)

	clientTick = 0
	accumulator = 0
	latestInput = nil

	local s = state :: Types.KartState
	WheelAnimator.start(model, s, function() return latestInput end)
	KartCamera.start(model, s)
	ChassisTilt.start(model, s)
	KartFX.start(model, s, function() return latestInput end)
	subModulesActive = true
end

function detachFromKart()
	if subModulesActive then
		WheelAnimator.stop()
		KartCamera.stop()
		ChassisTilt.stop()
		KartFX.stop()
		subModulesActive = false
	end

	kartModel = nil
	rootPart = nil
	state = nil
	world = nil
	stats = nil

	clientTick = 0
	accumulator = 0
	latestInput = nil
end

local function fixedStep()
	local s = state
	local w = world
	local sts = stats
	local m = kartModel
	local rp = rootPart
	if not s or not w or not sts or not m or not rp then return end
	-- RoundService lock: skip simulation, leave the kart at rest.
	if driveLocked then return end

	-- Mirror server-authoritative Coins attribute into state for top-speed bonus.
	local coinsAttr = rp:GetAttribute("Coins")
	if typeof(coinsAttr) == "number" then
		s.coins = coinsAttr
	end

	clientTick = clientTick + 1
	local input = InputGather.snapshot()
	input.tick = clientTick
	latestInput = input

	Tick.run(s, input, w, sts)

	-- Replicated-truth pivot. PivotTo respects PivotOffset (tilt set by
	-- ChassisTilt each render frame), so Body.CFrame ends up as
	-- newPivot * tilt and other clients see the tilt for free.
	m:PivotTo(CFrame.new(s.position) * CFrame.fromOrientation(0, s.yaw, 0))

	-- Suppress engine drift between owner-client writes. Should be a
	-- no-op given the Body invariants but cheap defense-in-depth.
	rp.AssemblyLinearVelocity = Vector3.zero
	rp.AssemblyAngularVelocity = Vector3.zero

	-- Visual / FallZone-sampling attributes. SlipAngle uses raw yaw - velDirAngle;
	-- consumers can wrap to [-pi, pi] if needed.
	rp:SetAttribute("Speed", s.velocity)
	rp:SetAttribute("Steer", input.steer)
	rp:SetAttribute("DriftActive", s.drift)
	rp:SetAttribute("Grounded", s.onGround)
	rp:SetAttribute("SlipAngle", s.yaw - s.velDirAngle)
	rp:SetAttribute("VerticalVel", s.verticalVel)

	DebugHUD.update(s)

	if hudSpeedLabel then
		hudSpeedLabel.Text = string.format("%.0f", s.velocity)
	end
end

function KartController:Init()
	InputGather.startListening()
	InputGather.coinDeltaCallback = function(delta)
		Network:FireServer("KartCoinDelta", delta)
	end
	DebugHUD.create()
	Network.OnClientEvent("KartDriveEnable"):Connect(function(enabled)
		driveLocked = not enabled
	end)

	-- Resolve KartHUD speed readout once. Nil-tolerant in case the ScreenGui is missing.
	task.spawn(function()
		local localPlayer = Players.LocalPlayer
		if not localPlayer then return end
		local playerGui = localPlayer:WaitForChild("PlayerGui", 10)
		if not playerGui then return end
		local hud = playerGui:WaitForChild("KartHUD", 10)
		if not hud then return end
		local frame = hud:WaitForChild("Frame", 5)
		if not frame then return end
		local label = frame:WaitForChild("Speed", 5)
		if label and label:IsA("TextLabel") then
			hudSpeedLabel = label
		end
	end)
end

function KartController:Start()
	local localPlayer = Players.LocalPlayer
	if not localPlayer then return end

	local seatConn: RBXScriptConnection? = nil

	local function bindHumanoid(humanoid: Humanoid)
		if seatConn then
			seatConn:Disconnect()
			seatConn = nil
		end

		local function refresh()
			local seat = humanoid.SeatPart
			if seat and seat:IsA("Seat") then
				local model = seat.Parent
				if model and model:IsA("Model")
					and model.Parent
					and model.Parent.Name == "Karts"
				then
					attachToKart(model :: Model)
					return
				end
			end
			if kartModel then detachFromKart() end
		end

		seatConn = humanoid:GetPropertyChangedSignal("SeatPart"):Connect(refresh)
		refresh()
	end

	local function onChar(char: Model)
		-- Rebuild ignore-list params on respawn so casts don't filter the dead body.
		if world then
			world.rcParams = makeRaycastParams()
			world.overlapParams = makeOverlapParams()
		end

		local humanoid = char:FindFirstChildOfClass("Humanoid")
		if not humanoid then
			humanoid = char:WaitForChild("Humanoid", 5) :: Humanoid?
		end
		if humanoid and humanoid:IsA("Humanoid") then
			bindHumanoid(humanoid)
		end
	end

	if localPlayer.Character then
		task.defer(onChar, localPlayer.Character)
	end
	localPlayer.CharacterAdded:Connect(onChar)

	RunService.Heartbeat:Connect(function(dt)
		if not kartModel or not (kartModel :: Model).Parent then return end
		accumulator = accumulator + dt
		if accumulator > MAX_ACCUMULATOR then accumulator = MAX_ACCUMULATOR end
		while accumulator >= KartStats.FixedDt do
			accumulator = accumulator - KartStats.FixedDt
			fixedStep()
		end
	end)
end

return KartController
