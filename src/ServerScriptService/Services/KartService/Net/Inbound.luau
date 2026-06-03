--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: Network
--[[
	Server-side Zap callback wiring for KartService under the
	network-ownership sync model.

	Two remote endpoints actually used:
	  KartCoinDelta      — debug-only signed coin adjust. Studio only.
	  KartUnstuckRequest — manual respawn request. Cooldowned. Server
	                       temporarily reclaims physics ownership of the
	                       Body, raycasts a safe pose, snaps it there, then
	                       hands ownership back to the driver.

	KartInput / KartSnapshotBatch are dead in this build — the engine's
	network-owner replication carries the driver's CFrame writes to peers
	at native rate, so no per-tick input round-trip is needed.

	Rate-limit state is per-player. Cleanup hooks to PlayerRemoving.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local Wallcast = require(Kart:WaitForChild("Wall"):WaitForChild("Wallcast"))
local RateLimit = require(Shared:WaitForChild("RateLimit"))

-- All kart/ability networking is on vanilla RemoteEvents under
-- ReplicatedStorage.Events. The previous Zap-codegen route was removed
-- because the regen step was fragile and silently broke any event whose
-- codegen hadn't caught up with the IDL (most visibly: the ability
-- pipeline, which never fired because ZapServer.AbilityActivateRequest
-- was nil after the IDL was extended).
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
-- Round start-line gate. RoundService locks/unlocks each kart via
-- KartService:SetLockedForRound, which fires this per-driver: enabled=false during
-- Loading/Countdown so the kart sits frozen on the line, enabled=true at GO. The
-- driver client (InputGather) zeros its input while disabled; the server also drops
-- that driver's pose updates (see the lockedByRound gate in the pose handler).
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

-- Snap inst.state.position/yaw from the live Body before the unstuck
-- raycast — the driver has been writing Body.CFrame for us via network
-- ownership, so the server's cached state may be stale by minutes.
-- Fired by KartService:SetLockedForRound to flip the per-driver start-line gate.
-- enabled=false freezes the kart (Loading/Countdown); enabled=true releases at GO.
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

	-- KartPoseUpdate: high-frequency unreliable pose stream from each driver.
	-- We apply the driver-supplied position/yaw to their Body's CFrame so
	-- server-anchored writes replicate to every other client. The pose also
	-- mirrors to a small set of cosmetic attributes (Drifting / OnGround /
	-- BoostActive) that RemoteKartView reads for effect syncing.
	--
	-- Wired against the vanilla UnreliableRemoteEvent above (not Zap): the
	-- Zap codegen is stale and the pose hot path can't silently disappear
	-- when the IDL outruns the regenerated client.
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
		-- Start-line lock: while RoundService holds this kart frozen, drop the
		-- driver's pose stream so a hacked client can't roll off the line before
		-- GO. The honest client already zeroes its input via KartDriveEnable.
		if inst.lockedByRound then return end
		local body = inst.rootPart
		if not body or not body.Parent then return end
		-- Lightweight sanity gate: reject teleport-magnitude jumps from
		-- the last cached pose (1000 studs). Compares against
		-- inst.state.position rather than body.Position because we no
		-- longer write body.CFrame per pose update (see below).
		local lastPos = inst.state.position or body.Position
		if (position - lastPos).Magnitude > 1000 then return end
		-- Write body.CFrame on the server so the kart visibly reflects
		-- its real pose: Studio server-view shows movement, and any
		-- server-side script that reads body.Position (raycasts,
		-- proximity checks, debug UIs) gets fresh data instead of the
		-- spawn-time snapshot.
		--
		-- Trade-off (per the original comment that this replaces):
		-- Roblox's anchored-part replication ticks at ~20-30Hz, slower
		-- than the 60Hz KartPoseBroadcast spectators use. If a
		-- spectator hasn't yet run PivotTo for a given frame, the
		-- replicated body.CFrame could briefly show. In practice
		-- spectators' PivotTo runs at render rate (~60+ Hz) and stomps
		-- the replicated value within the same frame; the worst-case
		-- micro-flicker is a render-glitch problem, not a sync problem.
		-- A workspace attribute `Kart_ServerWriteBody = false` disables
		-- this if a project ever needs the old behavior.
		if workspace:GetAttribute("Kart_ServerWriteBody") ~= false then
			-- Match Unstuck/Spawn convention: position + Y-only yaw via
			-- fromOrientation, so the server pose composes identically
			-- to those code paths and the kart Model PivotTo'd off Body
			-- lands at the same world transform.
			inst.kartModel:PivotTo(CFrame.new(position) * CFrame.fromOrientation(0, yaw, 0))
		end
		-- Cache server state so unstuck / spawn logic stays in sync.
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
		-- Live forward speed scalar (studs/sec). Read by client systems
		-- that need to know a foreign kart's pace — e.g. Magnetizer
		-- scales its pull step by the source kart's speed so the pulled
		-- kart catches up like a speed boost instead of a slow drag.
		inst.kartModel:SetAttribute("Speed", velocity)
		-- Drift tier (0..3) is the MK mini-turbo charge level. Clamp
		-- defensively in case a bad client sends garbage; spectators read
		-- this to switch the spark-color VFX subfolder.
		local tierNum = if typeof(driftTier) == "number" and driftTier == driftTier
			then math.clamp(math.floor(driftTier + 0.5), 0, 3) else 0
		inst.state.driftTier = tierNum
		inst.kartModel:SetAttribute("DriftTier", tierNum)
		-- Battering ram (Drift+Nitro): replicated so every spectator's
		-- RemoteContactProvider knows this kart is plowing and applies a hard
		-- knockback to itself on contact (server-set attribute = replicates).
		inst.kartModel:SetAttribute("Ramming", ramming == true)

		-- Broadcast at 60Hz to every other client. Bypasses Roblox's
		-- anchored-part replication throttling (~20-30Hz) so spectators
		-- get smooth motion instead of the "kart teleports forward every
		-- 30ms" feel. Sender excluded because they're already running
		-- their own integrator locally. The OwnerUserId on the kart model
		-- is the routing key — spectators apply this pose to whichever
		-- kart has that owner. Includes velocity (for wheel spin rate)
		-- and steer (for front-wheel turning visual) so spectators can
		-- animate the wheels matching the driver's actual inputs.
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

		-- Body is anchored everywhere. Server writes Body.CFrame and the
		-- new SnapPosition/SnapYaw attributes; the driver's OwnKartView
		-- rebootstraps from the live Body when it sees UnstuckTick change.
		ctx.rebuildServerCastFilters(inst)
		syncStateFromBody(inst)

		local position, groundNormal, groundInstance, failureReason = ctx.Unstuck.findSafePosition(inst, Wallcast)
		if not position then
			ctx.Unstuck.sendResult(player, false, failureReason or "UnsafePosition", 0)
			return
		end

		ctx.Unstuck.resetKartAt(inst, position, groundNormal, groundInstance)
		-- Push the new pose through the same attribute channel spectators
		-- read so they retarget immediately instead of crawling toward the
		-- old SnapPosition.
		inst.kartModel:SetAttribute("SnapPosition", inst.state.position)
		inst.kartModel:SetAttribute("SnapYaw", inst.state.yaw)
		inst.kartModel:SetAttribute("SnapVelocity", Vector3.zero)
		-- Synced server clock so spectators' RemoteContactProvider computes a
		-- correct time-since-snapshot (os.clock() is per-process, not shared).
		inst.kartModel:SetAttribute("SnapTimestamp", workspace:GetServerTimeNow())
		-- Trip the driver-side rebootstrap so its predicted state matches.
		inst.kartModel:SetAttribute("UnstuckTick", (inst.kartModel:GetAttribute("UnstuckTick") or 0) + 1)
		inst.lastUnstuckAt = now

		ctx.Unstuck.sendResult(player, true, "Ok", 0)
	end)

	-- KartSetTeam: dev/test path for flipping a player's team without
	-- going through matchmaking. Whitelist the legal team values so a
	-- bad client can't write arbitrary strings into the profile.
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
