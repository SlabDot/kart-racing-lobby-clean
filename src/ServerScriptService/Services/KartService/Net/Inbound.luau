--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: Network
--[[
Server-side remote wiring for KartService: the driver pose stream
(KartPoseUpdate -> Body.CFrame + KartPoseBroadcast), a debug-only coin
adjust, the cooldowned unstuck request, plus team/equip/drive-enable.
Rate-limit state is per-player; cleanup hooks to PlayerRemoving.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local Wallcast = require(Kart:WaitForChild("Sim"):WaitForChild("Wall"):WaitForChild("Wallcast"))
local RateLimit = require(Shared:WaitForChild("RateLimit"))

-- All kart/ability networking is on vanilla RemoteEvents under
-- ReplicatedStorage.Events (Zap codegen was too fragile for the hot paths).
local eventsFolder = ReplicatedStorage:FindFirstChild("Events")
if not eventsFolder then
	eventsFolder = Instance.new("Folder")
	eventsFolder.Name = "Events"
	eventsFolder.Parent = ReplicatedStorage
end

local function ensureRemote(name: string, className: string): any
	local existing = eventsFolder:FindFirstChild(name)
	if existing and existing:IsA(className) then return existing end
	if existing then existing:Destroy() end
	local fresh = Instance.new(className)
	fresh.Name = name
	fresh.Parent = eventsFolder
	return fresh
end

local kartPoseRemote = ensureRemote("KartPoseUpdate", "UnreliableRemoteEvent") :: UnreliableRemoteEvent
local kartPoseBroadcast = ensureRemote("KartPoseBroadcast", "UnreliableRemoteEvent") :: UnreliableRemoteEvent
local kartCoinDeltaRemote = ensureRemote("KartCoinDelta", "RemoteEvent") :: RemoteEvent
local kartUnstuckRequestRemote = ensureRemote("KartUnstuckRequest", "RemoteEvent") :: RemoteEvent
local kartUnstuckResultRemote = ensureRemote("KartUnstuckResult", "RemoteEvent") :: RemoteEvent
local kartSetTeamRemote = ensureRemote("KartSetTeam", "RemoteEvent") :: RemoteEvent
local kartEquipRequestRemote = ensureRemote("KartEquipRequest", "RemoteEvent") :: RemoteEvent
local kartEquipResultRemote = ensureRemote("KartEquipResult", "RemoteEvent") :: RemoteEvent
-- Round start-line gate (per-driver): enabled=false freezes the kart on the
-- line during Loading/Countdown, enabled=true releases at GO. Driver zeroes
-- input while disabled; server also drops its pose updates (lockedByRound).
local kartDriveEnableRemote = ensureRemote("KartDriveEnable", "RemoteEvent") :: RemoteEvent

local Network = {}

export type Context = {
	karts: { [Player]: any },

	COIN_RATE: number,
	UNSTUCK_RATE: number,
	UNSTUCK_COOLDOWN_SECONDS: number,
	EQUIP_RATE: number,
	DEBUG_COIN_REMOTE_ENABLED: boolean,

	Unstuck: any,
	CollisionGroups: any,

	applyCoinDelta: (inst: any, delta: number) -> (),
	isDriverMounted: (player: Player, inst: any) -> boolean,
	destroyKart: (player: Player) -> (),
	rebuildServerCastFilters: (inst: any) -> (),
	setEquippedKart: (player: Player, kartId: string) -> (boolean, string?),
}

-- Fired by KartService:SetLockedForRound to flip the per-driver start-line gate.
function Network.setDriveEnabled(player: Player, enabled: boolean)
	kartDriveEnableRemote:FireClient(player, enabled)
end

local function syncStateFromBody(inst: any)
	if not inst.rootPart or not inst.rootPart.Parent then return end
	local cf = inst.rootPart.CFrame
	inst.state.position = cf.Position
	local _, yaw, _ = cf:ToOrientation()
	inst.state.yaw = yaw
end

function Network.attach(ctx: Context)
	local coinLimits: { [Player]: any } = {}
	local unstuckLimits: { [Player]: any } = {}
	local equipLimits: { [Player]: any } = {}

	if ctx.setEquippedKart then
		kartEquipRequestRemote.OnServerEvent:Connect(function(player, kartId)
			local limit = equipLimits[player]
			if not limit then
				limit = RateLimit.New(ctx.EQUIP_RATE or 2)
				equipLimits[player] = limit
			end
			if not limit:CheckRate(player) then return end
			if type(kartId) ~= "string" or #kartId == 0 then
				kartEquipResultRemote:FireClient(player, false, "", "BadId")
				return
			end
			local ok, reason = ctx.setEquippedKart(player, kartId)
			kartEquipResultRemote:FireClient(player,
				ok,
				if ok then kartId else "",
				if ok then "Ok" else (reason or "Failed"))
		end)
	end

	-- KartPoseUpdate: high-frequency unreliable pose stream from each driver. We
	-- write the supplied position/yaw to Body.CFrame so the anchored write
	-- replicates to peers, and mirror cosmetic attrs (Drifting/OnGround/BoostActive).
	kartPoseRemote.OnServerEvent:Connect(function(player, position, yaw, velDirAngle, velocity, drift, onGround, boostActive, steer, collided, seq, sendT, driftTier, ramming)
		if typeof(position) ~= "Vector3" then return end
		if typeof(yaw) ~= "number" or yaw ~= yaw then return end
		if typeof(velDirAngle) ~= "number" or velDirAngle ~= velDirAngle then return end
		if typeof(velocity) ~= "number" or velocity ~= velocity then return end
		local steerNum = if typeof(steer) == "number" and steer == steer then math.clamp(steer, -1, 1) else 0
		local collidedBool = collided == true
		local seqNum = if typeof(seq) == "number" and seq == seq then seq else 0
		local sendTime = if typeof(sendT) == "number" and sendT == sendT then sendT else 0
		local inst = ctx.karts[player]
		if not inst then return end
		-- Start-line lock: drop the pose stream while frozen so a hacked client
		-- can't roll off the line before GO.
		if inst.lockedByRound then return end
		-- Respawn guard: a fall/water respawn just placed this kart, but the driver may still be streaming
		-- its pre-respawn falling pose. For a shallow pit (inside the 1000-stud sanity gate below) that
		-- stale pose slips through and overwrites the fresh one, so the watchdog re-fires and the kart
		-- bounces in and out of the void until the client rebootstraps. Drop the stream until it expires.
		if inst.respawnGuardUntil and os.clock() < inst.respawnGuardUntil then return end
		local body = inst.rootPart
		if not body or not body.Parent then return end
		-- Sanity gate: reject teleport-magnitude jumps (>1000 studs) from the last
		-- cached pose.
		local lastPos = inst.state.position or body.Position
		if (position - lastPos).Magnitude > 1000 then return end
		-- Write body.CFrame on the server so server-side reads (raycasts, proximity,
		-- Studio server-view) see the real pose. Spectators rely on the 60Hz
		-- KartPoseBroadcast below, not this slower anchored replication.
		-- Kart_ServerWriteBody = false disables this.
		if workspace:GetAttribute("Kart_ServerWriteBody") ~= false then
			-- Y-only yaw via fromOrientation, matching Unstuck/Spawn so the pose composes
			-- to the same world transform.
			inst.kartModel:PivotTo(CFrame.new(position) * CFrame.fromOrientation(0, yaw, 0))
		end
		inst.state.position = position
		inst.state.yaw = yaw
		inst.state.velDirAngle = velDirAngle
		inst.state.velocity = velocity
		inst.state.drift = drift == true
		inst.state.onGround = onGround == true
		-- Effect-sync attributes (server-set -> replicate).
		inst.kartModel:SetAttribute("Drifting", drift == true)
		inst.kartModel:SetAttribute("OnGround", onGround == true)
		inst.kartModel:SetAttribute("BoostActive", boostActive == true)
		-- Live forward speed (studs/sec). Magnetizer scales its pull by the source
		-- kart's speed so the pulled kart catches up.
		inst.kartModel:SetAttribute("Speed", velocity)
		-- Drift tier (0..3) mini-turbo charge; clamped against bad clients.
		-- Spectators read it to switch the spark-color VFX subfolder.
		local tierNum = if typeof(driftTier) == "number" and driftTier == driftTier
			then math.clamp(math.floor(driftTier + 0.5), 0, 3) else 0
		inst.state.driftTier = tierNum
		inst.kartModel:SetAttribute("DriftTier", tierNum)
		-- Battering ram (Drift+Nitro): replicated so spectators apply a hard
		-- knockback to themselves on contact.
		inst.kartModel:SetAttribute("Ramming", ramming == true)

		-- Broadcast at 60Hz to every other client, bypassing the slower anchored-part
		-- replication so spectators get smooth motion. Sender excluded (runs its own
		-- integrator). OwnerUserId is the routing key; velocity/steer drive wheel
		-- spin and turning visuals.
		local ownerId = player.UserId
		for _, other in Players:GetPlayers() do
			if other ~= player then
				kartPoseBroadcast:FireClient(other, ownerId, position, yaw, velocity, steerNum, collidedBool, seqNum, sendTime)
			end
		end
		if collidedBool and workspace:GetAttribute("Kart_CollisionLog") == true then
			print(string.format(
				"[CollisionFX/Server] broadcast collided=true for ownerId=%d to %d player(s)",
				ownerId, #Players:GetPlayers() - 1))
		end
	end)

	kartCoinDeltaRemote.OnServerEvent:Connect(function(player, delta)
		if not ctx.DEBUG_COIN_REMOTE_ENABLED then return end
		local limit = coinLimits[player]
		if not limit then
			limit = RateLimit.New(ctx.COIN_RATE)
			coinLimits[player] = limit
		end
		if not limit:CheckRate(player) then return end

		local inst = ctx.karts[player]
		if not inst then return end
		if delta ~= 1 and delta ~= -1 then return end
		ctx.applyCoinDelta(inst, delta)
	end)

	kartUnstuckRequestRemote.OnServerEvent:Connect(function(player, _request)
		local limit = unstuckLimits[player]
		if not limit then
			limit = RateLimit.New(ctx.UNSTUCK_RATE)
			unstuckLimits[player] = limit
		end
		if not limit:CheckRate(player) then return end

		local inst = ctx.karts[player]
		if not inst then
			ctx.Unstuck.sendResult(player, false, "NotDriving", 0)
			return
		end
		if not ctx.isDriverMounted(player, inst) then
			ctx.Unstuck.sendResult(player, false, "NotDriving", 0)
			return
		end

		local now = os.clock()
		local lastUnstuckAt = inst.lastUnstuckAt
		if lastUnstuckAt ~= nil then
			local cooldownRemaining = ctx.UNSTUCK_COOLDOWN_SECONDS - (now - lastUnstuckAt)
			if cooldownRemaining > 0 then
				ctx.Unstuck.sendResult(player, false, "Cooldown", cooldownRemaining)
				return
			end
		end

		-- Server writes Body.CFrame + Snap* attributes; the driver's OwnKartView
		-- rebootstraps from the live Body when UnstuckTick changes.
		ctx.rebuildServerCastFilters(inst)
		syncStateFromBody(inst)

		local position, groundNormal, groundInstance, failureReason = ctx.Unstuck.findSafePosition(inst, Wallcast)
		if not position then
			ctx.Unstuck.sendResult(player, false, failureReason or "UnsafePosition", 0)
			return
		end

		ctx.Unstuck.resetKartAt(inst, position, groundNormal, groundInstance)
		-- Push the new pose via the Snap* attrs so spectators retarget immediately.
		inst.kartModel:SetAttribute("SnapPosition", inst.state.position)
		inst.kartModel:SetAttribute("SnapYaw", inst.state.yaw)
		inst.kartModel:SetAttribute("SnapVelocity", Vector3.zero)
		-- Synced server clock so spectators compute a correct time-since-snapshot
		-- (os.clock() is per-process, not shared).
		inst.kartModel:SetAttribute("SnapTimestamp", workspace:GetServerTimeNow())
		inst.kartModel:SetAttribute("UnstuckTick", (inst.kartModel:GetAttribute("UnstuckTick") or 0) + 1)
		inst.lastUnstuckAt = now

		ctx.Unstuck.sendResult(player, true, "Ok", 0)
	end)

	-- KartSetTeam: dev/test path to flip a player's team. Whitelist legal values
	-- so a bad client can't write arbitrary strings into the profile.
	local LEGAL_TEAMS = { Red = true, Blue = true, FFA = true }
	kartSetTeamRemote.OnServerEvent:Connect(function(player, teamId)
		if typeof(teamId) ~= "string" or not LEGAL_TEAMS[teamId] then return end
		ctx.DataService:Set(player, "TeamId", teamId)
		local inst = ctx.karts[player]
		if inst and inst.kartModel then
			inst.kartModel:SetAttribute("TeamId", teamId)
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		ctx.destroyKart(player)
		ctx.CollisionGroups.unbindCharacterCollision(player)
		local cl = coinLimits[player]
		if cl then cl:Destroy() end
		local ul = unstuckLimits[player]
		if ul then ul:Destroy() end
		local el = equipLimits[player]
		if el then el:Destroy() end
		coinLimits[player] = nil
		unstuckLimits[player] = nil
		equipLimits[player] = nil
	end)
end

return Network
