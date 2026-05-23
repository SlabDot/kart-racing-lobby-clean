--!strict
--@title: KartUnstuck
--[[
	"My kart is stuck against a wall / flipped over" recovery flow.

	Three stages:
	  1. Continuously updateCandidate() each tick. Track the timestamp at
	     which the kart became eligible (flipped OR trying-to-move but
	     blocked and slow). Reset when conditions relax.
	  2. canRespawn() returns true when the candidate has held long enough
	     (or the kart is flipped right now).
	  3. findSafePosition() raycasts down from above and tries lifts upward
	     until Wallcast.overlap finds no penetration. Returns the safe pose
	     or a failure reason. resetKartAt() snaps the kart there.

	sendResult() centralises the Zap reply payload shape used by the
	client-side "Kart unstuck / Unstuck failed" notification.
]]

local ZapServer = require(game.ServerScriptService.ZapServer)

local KartUnstuck = {}

-- Tuning. All unstuck-specific, only this module needs them.
KartUnstuck.STEER_EPSILON = 0.1
KartUnstuck.LOW_SPEED = 2
KartUnstuck.UPRIGHT_MIN_Y = 0.25
KartUnstuck.STUCK_SECONDS = 0.75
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

function KartUnstuck.inputIsTryingToMove(input: any): boolean
	if input == nil then return false end
	return input.throttle or input.brake or math.abs(input.steer) > KartUnstuck.STEER_EPSILON
end

function KartUnstuck.updateCandidate(inst: KartLike, now: number)
	local flipped = inst.rootPart.CFrame.UpVector.Y < KartUnstuck.UPRIGHT_MIN_Y
	local lowSpeed = math.abs(inst.state.velocity) <= KartUnstuck.LOW_SPEED
	local trying = KartUnstuck.inputIsTryingToMove(inst.lastInput)
	local blockedByWall = inst.state.wallHitFlag or inst.state.collidedThisTick
	if flipped or (trying and lowSpeed and blockedByWall) then
		inst.unstuckCandidateSince = inst.unstuckCandidateSince or now
	else
		inst.unstuckCandidateSince = nil
	end
end

function KartUnstuck.canRespawn(inst: KartLike, now: number): boolean
	if inst.rootPart.CFrame.UpVector.Y < KartUnstuck.UPRIGHT_MIN_Y then return true end
	local since = inst.unstuckCandidateSince
	return since ~= nil and now - since >= KartUnstuck.STUCK_SECONDS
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
	state.lastBoostSurface = nil
	state.wallHitFlag = false
	state.pendingImpulse = Vector3.zero
	state.pendingSeparation = Vector3.zero
	state.collidedThisTick = false
	state.verticalVel = 0
	state.airHorizontalVel = nil
	state.justLeftGround = false
	state.lastGroundNormal = groundNormal or Vector3.yAxis
	state.groundYBias = 0
	state.bounceStunTicksRemaining = 0
	state.sustainTimer = 0
	state.sustainBonus = 0
	inst.unstuckCandidateSince = nil
	inst.kartModel:PivotTo(CFrame.new(state.position) * CFrame.fromOrientation(0, state.yaw, 0))
	inst.kartModel:SetAttribute("SnapPosition", state.position)
	if inst.octreeNode then
		inst.octreeNode:SetPosition(collisionQueryPosition(state.position))
	end
	state.surfaceName = if groundInstance then groundInstance.Name else nil
end

function KartUnstuck.sendResult(player: Player, success: boolean, reason: string, cooldownRemaining: number?)
	ZapServer.KartUnstuckResult.Fire(player, {
		Success = success,
		Reason = reason,
		CooldownRemaining = math.max(0, cooldownRemaining or 0),
	})
end

return KartUnstuck
