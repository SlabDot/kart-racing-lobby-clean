--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: KartUnstuck
--[[
	"My kart is stuck against a wall / flipped over" recovery flow.

	findSafePosition() raycasts down from above and tries lifts upward
	until Wallcast.overlap finds no penetration. Returns the safe pose
	or a failure reason. resetKartAt() snaps the kart there.

	sendResult() centralises the Zap reply payload shape used by the
	client-side "Kart unstuck / Unstuck failed" notification.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local KartUnstuck = {}

-- Resolves the KartUnstuckResult vanilla RemoteEvent that Inbound.luau
-- creates at server load. Called lazily so we don't fight load order.
local function getResultRemote(): RemoteEvent?
	local folder = ReplicatedStorage:FindFirstChild("Events")
	if not folder then return nil end
	local r = folder:FindFirstChild("KartUnstuckResult")
	return if r and r:IsA("RemoteEvent") then r else nil
end

-- Tuning. All unstuck-specific, only this module needs them.
KartUnstuck.LIFT = 4
KartUnstuck.MAX_LIFT = 10
KartUnstuck.LIFT_STEP = 2
KartUnstuck.RAY_UP = 80
KartUnstuck.RAY_DOWN = 220

-- Minimal kart shape this module needs. Loose typing so KartService's
-- richer KartInstance type assigns cleanly.
export type KartLike = {
	rootPart: BasePart,
	overlapProbe: BasePart,
	state: any,
	stats: any,
	world: any,
	kartModel: Model,
	octreeNode: any?,
	unstuckCandidateSince: number?,
	lastInput: any,
}

local function collisionQueryPosition(position: Vector3): Vector3
	return Vector3.new(position.X, 0, position.Z)
end

-- Wallcast is passed in (instead of require'd) because the module is host-
-- agnostic and Wallcast carries global state that the host already manages.
function KartUnstuck.findSafePosition(inst: KartLike, Wallcast: any): (Vector3?, Vector3?, Instance?, string?)
	local origin = inst.state.position + Vector3.new(0, KartUnstuck.RAY_UP, 0)
	local direction = Vector3.new(0, -(KartUnstuck.RAY_UP + KartUnstuck.RAY_DOWN), 0)
	local result = workspace:Raycast(origin, direction, inst.world.rcParams)
	if not result then return nil, nil, nil, "NoGround" end

	Wallcast.setCurrentKart(inst.rootPart, inst.overlapProbe)
	local oldPivot = inst.kartModel:GetPivot()
	local groundY = result.Position.Y
	for lift = KartUnstuck.LIFT, KartUnstuck.MAX_LIFT, KartUnstuck.LIFT_STEP do
		local position = Vector3.new(inst.state.position.X, groundY + inst.stats.RestingYOffset + lift, inst.state.position.Z)
		local overlaps = Wallcast.overlap(position, inst.state.yaw, inst.stats, inst.world.overlapParams, result.Instance)
		if #overlaps == 0 then
			return position, result.Normal, result.Instance, nil
		end
	end
	inst.kartModel:PivotTo(oldPivot)
	return nil, nil, nil, "UnsafePosition"
end

function KartUnstuck.resetKartAt(inst: KartLike, position: Vector3, groundNormal: Vector3?, groundInstance: Instance?)
	local state = inst.state
	state.position = position
	state.velDirAngle = state.yaw
	state.velocity = 0
	state.onGround = false
	state.drift = false
	state.driftDir = 0
	state.driftCharge = 0
	state.driftTier = 0
	state.prevDriftInput = false
	state.lastBoostSurface = nil
	state.wallHitFlag = false
	state.pendingImpulse = Vector3.zero
	state.pendingSeparation = Vector3.zero
	state.collidedThisTick = false
	state.verticalVel = 0
	state.airHorizontalVel = nil
	state.justLeftGround = false
	state.lastGroundNormal = groundNormal or Vector3.yAxis
	state.bounceStunTicksRemaining = 0
	state.sustainTimer = 0
	state.sustainBonus = 0
	state.wallRideActive = false
	state.wallRideNormal = nil
	state.wallRideGrace = 0
	inst.unstuckCandidateSince = nil
	inst.kartModel:PivotTo(CFrame.new(state.position) * CFrame.fromOrientation(0, state.yaw, 0))
	inst.kartModel:SetAttribute("SnapPosition", state.position)
	if inst.octreeNode then
		inst.octreeNode:SetPosition(collisionQueryPosition(state.position))
	end
	state.surfaceName = if groundInstance then groundInstance.Name else nil
end

function KartUnstuck.sendResult(player: Player, success: boolean, reason: string, cooldownRemaining: number?)
	local remote = getResultRemote()
	if not remote then return end
	remote:FireClient(player, success, reason, math.max(0, cooldownRemaining or 0))
end

return KartUnstuck
