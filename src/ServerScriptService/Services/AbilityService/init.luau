--!strict
--@title: AbilityService
--[[@description:
	Server-side ability validation and cooldown gate.

	Pipeline:
	  client AbilityController fires AbilityActivateRequest(abilityId)
	    -> AbilityService validates ownership + equip + cooldown
	    -> on success: AbilityActivateResult(success=true) to driver,
	                   AbilityActivated multicast to all clients
	    -> on failure: AbilityActivateResult(success=false, reason)

	The driver client applies the ability effect to its own kart state
	(driver-authoritative simulation). Spectator clients can listen on
	AbilityActivated to play one-shot VFX for the activator.

	No-op when the Zap codegen hasn't materialized the events yet --
	all wiring is gated on `ZapServer.AbilityActivateRequest` existing.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local DataService = require(ServerScriptService.Services.DataService)
local AbilityConfigs = require(ReplicatedStorage.Shared.Abilities)

local AbilityService = {}

local zapServer: any = nil
local cooldowns: { [Player]: { [string]: number } } = {}

local function getCooldown(player: Player, id: string): number
	local pc = cooldowns[player]
	if not pc then return 0 end
	return pc[id] or 0
end

local function setCooldown(player: Player, id: string, untilTime: number)
	local pc = cooldowns[player]
	if not pc then
		pc = {}
		cooldowns[player] = pc
	end
	pc[id] = untilTime
end

-- Public: server-side dispatcher. Used by the AbilityActivateRequest
-- handler and by admin debug commands.
function AbilityService.tryActivate(player: Player, abilityId: string): (boolean, string?, number)
	if not DataService:GetProfile(player) then
		return false, "no-profile", 0
	end
	local cfg = AbilityConfigs.get(abilityId)
	if not cfg then
		return false, "unknown-ability", 0
	end
	local owned = DataService:Get(player, "OwnedAbilities")
	if type(owned) ~= "table" or not table.find(owned, abilityId) then
		return false, "not-owned", 0
	end
	local equipped = DataService:Get(player, "EquippedAbility")
	if equipped ~= abilityId then
		return false, "not-equipped", 0
	end
	local now = os.clock()
	local cdUntil = getCooldown(player, abilityId)
	if cdUntil > now then
		return false, "cooldown", cdUntil - now
	end
	setCooldown(player, abilityId, now + cfg.Cooldown)
	-- Broadcast to all clients so spectators can play activator FX.
	if zapServer and zapServer.AbilityActivated then
		zapServer.AbilityActivated.FireAll({
			OwnerUserId = player.UserId,
			AbilityId = abilityId,
		})
	end
	return true, nil, cfg.Cooldown
end

function AbilityService:Init()
	-- ZapServer is resolved lazily; the codegen output may or may not
	-- have the new events depending on whether the user has regenerated.
	local ok, mod = pcall(function() return require(ServerScriptService.ZapServer) end)
	if ok then zapServer = mod end
end

function AbilityService:Start()
	if zapServer and zapServer.AbilityActivateRequest then
		zapServer.AbilityActivateRequest.SetCallback(function(player, abilityId)
			if type(abilityId) ~= "string" or #abilityId == 0 then
				if zapServer.AbilityActivateResult then
					zapServer.AbilityActivateResult.Fire(player, {
						Success = false,
						AbilityId = "",
						Reason = "BadId",
						CooldownRemaining = 0,
					})
				end
				return
			end
			local ok, reason, cdRemain = AbilityService.tryActivate(player, abilityId)
			if zapServer.AbilityActivateResult then
				zapServer.AbilityActivateResult.Fire(player, {
					Success = ok,
					AbilityId = if ok then abilityId else "",
					Reason = if ok then "Ok" else (reason or "Failed"),
					CooldownRemaining = cdRemain or 0,
				})
			end
		end)
	end

	Players.PlayerRemoving:Connect(function(player)
		cooldowns[player] = nil
	end)
end

return AbilityService
