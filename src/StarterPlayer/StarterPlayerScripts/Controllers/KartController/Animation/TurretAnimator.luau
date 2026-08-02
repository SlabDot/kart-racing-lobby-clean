--!strict
--@title: TurretAnimator
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 02/08/26
--[[@description:
	Cosmetic turret motion for a gun kart (Kart7_Tank), run locally alongside the wheels.
	Writes Motor6D.Transform on Motor6D_Turret, Motor6D_Gun and Motor6D_TurretHatch.

	The DRIVER aims with the camera; everyone else poses the turret from the aim relayed with each
	shot (TankCannonService), because a camera direction exists only on its own client. Without that
	relay each viewer would swing the turret somewhere different and watch the shell leave at an
	angle to the barrel.

	Yaw is clamped to a narrow arc rather than tracking through a full circle: the tank's driver seat
	sits inside the turret's own bounding box, so a turret that spins past the hull drags the perch.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local KartConfigs = require(Kart:WaitForChild("Config"):WaitForChild("KartConfigs"))
local ModuleUtils = require(Shared:WaitForChild("Utilities"):WaitForChild("ModuleUtils"))
local Targeting = require(Shared:WaitForChild("Abilities"):WaitForChild("Util"):WaitForChild("Targeting"))
local TankCannonConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("TankCannonConfig"))

local TurretAnimator = {}

local TURRET_JOINT = "Motor6D_Turret"
local GUN_JOINT = "Motor6D_Gun"
local HATCH_JOINT = "Motor6D_TurretHatch"

local YAW_LIMIT = math.rad(TankCannonConfig.YawLimitDeg)
-- Spring, not an exponential ease: the turret overshoots its mark a touch and settles back, which is
-- what sells the mass. An ease just glides to a stop and reads weightless.
local YAW_FREQ = 2.1
local YAW_ZETA = 0.55
-- With nobody in range the turret trails the direction of travel, which reads as bracing into a
-- corner. Only a share of the slip, or it swings to full lock on every drift.
local IDLE_SLIP_SHARE = 0.55
-- On the ground the turret yaws and NOTHING else: no aim elevation, no recoil tilt. A gun this long
-- reads wrong the moment it points off the horizontal, so the vertical channel is deliberately
-- absent rather than set to a small number, and recoil is a slide along the barrel's own axis.
--
-- The ONE exception is a jump: the hull stays dead level (Jump's Kart7_Tank variant does no trick at
-- all) and the gun cocks up instead, which is what gives an airborne tank something to read.
local AIR_ELEVATION = math.rad(30)
local AIR_UP_TAU = 0.16 -- snaps up off the launch
local AIR_DOWN_TAU = 0.28 -- settles back a little slower than it rose

local SCAN_INTERVAL = 0.2
-- Must match TankCannonConfig.Shell.FireRangeStuds: both pick the NEAREST enemy inside their range,
-- so a wider scan here would have the turret tracking someone the cannon can't reach.
local SCAN_RANGE = 190
local SCAN_LOD_DIST = 400
-- Soft snap: an enemy this close to where you are already pointing pulls the aim onto them by
-- SNAP_STRENGTH. Aim assist, not auto-aim -- point somewhere else and it lets go immediately.
local SNAP_CONE = math.rad(10)
local SNAP_STRENGTH = 0.65

-- How long a relayed aim keeps posing a remote turret before it eases back to trailing the kart.
local REMOTE_AIM_HOLD = 1.5

local RECOIL_FREQ = 4.2
local RECOIL_ZETA = 0.32
local RECOIL_SLIDE = 1.9
local RECOIL_SLIDE_MAX = 2.4
-- The hatch POPS rather than tilts -- a share of the barrel's travel, lifted straight up and a beat
-- behind, so the plate rattles in its ring instead of pivoting.
local HATCH_SHARE = 0.22
local HATCH_TAU = 0.06

local nextBindId = 0

export type Handle = {
	detach: () -> (),
}

type Live = {
	slide: number,
	slideVel: number,
	aimYaw: number, -- current visual yaw, what a shot fires along
	remoteAim: number?,
	remoteAimAt: number,
}

-- Live handles by model so the cannon controller can kick / pose a turret it only holds the kart
-- for, exactly like ChassisTilt.jolt. Entries are removed on detach.
local liveByModel: { [Model]: Live } = {}

-- amount is 0..1.
function TurretAnimator.recoil(kartModel: Model, amount: number)
	local r = liveByModel[kartModel]
	if not r or amount ~= amount or amount <= 0 then return end
	amount = math.min(amount, 1)
	r.slideVel += RECOIL_SLIDE * amount * RECOIL_FREQ
end

-- Where this turret is pointing right now, as a yaw offset from the kart's own heading. The driver
-- sends this with a shot so every other client can pose the same barrel.
function TurretAnimator.aimYaw(kartModel: Model): number?
	local r = liveByModel[kartModel]
	return if r then r.aimYaw else nil
end

-- Pose a turret from a relayed aim (remote viewers). Already clamped server-side; clamped again here
-- because this module is what actually writes the joint.
function TurretAnimator.setAim(kartModel: Model, yaw: number)
	local r = liveByModel[kartModel]
	if not r or type(yaw) ~= "number" or yaw ~= yaw then return end
	r.remoteAim = math.clamp(yaw, -YAW_LIMIT, YAW_LIMIT)
	r.remoteAimAt = os.clock()
end

function TurretAnimator.hasTurret(body: Instance): boolean
	local j = body:FindFirstChild(TURRET_JOINT)
	return j ~= nil and j:IsA("Motor6D")
end

function TurretAnimator.attach(
	kartModel: Model,
	state: Types.KartState,
	_getInput: () -> Types.Input?,
	_stats: KartConfigs.Stats
): Handle
	local noop: Handle = { detach = function() end }

	local body = kartModel:FindFirstChild("Body") :: BasePart?
	local turret = if body then body:FindFirstChild(TURRET_JOINT) :: Motor6D? else nil
	if not body or not turret then
		return noop
	end
	-- Both optional: without Motor6D_Gun the turret still yaws, it just has nothing to recoil.
	local gun = turret.Part1 and turret.Part1:FindFirstChild(GUN_JOINT) :: Motor6D?
	local hatch = body:FindFirstChild(HATCH_JOINT) :: Motor6D?

	local attachScale = kartModel:GetScale()
	local live: Live = { slide = 0, slideVel = 0, aimYaw = 0, remoteAim = nil, remoteAimAt = 0 }
	liveByModel[kartModel] = live

	local yaw, yawVel = 0, 0
	local airPitch = 0
	local hatchLift = 0
	local target = 0
	local lastScanAt = 0
	local scanLodOn = true

	local localPlayer = Players.LocalPlayer
	-- Re-read per scan, not cached: a kart is reparented/re-owned across a match teardown.
	local function isOwnKart(): boolean
		return localPlayer ~= nil and kartModel:GetAttribute("OwnerUserId") == localPlayer.UserId
	end

	local alive = true
	local parented = kartModel.Parent ~= nil
	nextBindId += 1
	local bindName = "KartTurretStep_" .. nextBindId
	local trove = ModuleUtils.Trove.new()
	trove:Connect(kartModel.AncestryChanged, function()
		parented = kartModel.Parent ~= nil
	end)

	-- Camera.Value, matching WheelAnimator: posed against the same final body pose it renders with,
	-- after ChassisTilt has written the hull.
	trove:BindToRenderStep(bindName, Enum.RenderPriority.Camera.Value, function(dt)
		if not alive or not parented then return end

		local now = os.clock()
		local own = isOwnKart()

		if own then
			-- Driver: aim is wherever the camera is looking, flattened onto the kart's yaw plane.
			local cam = Workspace.CurrentCamera
			if cam then
				local look = cam.CFrame.LookVector
				local flat = Vector3.new(look.X, 0, look.Z)
				if flat.Magnitude > 1e-3 then
					target = math.clamp(
						MathUtil.shortestArcDelta(math.atan2(flat.Z, -flat.X), state.yaw),
						-YAW_LIMIT,
						YAW_LIMIT
					)
				end
			end
		elseif live.remoteAim and now - live.remoteAimAt <= REMOTE_AIM_HOLD then
			-- Remote viewer, recently fired: hold the aim the shooter actually used.
			target = live.remoteAim
		else
			target = math.clamp(
				MathUtil.shortestArcDelta(state.velDirAngle, state.yaw) * IDLE_SLIP_SHARE,
				-YAW_LIMIT,
				YAW_LIMIT
			)
		end

		-- Soft snap (driver only): nudge onto an enemy already near the crosshair. Throttled with the
		-- distance LOD so a far tank costs nothing.
		if own and now - lastScanAt >= SCAN_INTERVAL then
			lastScanAt = now
			scanLodOn = (state.position - (Workspace.CurrentCamera and Workspace.CurrentCamera.CFrame.Position or state.position)).Magnitude <= SCAN_LOD_DIST
			if scanLodOn then
				local found = Targeting.find(kartModel, { maxStuds = SCAN_RANGE, allyFilter = "enemy" })
				local tk = found and found.kart
				local tb = if tk then tk:FindFirstChild("Body") :: BasePart? else nil
				if tb then
					local to = tb.Position - body.CFrame.Position
					local flat = Vector3.new(to.X, 0, to.Z)
					if flat.Magnitude > 1e-3 then
						local bearing = math.clamp(
							MathUtil.shortestArcDelta(math.atan2(flat.Z, -flat.X), state.yaw),
							-YAW_LIMIT,
							YAW_LIMIT
						)
						if math.abs(bearing - target) <= SNAP_CONE then
							target += (bearing - target) * SNAP_STRENGTH
						end
					end
				end
			end
		end

		-- Yaw spring (semi-implicit Euler, velocity first) so it overshoots and settles.
		local w = YAW_FREQ * 2 * math.pi
		yawVel -= ((yaw - target) * w * w + yawVel * 2 * YAW_ZETA * w) * dt
		yaw = math.clamp(yaw + yawVel * dt, -YAW_LIMIT, YAW_LIMIT)
		live.aimYaw = yaw

		if math.abs(live.slide) > 1e-4 or math.abs(live.slideVel) > 1e-3 then
			local rw = RECOIL_FREQ * 2 * math.pi
			live.slideVel -= (live.slide * rw * rw + live.slideVel * 2 * RECOIL_ZETA * rw) * dt
			live.slide = math.clamp(live.slide + live.slideVel * dt, -RECOIL_SLIDE_MAX, RECOIL_SLIDE_MAX)
		end

		-- Airborne: cock the gun up. Elevation is NEGATIVE about local Z -- rotating forward (-1,0,0)
		-- by +Z drops the muzzle, so raising it takes the minus sign.
		local wantAir = if state.onGround == false then AIR_ELEVATION else 0
		airPitch += (wantAir - airPitch)
			* MathUtil.expAlpha(dt, if wantAir > airPitch then AIR_UP_TAU else AIR_DOWN_TAU)

		local sScale = kartModel:GetScale() / attachScale
		-- Yaw only on the hull's axis. Body-local forward is -X, so recoil slides the barrel along
		-- +X -- backwards -- and never rotates it.
		turret.Transform = CFrame.Angles(0, yaw, 0)
		if gun then
			gun.Transform = CFrame.new(live.slide * sScale, 0, 0) * CFrame.Angles(0, 0, -airPitch)
		end
		if hatch then
			-- Lags the barrel rather than matching it, so the plate rattles instead of moving as one
			-- rigid piece with the gun.
			hatchLift += (live.slide * HATCH_SHARE - hatchLift) * MathUtil.expAlpha(dt, HATCH_TAU)
			hatch.Transform = CFrame.new(0, math.abs(hatchLift) * sScale, 0)
		end
	end)

	return {
		detach = function()
			if not alive then return end
			alive = false
			liveByModel[kartModel] = nil
			trove:Clean()
		end,
	}
end

return TurretAnimator
