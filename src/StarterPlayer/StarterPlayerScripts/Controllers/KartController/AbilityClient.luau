--!strict
--@title: AbilityClient
--[[@description:
	Driver-side ability input + effect application. Attached by
	OwnKartView with a reference to the kart's predicted KartState so
	successful ability activations can mutate state directly.

	Press the ability key (default `E`) -> send AbilityActivateRequest
	to the server with the locally-known EquippedAbility. Server
	validates ownership + cooldown and replies AbilityActivateResult;
	on success, apply the AbilityConfigs.Apply function to the kart
	state.

	No-op when Zap codegen hasn't run (defensive nil checks).
]]

local UserInputService = game:GetService("UserInputService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AbilityConfigs = require(ReplicatedStorage.Shared.Abilities)
local Types = require(ReplicatedStorage.Shared.Kart:WaitForChild("Types"))
local DataController = require(script.Parent.Parent.DataController)

local ABILITY_KEY = Enum.KeyCode.E

local AbilityClient = {}

export type Handle = { detach: () -> () }

local function tryLoadZapClient(): any?
	local mod = ReplicatedStorage:FindFirstChild("ZapClient")
	if not mod then return nil end
	local ok, res = pcall(require, mod)
	if not ok then return nil end
	return res
end

function AbilityClient.attach(state: Types.KartState): Handle
	local conns: { RBXScriptConnection } = {}
	local zap = tryLoadZapClient()

	local function requestActivate()
		if not zap or not zap.AbilityActivateRequest or not zap.AbilityActivateRequest.Fire then
			-- Codegen not run; ignore press.
			return
		end
		local equipped = nil
		pcall(function() equipped = DataController:Get("EquippedAbility") end)
		if type(equipped) ~= "string" or #equipped == 0 then return end
		if not AbilityConfigs.exists(equipped) then return end
		zap.AbilityActivateRequest.Fire(equipped)
	end

	table.insert(conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then return end
		if input.KeyCode == ABILITY_KEY then
			requestActivate()
		end
	end))

	if zap and zap.AbilityActivateResult and zap.AbilityActivateResult.SetCallback then
		zap.AbilityActivateResult.SetCallback(function(result)
			if type(result) ~= "table" or not result.Success then return end
			local cfg = AbilityConfigs.get(result.AbilityId)
			if cfg then cfg.Apply(state) end
		end)
	end

	-- Spectator-side: optionally surface AbilityActivated for FX. Currently
	-- driver only; spectator one-shot VFX can be added by re-using this
	-- handle from RemoteKartView with kartModel:GetAttribute("OwnerUserId")
	-- filtering. Left as TODO so the OwnKartView path lands clean.

	return {
		detach = function()
			for _, c in conns do c:Disconnect() end
			conns = {}
		end,
	}
end

return AbilityClient
