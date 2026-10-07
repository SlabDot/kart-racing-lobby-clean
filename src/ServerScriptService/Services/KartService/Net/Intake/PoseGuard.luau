--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: PoseGuard
--@description: Checks that every position a driver reports is actually reachable. A small overshoot is
-- quietly trimmed back; only a driver who keeps going too fast gets snapped back.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local KartService = script:FindFirstAncestor("KartService")
local Net = script:FindFirstAncestor("Net")
local Services = script:FindFirstAncestor("Services")

local Import = require(Services.Import)
local KartRegistry = require(KartService.Registry)
local KartSnap = require(Net.KartSnap)
local Log = require(ReplicatedStorage.Scripts.Log)
local NetSettings = require(Net.NetSettings)

local Honeypot = Import("Honeypot")

local BURST_SECONDS = 1.25		
local MAX_REFILL_SECONDS = 0.5
local HARD_TELEPORT_STUDS = 1000
local SERVER_MOVE_EPSILON = 1e-3
local STRIKE_DECAY = 6
local STRIKE_PER_PACKET_MAX = 4
local STRIKE_LIMIT = 120
local MAX_CLAMP_DRIFT = 3
local CORRECTIONS_BEFORE_FLAG = 100
local POSE_RATE_HZ = 90 -- drivers send 60 a second, so this must stay above that
local POSE_BURST = 20
local WARN_GAP = 10

-- Only ground distance counts: falling can be any speed, and height never wins a lap.
local XZ = Vector3.new(1, 0, 1)

type Guard = {
	lastAt: number,
	capacity: number,
	refillSpeed: number,
	lastGiven: Vector3,
	lastReported: Vector3,
	budget: number,
	strikes: number,
	corrections: number,
	tokens: number,
	lastWarn: number,
}

type KartInst = {
	state: any,
	kartModel: Model,
	octreeNode: any?,
	ownerUserId: number?,
	poseGuard: Guard?,
}

local log = Log.channel("PoseGuard", NetSettings.antiCheatLogging)

local PoseGuard = {}

local function newGuard(position: Vector3, now: number, owner: number): Guard
	local capacity = KartRegistry.plausibleTopSpeed(owner) * BURST_SECONDS
	return {
		lastAt = now,
		capacity = capacity,
		refillSpeed = KartRegistry.sustainedTopSpeed(owner),
		lastGiven = position,
		lastReported = position,
		budget = capacity,
		strikes = 0,
		corrections = 0,
		tokens = POSE_BURST,
		lastWarn = -math.huge,
	}
end

local function forgive(guard: Guard)
	guard.budget = guard.capacity
	guard.strikes = 0
end

local function resetMotion(state: any, position: Vector3)
	state.position = position
	state.velocity = 0
	state.verticalVel = 0
	state.airHorizontalVel = nil
	state.velDirAngle = state.yaw
	state.onGround = false
	state.drift = false
	state.driftCharge = 0
	state.driftTier = 0
	state.pendingImpulse = Vector3.zero
	state.pendingSeparation = Vector3.zero
end

local function correct(inst: KartInst, position: Vector3)
	local model = inst.kartModel
	local yaw = inst.state.yaw
	resetMotion(inst.state, position)

	model:PivotTo(CFrame.new(position) * CFrame.fromOrientation(0, yaw, 0))
	if inst.octreeNode then
		inst.octreeNode:SetPosition(position * XZ)
	end
	KartSnap.publish(model, position, yaw)
end

local function snapBack(inst: KartInst, player: Player, guard: Guard, now: number)
	forgive(guard)
	guard.corrections += 1
	guard.lastReported = guard.lastGiven
	correct(inst, guard.lastGiven)

	if now - guard.lastWarn >= WARN_GAP then
		guard.lastWarn = now
		warn(`[PoseGuard] snapped {player.Name} back (correction #{guard.corrections})`)
	end
	if guard.corrections == CORRECTIONS_BEFORE_FLAG then
		Honeypot.flag(player, "kart-pose-speed", `{guard.corrections} server snap-backs`)
	end
end

local function resyncIfServerMoved(inst: KartInst, guard: Guard)
	local live: Vector3? = inst.state and inst.state.position
	if live and (live - guard.lastGiven).Magnitude > SERVER_MOVE_EPSILON then
		guard.lastGiven = live
		guard.lastReported = live
		forgive(guard)
	end
end

local function accept(guard: Guard, position: Vector3): Vector3
	guard.lastGiven = position
	return position
end

local function trust(guard: Guard, position: Vector3, now: number): Vector3
	guard.lastAt = now
	guard.lastReported = position
	return accept(guard, position)
end

-- Moves the guard up to `now`, refills the budget and returns how much time it counted.
local function elapse(guard: Guard, position: Vector3, now: number): number
	local dt = math.clamp(now - guard.lastAt, 0, MAX_REFILL_SECONDS)
	guard.lastAt = now
	guard.lastReported = position
	guard.budget = math.min(guard.capacity, guard.budget + guard.refillSpeed * dt)
	guard.strikes = math.max(0, guard.strikes - STRIKE_DECAY * dt)
	return dt
end

-- The further over the limit, the bigger the strike, so a tiny overshoot barely counts.
local function bill(guard: Guard, player: Player, step: number, dt: number): number
	local affordable = guard.budget
	local allowance = math.max(guard.refillSpeed * dt, 1)
	guard.strikes += math.clamp((step - affordable) / allowance, 0, STRIKE_PER_PACKET_MAX)
	guard.budget = 0
	log("%s over budget: step %.0f > %.0f (strikes %.1f)", player.Name, step, affordable, guard.strikes)
	return affordable
end

-- Trims the move to what the budget allows. Height is left as the driver sent it.
local function clampToward(guard: Guard, player: Player, position: Vector3, travel: Vector3, fraction: number): Vector3
	local reached = guard.lastGiven + travel * fraction
	local clamped = Vector3.new(reached.X, position.Y, reached.Z)
	local drift = ((position - clamped) * XZ).Magnitude
	if drift <= MAX_CLAMP_DRIFT then
		return accept(guard, clamped)
	end
	log("%s clamp drifted %.0f studs, conceding the pose", player.Name, drift)
	forgive(guard)
	return accept(guard, position)
end

function PoseGuard.admitPacket(inst: KartInst, now: number): boolean
	local guard = inst.poseGuard
	if not NetSettings.antiCheatEnabled() or not guard then
		return true
	end
	guard.tokens = math.min(POSE_BURST, guard.tokens + math.max(now - guard.lastAt, 0) * POSE_RATE_HZ)
	if guard.tokens < 1 then
		return false
	end
	guard.tokens -= 1
	return true
end

-- Returns the position to use (maybe trimmed), or nil to throw the packet away.
function PoseGuard.check(inst: KartInst, player: Player, position: Vector3, now: number): Vector3?
	local guard = inst.poseGuard
	if not guard then
		inst.poseGuard = newGuard(position, now, inst.ownerUserId or -1)
		return position
	end
	if not NetSettings.antiCheatEnabled() then
		return trust(guard, position, now)
	end

	resyncIfServerMoved(inst, guard)

	if (position - guard.lastReported).Magnitude > HARD_TELEPORT_STUDS then
		return nil
	end
	
	local travel = (position - guard.lastReported) * XZ
	local step = travel.Magnitude
	local dt = elapse(guard, position, now)
	if step <= guard.budget then
		guard.budget -= step
		return accept(guard, position)
	end

	local affordable = bill(guard, player, step, dt)
	if guard.strikes >= STRIKE_LIMIT then
		snapBack(inst, player, guard, now)
		return nil
	end
	return clampToward(guard, player, position, travel, affordable / step)
end

return PoseGuard
	