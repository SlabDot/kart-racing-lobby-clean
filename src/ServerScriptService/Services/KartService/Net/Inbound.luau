--!strict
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
local Wallcast = require(Kart:WaitForChild("Wallcast"))
local RateLimit = require(Shared:WaitForChild("RateLimit"))

local ZapServer = require(game.ServerScriptService.ZapServer)

-- Vanilla RemoteEvent for high-frequency driver-to-server pose updates.
-- Lives in ReplicatedStorage.Events alongside other ad-hoc remotes. Created
-- here at server load so the client can WaitForChild it.
local eventsFolder = ReplicatedStorage:FindFirstChild("Events")
if not eventsFolder then
	eventsFolder = Instance.new("Folder")
	eventsFolder.Name = "Events"
	eventsFolder.Parent = ReplicatedStorage
end
local kartPoseRemote = eventsFolder:FindFirstChild("KartPoseUpdate") :: UnreliableRemoteEvent?
if not kartPoseRemote then
	-- Unreliable: we send pose every tick (60 Hz). Dropping the occasional
	-- packet is fine -- the next one is ~16ms away. Saves bandwidth and
	-- avoids head-of-line blocking on reliable channels.
	local remote = Instance.new("UnreliableRemoteEvent")
	remote.Name = "KartPoseUpdate"
	remote.Parent = eventsFolder
	kartPoseRemote = remote
end
assert(kartPoseRemote, "KartPoseUpdate remote must exist")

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

	-- KartEquipRequest / KartEquipResult are defined in __ZappySettings.luau
	-- but only materialize after running the Zap codegen. Guard the wiring
	-- behind a nil check so this module still loads in repos that haven't
	-- regenerated yet.
	if ZapServer.KartEquipRequest and ZapServer.KartEquipResult and ctx.setEquippedKart then
		ZapServer.KartEquipRequest.SetCallback(function(player, kartId)
			local limit = equipLimits[player]
			if not limit then
				limit = RateLimit.New(ctx.EQUIP_RATE or 2)
				equipLimits[player] = limit
			end
			if not limit:CheckRate(player) then return end
			if type(kartId) ~= "string" or #kartId == 0 then
				ZapServer.KartEquipResult.Fire(player, { Success = false, KartId = "", Reason = "BadId" })
				return
			end
			local ok, reason = ctx.setEquippedKart(player, kartId)
			ZapServer.KartEquipResult.Fire(player, {
				Success = ok,
				KartId = if ok then kartId else "",
				Reason = if ok then "Ok" else (reason or "Failed"),
			})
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
	kartPoseRemote.OnServerEvent:Connect(function(player, position, yaw, velDirAngle, velocity, drift, onGround, boostActive)
		if typeof(position) ~= "Vector3" then return end
		if typeof(yaw) ~= "number" or yaw ~= yaw then return end
		if typeof(velDirAngle) ~= "number" or velDirAngle ~= velDirAngle then return end
		if typeof(velocity) ~= "number" or velocity ~= velocity then return end
		local inst = ctx.karts[player]
		if not inst then return end
		local body = inst.rootPart
		if not body or not body.Parent then return end
		-- Lightweight sanity gate: reject teleport-magnitude jumps from
		-- the current Body pose (1000 studs). Real movement is far below.
		if (position - body.Position).Magnitude > 1000 then return end
		-- Yaw-only Body.CFrame. Chassis tilt is purely a per-client
		-- cosmetic effect applied via Body.PivotOffset in ChassisTilt;
		-- it doesn't need to (and shouldn't) live in the replicated
		-- CFrame. Each client samples the ground locally to compute
		-- its own tilt.
		body.CFrame = CFrame.new(position) * CFrame.fromOrientation(0, yaw, 0)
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
	end)

	ZapServer.KartCoinDelta.SetCallback(function(player, delta)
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

	ZapServer.KartUnstuckRequest.SetCallback(function(player, _request)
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
		inst.kartModel:SetAttribute("SnapTimestamp", os.clock())
		-- Trip the driver-side rebootstrap so its predicted state matches.
		inst.kartModel:SetAttribute("UnstuckTick", (inst.kartModel:GetAttribute("UnstuckTick") or 0) + 1)
		inst.lastUnstuckAt = now

		ctx.Unstuck.sendResult(player, true, "Ok", 0)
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
