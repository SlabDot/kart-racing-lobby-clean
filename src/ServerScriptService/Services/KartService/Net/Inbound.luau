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

local Network = {}

export type Context = {
	karts: { [Player]: any },

	COIN_RATE: number,
	UNSTUCK_RATE: number,
	UNSTUCK_COOLDOWN_SECONDS: number,
	DEBUG_COIN_REMOTE_ENABLED: boolean,

	Unstuck: any,
	CollisionGroups: any,

	applyCoinDelta: (inst: any, delta: number) -> (),
	isDriverMounted: (player: Player, inst: any) -> boolean,
	destroyKart: (player: Player) -> (),
	rebuildServerCastFilters: (inst: any) -> (),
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
		coinLimits[player] = nil
		unstuckLimits[player] = nil
	end)
end

return Network
