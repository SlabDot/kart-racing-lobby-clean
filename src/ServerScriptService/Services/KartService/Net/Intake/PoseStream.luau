--!strict
--@title: PoseStream
--@description: Handles every pose a driver sends: check it, apply it to the server's copy of the kart,
-- then queue it for everyone else. Drivers simulate their own kart; see docs/anticheat.md.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local KartService = script:FindFirstAncestor("KartService")
local Net = script:FindFirstAncestor("Net")
local Scripts = ReplicatedStorage.Scripts
local Services = script:FindFirstAncestor("Services")

local Blink = require(ReplicatedStorage.Net)
local Import = require(Services.Import)
local KartRegistry = require(KartService.Registry)
local Log = require(Scripts.Log)
local MatchLayer = require(Scripts.MatchLayer)
local MathUtil = require(Scripts.Kart.Util.MathUtil)
local NetSettings = require(Net.NetSettings)
local PoseBatcher = require(Net.Broadcast.PoseBatcher)
local PoseClock = require(script.Parent.PoseClock)
local PoseGuard = require(script.Parent.PoseGuard)

local ItemStats = Import("ItemStatsService")

local GRID_SETTLE_DOWN = 40
local GRID_SETTLE_UP = 8
local MAX_DRIFT_TIER = 4 -- stored in 3 bits, so a bigger value would scramble the flags next to it

type Pose = {
	position: Vector3,
	yaw: number,
	velocity: number,
	velDirAngle: number,
	worldVel: Vector3,
	drift: boolean,
	driftTier: number,
	boost: boolean,
	onGround: boolean,
	collided: boolean,
	sendTime: number,
}

local logCollision = Log.channel("CollisionFX/Server", NetSettings.logsCollisions)

local PoseStream = {}

local function isNaN(value: any): boolean
	return value ~= value
end

-- Blink checks the types but not the values, so a hacked client could still send NaN.
local function readPose(data: any): Pose?
	if isNaN(data.Position) or isNaN(data.Yaw) or isNaN(data.Velocity) or isNaN(data.VelDirAngle) then
		return nil
	end
	return {
		position = data.Position,
		yaw = data.Yaw,
		velocity = data.Velocity,
		velDirAngle = data.VelDirAngle,
		worldVel = if isNaN(data.WorldVel) then Vector3.zero else data.WorldVel,
		drift = data.Drift,
		driftTier = math.clamp(data.DriftTier, 0, MAX_DRIFT_TIER),
		boost = data.BoostActive,
		onGround = data.OnGround,
		collided = data.Collided,
		sendTime = data.SendTime,
	}
end

-- Before GO the kart can only settle up or down on its grid spot, and can't drift or boost.
local function pinToGrid(inst: any, pose: Pose): boolean
	local anchor: Vector3? = inst.lockAnchor
	if not anchor then
		return false
	end
	local y = math.clamp(pose.position.Y, anchor.Y - GRID_SETTLE_DOWN, anchor.Y + GRID_SETTLE_UP)
	pose.position = Vector3.new(anchor.X, y, anchor.Z)
	pose.yaw = inst.state.yaw or pose.yaw
	pose.velocity = 0
	pose.worldVel = Vector3.zero
	pose.drift = false
	pose.driftTier = 0
	pose.boost = false
	return true
end

-- Right after a respawn the driver may still be sending its old fall, so ignore it until they catch up.
local function heldByRespawn(inst: any, pose: Pose, now: number): boolean
	if inst.respawnGuardUntil and now < inst.respawnGuardUntil then
		return true
	end
	local rejects: ((Vector3) -> boolean)? = inst.respawnRejectPose
	if not rejects then
		return false
	end
	if now < (inst.respawnHoldUntil or 0) and rejects(pose.position) then
		return true
	end
	inst.respawnRejectPose = nil
	return false
end

local function applyToState(inst: any, pose: Pose, sampleTime: number)
	KartRegistry.recordPose(inst, sampleTime, pose.position, pose.yaw)
	local state = inst.state
	state.position = pose.position
	state.yaw = pose.yaw
	state.velDirAngle = pose.velDirAngle
	state.velocity = pose.velocity
	state.drift = pose.drift
	state.onGround = pose.onGround
	state.driftTier = pose.driftTier
end

local function setIfChanged(inst: any, name: string, value: any)
	local cache = inst.attrCache
	if not cache then
		cache = {}
		inst.attrCache = cache
	end
	if cache[name] ~= value then
		cache[name] = value
		inst.kartModel:SetAttribute(name, value)
	end
end

local function syncAttributes(inst: any, pose: Pose)
	if NetSettings.replicatesAttributes() then
		setIfChanged(inst, "Drifting", pose.drift)
		setIfChanged(inst, "OnGround", pose.onGround)
		setIfChanged(inst, "BoostActive", pose.boost)
	end
	if NetSettings.replicatesSpeed() then
		setIfChanged(inst, "Speed", math.round(pose.velocity))
	end
end

local function broadcast(inst: any, pose: Pose, sampleTime: number)
	local matchId = inst.matchId or ""
	if not NetSettings.broadcastsPose(MatchLayer.isMatch(matchId)) then
		return
	end
	-- A crash only happens once, so keep the flag on until the pose carrying it has actually gone out.
	local collided = pose.collided
		or (inst.poseCollidePending == true and PoseBatcher.isPending(matchId, inst.poseSlot))
	inst.poseCollidePending = collided

	local px, py, pz = MathUtil.encodePoseOffset(pose.position, inst.poseOrigin)
	local vx, vy, vz = MathUtil.encodePoseVel(pose.worldVel)
	PoseBatcher.enqueue(matchId, {
		slot = inst.poseSlot,
		px = px,
		py = py,
		pz = pz,
		vx = vx,
		vy = vy,
		vz = vz,
		yaw = pose.yaw,
		collided = collided,
		driftTier = pose.driftTier,
		drift = pose.drift,
		onGround = pose.onGround,
		boost = pose.boost,
		recvT = sampleTime,
	})
end

local function onPose(inst: any, player: Player, pose: Pose)
	local now = os.clock()
	if not PoseGuard.admitPacket(inst, now) then
		return
	end
	if inst.lockedByRound and not pinToGrid(inst, pose) then
		return
	end
	if heldByRespawn(inst, pose, now) then
		return
	end

	local body: BasePart? = inst.rootPart
	if not body or not body.Parent then
		return
	end
	local admitted = PoseGuard.check(inst, player, pose.position, now)
	if not admitted then
		return
	end
	pose.position = admitted

	if NetSettings.serverWritesBody() then
		body.CFrame = CFrame.new(pose.position) * CFrame.fromOrientation(0, pose.yaw, 0)
	end
	local sampleTime = PoseClock.sampleTime(inst, player, pose.sendTime, workspace:GetServerTimeNow())
	applyToState(inst, pose, sampleTime)
	syncAttributes(inst, pose)
	broadcast(inst, pose, sampleTime)
	ItemStats.drive(player, inst.kartId, pose.velocity, pose.collided, pose.drift, pose.onGround)

	if pose.collided then
		logCollision("broadcast collided=true for ownerId=%d", player.UserId)
	end
end

function PoseStream.attach(karts: { [Player]: any })
	Blink.KartPoseUpdate.On(function(player, data)
		local pose = readPose(data)
		local inst = karts[player]
		if pose and inst then
			onPose(inst, player, pose)
		end
	end)
end

return PoseStream
