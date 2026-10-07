--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: Inbound
--@description: Hooks up every remote the kart system listens to: poses, equipping, unstuck, teams and the
-- debug coin button. Each one checks what the client sent and limits how often it can be sent.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local KartService = script:FindFirstAncestor("KartService")
local Scripts = ReplicatedStorage.Scripts

local Config = require(KartService.Config)
local KartSnap = require(script.Parent.KartSnap)
local PoseRelevance = require(script.Parent.Broadcast.PoseRelevance)
local PoseStream = require(script.Parent.Intake.PoseStream)
local RateLimit = require(Scripts.RateLimit)
local Remotes = require(Scripts.Network)
local Wallcast = require(Scripts.Kart.Sim.Wall.Wallcast)

local coinDeltaRemote = Remotes.getRemoteEvent("KartCoinDelta")
local driveEnableRemote = Remotes.getRemoteEvent("KartDriveEnable")
local equipRequestRemote = Remotes.getRemoteEvent("KartEquipRequest")
local equipResultRemote = Remotes.getRemoteEvent("KartEquipResult")
local setTeamRemote = Remotes.getRemoteEvent("KartSetTeam")
local unstuckRequestRemote = Remotes.getRemoteEvent("KartUnstuckRequest")
Remotes.getRemoteEvent("KartUnstuckResult") -- Don't remove this, it needs to be created here 

export type Context = {	
	karts: { [Player]: any },

	DataService: any,
	Unstuck: any,
	CollisionGroups: any,

	applyCoinDelta: (inst: any, delta: number) -> (),
	isDriverMounted: (player: Player, inst: any) -> boolean,
	recoveryRemaining: (player: Player) -> number,
	stampRecovery: (player: Player) -> (),
	destroyKart: (player: Player) -> (),
	rebuildServerCastFilters: (inst: any) -> (),
	setEquippedKart: ((player: Player, kartId: string) -> (boolean, string?))?,
}

local Inbound = {}	

function Inbound.setDriveEnabled(player: Player, enabled: boolean)
	driveEnableRemote:FireClient(player, enabled)
end

local function bindEquip(ctx: Context)	
	local setEquippedKart = ctx.setEquippedKart
	if not setEquippedKart then
		return
	end
	local limit = RateLimit.New(Config.EQUIP_RATE)

	equipRequestRemote.OnServerEvent:Connect(function(player, kartId)
		if not limit:CheckRate(player) then
			return
		end	
		if type(kartId) ~= "string" or #kartId == 0 then
			equipResultRemote:FireClient(player, false, "", "BadId")
			return
		end
		local ok, reason = setEquippedKart(player, kartId)
		if ok then
			equipResultRemote:FireClient(player, true, kartId, "Ok")
		else
			equipResultRemote:FireClient(player, false, "", reason or "Failed")
		end
	end)
end

local function bindCoinDelta(ctx: Context)
	local limit = RateLimit.New(Config.COIN_RATE)

	coinDeltaRemote.OnServerEvent:Connect(function(player, delta)
		if not Config.DEBUG_COIN_REMOTE_ENABLED or not limit:CheckRate(player) then
			return
		end
		local inst = ctx.karts[player]
		if inst and (delta == 1 or delta == -1) then
			ctx.applyCoinDelta(inst, delta)
		end
	end)
end

local function unstuck(ctx: Context, player: Player)
	local inst = ctx.karts[player]
	if not inst or not ctx.isDriverMounted(player, inst) then
		ctx.Unstuck.sendResult(player, false, "NotDriving", 0)
		return
	end
	-- The cooldown belongs to the player, so respawning a kart doesn't reset it.
	local cooldown = ctx.recoveryRemaining(player)
	if cooldown > 0 then
		ctx.Unstuck.sendResult(player, false, "Cooldown", cooldown)
		return
	end

	ctx.rebuildServerCastFilters(inst)
	local position, groundNormal, groundInstance, failure = ctx.Unstuck.findSafePosition(inst, Wallcast)
	if not position then
		ctx.Unstuck.sendResult(player, false, failure or "UnsafePosition", 0)
		return
	end

	ctx.Unstuck.resetKartAt(inst, position, groundNormal, groundInstance)
	KartSnap.publish(inst.kartModel, inst.state.position, inst.state.yaw)
	ctx.stampRecovery(player)
	ctx.Unstuck.sendResult(player, true, "Ok", 0)
end

local function bindUnstuck(ctx: Context)
	local limit = RateLimit.New(Config.UNSTUCK_RATE)

	unstuckRequestRemote.OnServerEvent:Connect(function(player)
		if limit:CheckRate(player) then
			unstuck(ctx, player)
		end
	end)
end

local function bindSetTeam(ctx: Context)
	setTeamRemote.OnServerEvent:Connect(function(player, teamId)
		if typeof(teamId) ~= "string" or not Config.LEGAL_TEAMS[teamId] then
			return
		end
		ctx.DataService:Set(player, "TeamId", teamId)
		local inst = ctx.karts[player]
		if inst and inst.kartModel then
			inst.kartModel:SetAttribute("TeamId", teamId)
		end
	end)
end

function Inbound.attach(ctx: Context)
	PoseRelevance.start()
	PoseStream.attach(ctx.karts)
	bindEquip(ctx)
	bindCoinDelta(ctx)
	bindUnstuck(ctx)
	bindSetTeam(ctx)

	Players.PlayerRemoving:Connect(function(player)
		ctx.destroyKart(player)
		ctx.CollisionGroups.unbindCharacterCollision(player)
	end)
end

return Inbound
