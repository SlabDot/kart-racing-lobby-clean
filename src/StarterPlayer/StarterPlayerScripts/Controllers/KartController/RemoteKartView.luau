--!strict
--@title: RemoteKartView
--[[
	Spectator-side view for someone else's kart.

	Sync model: Body is anchored everywhere. The driver runs Tick locally
	and publishes the post-tick pose as kartModel attributes (SnapPosition,
	SnapYaw, SnapVelocity, SnapTimestamp). Those attributes replicate to us
	via Roblox's built-in attribute channel. Each render frame we lerp our
	local Body.CFrame toward the latest snap pose with a short time
	constant — smooth motion without a snapshot queue.

	HRP sync: the driver character's HRP is anchored on every machine
	(DriverMount). Each frame we set the local HRP CFrame from the seat so
	the rider appears in the kart.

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
local ModuleUtils = require(Utilities:WaitForChild("ModuleUtils"))
local MathUtil = require(Kart:WaitForChild("MathUtil"))

local WheelAnimator = require(script.Parent:WaitForChild("WheelAnimator"))
local ChassisTilt = require(script.Parent:WaitForChild("ChassisTilt"))
local KartFX = require(script.Parent:WaitForChild("KartFX"))

-- Exponential-smoothing time constants. ~30ms feels tight (1 - e^(-1/2) ~=
-- 40% of error per frame at 60fps) so the kart visually tracks the publish
-- rate (~30Hz attrs) without lagging behind. Yaw eases a hair slower so
-- direction stays stable when a kart is bouncing.
local POS_TAU = 0.030
local YAW_TAU = 0.045

-- If the published position jumps further than this, snap directly rather
-- than crawling there for half a second. Catches teleports / respawns.
local TELEPORT_THRESHOLD = 60

local FULL_COSMETICS_DISTANCE = 90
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

	local templateModel = ReplicatedStorage.KartTemplates:FindFirstChild(kartId) :: Model?
	local stats = KartConfigs.resolveForModel(kartId, templateModel or kartModel)
	local state = Tick.initialState(rootPart.CFrame, 0)
	local viewTrove = ModuleUtils.Trove.new()
	local cosmeticTrove: any? = nil
	local cosmeticsEnabled = false

	local synthInput: Types.Input = {
		tick = 0, steer = 0, throttle = false, brake = false, drift = false,
	}
	local getInput = function() return synthInput end

	local seatPart = kartModel:FindFirstChildOfClass("Seat") :: Seat?
	local ownerUserId = kartModel:GetAttribute("OwnerUserId")
	local function resolveDriverHRP(): BasePart?
		if typeof(ownerUserId) ~= "number" then return nil end
		local driver = Players:GetPlayerByUserId(ownerUserId)
		if not driver or driver == Players.LocalPlayer then return nil end
		local character = driver.Character
		if not character then return nil end
		local hrp = character:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then return hrp end
		return nil
	end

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
		local tiltHandle = ChassisTilt.attach(kartModel, state)
		local fxHandle = KartFX.attach(kartModel, state, getInput)
		trove:Add(function() tiltHandle.detach() end)
		trove:Add(function() fxHandle.detach() end)
	end

	local function updateCosmeticLOD()
		local focus = getLocalFocusPosition()
		if not focus or not kartModel.Parent then
			setCosmeticsEnabled(false)
			return
		end
		setCosmeticsEnabled((state.position - focus).Magnitude <= FULL_COSMETICS_DISTANCE)
	end

	-- Wheels always animate (cheap, useful at any distance).
	local wheelHandle = WheelAnimator.attach(kartModel, state, getInput, stats)
	viewTrove:Add(function() wheelHandle.detach() end)

	-- ===== Target pose tracking =====
	-- targetPos / targetYaw are the latest values published by the driver
	-- (read from attributes). renderPos / renderYaw are what we actually
	-- draw — exponentially smoothed toward target each frame.
	local function readTargetPose(): (Vector3, number)
		local snapPosAttr = kartModel:GetAttribute("SnapPosition")
		local snapYawAttr = kartModel:GetAttribute("SnapYaw")
		local pos: Vector3
		local yaw: number
		if typeof(snapPosAttr) == "Vector3" then
			pos = snapPosAttr
		else
			pos = rootPart.Position
		end
		if typeof(snapYawAttr) == "number" then
			yaw = snapYawAttr
		else
			yaw = select(2, rootPart.CFrame:ToOrientation())
		end
		return pos, yaw
	end

	local initialPos, initialYaw = readTargetPose()
	local targetPos = initialPos
	local targetYaw = initialYaw
	local renderPos = initialPos
	local renderYaw = initialYaw

	viewTrove:Connect(kartModel:GetAttributeChangedSignal("SnapPosition"), function()
		local p = kartModel:GetAttribute("SnapPosition")
		if typeof(p) == "Vector3" then targetPos = p end
	end)
	viewTrove:Connect(kartModel:GetAttributeChangedSignal("SnapYaw"), function()
		local y = kartModel:GetAttribute("SnapYaw")
		if typeof(y) == "number" then targetYaw = y end
	end)

	-- ===== Cosmetic state pull =====
	local lastYaw: number = initialYaw
	local lastYawAt = os.clock()

	local function pullCosmeticState(now: number, posForCosmetics: Vector3, yawForCosmetics: number)
		state.position = posForCosmetics
		state.yaw = yawForCosmetics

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

		-- Steer estimate from yaw rate (no extra attribute traffic needed).
		local dt = math.max(now - lastYawAt, 1 / 240)
		local yawDelta = MathUtil.shortestArcDelta(yawForCosmetics, lastYaw)
		local yawRate = yawDelta / dt
		synthInput.steer = math.clamp(yawRate / 2.0, -1, 1)
		lastYaw = yawForCosmetics
		lastYawAt = now

		local coinsAttr = kartModel:GetAttribute("Coins")
		if typeof(coinsAttr) == "number" then state.coins = coinsAttr end
	end

	-- ===== Render =====
	viewTrove:BindToRenderStep(syncBindName, Enum.RenderPriority.Camera.Value - 2, function(dt)
		if not kartModel.Parent then return end

		-- Teleport guard: if the driver got snapped (unstuck / respawn) the
		-- target jumps far; chase would crawl for a second. Hard-snap instead.
		if (targetPos - renderPos).Magnitude > TELEPORT_THRESHOLD then
			renderPos = targetPos
			renderYaw = targetYaw
		else
			local alphaPos = 1 - math.exp(-dt / POS_TAU)
			renderPos = renderPos + (targetPos - renderPos) * alphaPos
			local alphaYaw = 1 - math.exp(-dt / YAW_TAU)
			local yawErr = MathUtil.shortestArcDelta(targetYaw, renderYaw)
			renderYaw = renderYaw + yawErr * alphaYaw
		end

		kartModel:PivotTo(CFrame.new(renderPos) * CFrame.fromOrientation(0, renderYaw, 0))

		pullCosmeticState(os.clock(), renderPos, renderYaw)

		if seatPart and seatPart.Parent then
			local hrp = resolveDriverHRP()
			if hrp then
				hrp.CFrame = seatPart.CFrame + Vector3.new(0, 1.5, 0)
			end
		end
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
