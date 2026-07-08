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
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local RateLimit = require(Shared:WaitForChild("RateLimit"))
local PoseRelevance = require(script.Parent:WaitForChild("PoseRelevance"))
local Net = require(ReplicatedStorage:WaitForChild("Net"))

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

-- KartPoseUpdate / KartPoseBroadcast are now buffer-packed via Blink (Net), not vanilla remotes --
-- see require above. Everything else stays on the simple Events remotes.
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
	PoseRelevance.start()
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

	-- KartPoseUpdate: high-frequency unreliable pose stream from each driver (Blink buffer-packed).
	-- We write the pose to Body.CFrame so server-side reads (raycasts/proximity/Studio) see it, mirror
	-- cosmetic attrs, then rebroadcast (culled) to spectators via KartPoseBroadcast.
	Net.KartPoseUpdate.On(function(player, data)
		local position = data.Position
		local yaw = data.Yaw
		-- Blink guarantees the field TYPES; still guard NaN (a crafted buffer can carry NaN floats,
		-- and the sanity gate below can't catch it -- NaN comparisons are false).
		if position ~= position or yaw ~= yaw then return end
		local velocity = data.Velocity
		local collidedBool = data.Collided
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
		-- Sanity gate: reject teleport-magnitude jumps (>1000 studs) from the last cached pose.
		local lastPos = inst.state.position or body.Position
		if (position - lastPos).Magnitude > 1000 then return end
		-- Write body.CFrame on the server so server-side reads (raycasts, proximity, Studio
		-- server-view) see the real pose. Spectators rely on the KartPoseBroadcast below, not this
		-- slower anchored replication. Kart_ServerWriteBody = false disables this.
		if workspace:GetAttribute("Kart_ServerWriteBody") ~= false then
			-- Y-only yaw via fromOrientation, matching Unstuck/Spawn so the pose composes
			-- to the same world transform.
			inst.kartModel:PivotTo(CFrame.new(position) * CFrame.fromOrientation(0, yaw, 0))
		end
		inst.state.position = position
		inst.state.yaw = yaw
		inst.state.velDirAngle = data.VelDirAngle
		inst.state.velocity = velocity
		inst.state.drift = data.Drift
		inst.state.onGround = data.OnGround
		-- Effect-sync attributes (server-set -> replicate).
		inst.kartModel:SetAttribute("Drifting", data.Drift)
		inst.kartModel:SetAttribute("OnGround", data.OnGround)
		inst.kartModel:SetAttribute("BoostActive", data.BoostActive)
		-- Live forward speed (studs/sec). Magnetizer scales its pull by the source kart's speed.
		-- Rounded: SetAttribute to an unchanged value is a no-op, so integer speed collapses most of
		-- the per-tick attribute replication; consumers (pull/arrow/lap) tolerate int precision.
		inst.kartModel:SetAttribute("Speed", math.round(velocity))
		-- Drift tier (0..3) mini-turbo charge (Blink already range-checks u8(0..3)).
		-- Spectators read it to switch the spark-color VFX subfolder.
		inst.state.driftTier = data.DriftTier
		inst.kartModel:SetAttribute("DriftTier", data.DriftTier)
		-- Battering ram (Drift+Nitro): replicated so spectators apply a hard knockback on contact.
		inst.kartModel:SetAttribute("Ramming", data.Ramming)

		-- Rebroadcast to the OTHER clients (spectators run interpolation off this, not the anchored
		-- replication). Owner is the routing key. Relevance cull: a kart on an instanced match layer
		-- is only rendered by same-layer clients, so stream it to that layer's recipients (racers +
		-- ViewMatchId spectators); free-roam (MatchId "") fans out to all but the sender. FireList
		-- serializes the buffer once then fans out.
		local px, py, pz = MathUtil.encodePoseOffset(position, inst.poseOrigin)
		local pose = {
			Owner = player.UserId,
			PosX = px,
			PosY = py,
			PosZ = pz,
			Yaw = yaw,
			Collided = collidedBool,
			Seq = data.Seq,
			SendTime = data.SendTime,
		}
		local recipients = PoseRelevance.recipients(inst.matchId or "")
	
    	if recipients == nil then
			Net.KartPoseBroadcast.FireExcept(player, pose)
		else
			Net.KartPoseBroadcast.FireList(recipients, pose)
		end
		if collidedBool and workspace:GetAttribute("Kart_CollisionLog") == true then
			print(string.format("[CollisionFX/Server] broadcast collided=true for ownerId=%d", player.UserId))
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
