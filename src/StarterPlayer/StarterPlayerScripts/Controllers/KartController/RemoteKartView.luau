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
	-- Read directly from Body.CFrame each frame. The server applies the
	-- driver's pose updates (via KartPoseUpdate) to the anchored Body, so
	-- Body.CFrame is the authoritative source on every other client.
	-- renderPos / renderYaw are what we actually draw -- exponentially
	-- smoothed toward target.
	local function readTargetPose(): (Vector3, number)
		local cf = rootPart.CFrame
		local _, yaw = cf:ToOrientation()
		return cf.Position, yaw
	end

	local initialPos, initialYaw = readTargetPose()
	local targetPos = initialPos
	local targetYaw = initialYaw
	local renderPos = initialPos
	local renderYaw = initialYaw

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

		-- Effect-sync attributes published by the driver's OwnKartView. KartFX
		-- gates on state.drift / state.onGround / state.boostTimer; pulling
		-- these here lets spectators see the same FX the driver sees.
		state.drift = kartModel:GetAttribute("Drifting") == true
		state.onGround = kartModel:GetAttribute("OnGround") ~= false
		state.boostTimer = if kartModel:GetAttribute("BoostActive") == true then 1 else 0

		-- Steer estimate from yaw rate (no extra attribute traffic needed).
		local dt = math.max(now - lastYawAt, 1 / 240)
		local yawDelta = MathUtil.shortestArcDelta(yawForCosmetics, lastYaw)
		local yawRate = yawDelta / dt
		synthInput.steer = math.clamp(yawRate / 2.0, -1, 1)
		lastYaw = yawForCosmetics
		lastYawAt = now
	end

	-- ===== Render =====
	-- Spectator-side surface tilt: quick downward raycast at the rendered
	-- kart position each frame, smooth the normal, tilt the kart with it.
	-- We don't have state.lastGroundNormal from the driver — adding a
	-- Vector3 normal attribute would inflate the pose stream. A local
	-- 1-ray probe is cheap (~60 ray/s per remote kart) and stays in sync
	-- with whatever the driver is actually seeing.
	local renderNormal = Vector3.yAxis
	local NORMAL_TAU = 0.08
	local PROBE_LEN = 12
	local normalRcParams = RaycastParams.new()
	normalRcParams.FilterType = Enum.RaycastFilterType.Exclude
	normalRcParams.FilterDescendantsInstances = { kartModel }
	viewTrove:BindToRenderStep(syncBindName, Enum.RenderPriority.Camera.Value - 2, function(dt)
		if not kartModel.Parent then return end

		-- Refresh target each frame from Body.CFrame (authoritative; server
		-- writes it when the driver's pose update arrives, and anchored
		-- server writes replicate to all clients).
		targetPos, targetYaw = readTargetPose()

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

		-- Local ground normal probe + exponential smoothing. Off-ground or
		-- missed-ground falls back to +Y so airborne karts return upright.
		local probeOrigin = renderPos + Vector3.new(0, 4, 0)
		local hit = workspace:Raycast(probeOrigin, Vector3.new(0, -PROBE_LEN, 0), normalRcParams)
		local targetN = if hit and hit.Normal.Y > 0.1 then hit.Normal else Vector3.yAxis
		local nAlpha = 1 - math.exp(-dt / NORMAL_TAU)
		renderNormal = (renderNormal + (targetN - renderNormal) * nAlpha)
		if renderNormal.Magnitude < 1e-3 then renderNormal = Vector3.yAxis end
		renderNormal = renderNormal.Unit

		local yawCFrame = CFrame.fromOrientation(0, renderYaw, 0)
		local upDot = math.clamp(renderNormal.Y, -1, 1)
		local tiltCFrame: CFrame
		if upDot > 0.9999 then
			tiltCFrame = CFrame.identity
		else
			local axis = Vector3.yAxis:Cross(renderNormal)
			local axisMag = axis.Magnitude
			if axisMag < 1e-4 then
				tiltCFrame = CFrame.identity
			else
				tiltCFrame = CFrame.fromAxisAngle(axis / axisMag, math.acos(upDot))
			end
		end
		kartModel:PivotTo(CFrame.new(renderPos) * tiltCFrame * yawCFrame)

		pullCosmeticState(os.clock(), renderPos, renderYaw)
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
