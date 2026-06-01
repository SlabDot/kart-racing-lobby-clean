--!strict
--@title: AbilityClient
--[[@description:
	Driver-side ability input + effect application. Attached by
	OwnKartView with a reference to the kart's predicted KartState so
	successful ability activations can mutate state directly.

	Press the ability key (default `E`) -> fire AbilityActivateRequest
	(vanilla RemoteEvent under ReplicatedStorage.Events) with the
	locally-known EquippedAbility. Server validates ownership + cooldown
	and replies via AbilityActivateResult; on success, the matching
	AbilityConfigs.Apply runs against the kart state.

	Vanilla remotes are used instead of Zap because the ability events
	depend on Zap codegen that may not have been regenerated. The kart
	pose pipeline ran into the same problem earlier and resolved it the
	same way.
]]

local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AbilityConfigs = require(ReplicatedStorage.Shared.Abilities)
local Types = require(ReplicatedStorage.Shared.Kart:WaitForChild("Types"))
local DataController = require(script.Parent.Parent.DataController)

local ABILITY_KEY = Enum.KeyCode.E

local AbilityClient = {}

export type Handle = { detach: () -> () }

local function getRemote(name: string): RemoteEvent?
	local folder = ReplicatedStorage:FindFirstChild("Events")
	if not folder then return nil end
	local r = folder:FindFirstChild(name)
	return if r and r:IsA("RemoteEvent") then r else nil
end

function AbilityClient.attach(state: Types.KartState): Handle
	local conns: { RBXScriptConnection } = {}

	local function requestActivate()
		local req = getRemote("AbilityActivateRequest")
		if not req then
			print("[AbilityClient] press ignored: AbilityActivateRequest remote not yet replicated")
			return
		end
		local equipped: any = nil
		pcall(function() equipped = DataController:Get("EquippedAbility") end)
		if type(equipped) ~= "string" or #equipped == 0 then
			print("[AbilityClient] press ignored: EquippedAbility not a string yet")
			return
		end
		if not AbilityConfigs.exists(equipped) then
			print(string.format("[AbilityClient] press ignored: unknown abilityId %q in catalog", equipped))
			return
		end
		print(string.format("[AbilityClient] firing request: %s", equipped))
		req:FireServer(equipped)
	end

	table.insert(conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then return end
		if input.KeyCode == ABILITY_KEY then
			requestActivate()
		end
	end))

	local result = getRemote("AbilityActivateResult")
	if result then
		table.insert(conns, result.OnClientEvent:Connect(function(success, abilityId, reason, cdRemaining)
			if not success then
				print(string.format("[AbilityClient] activation refused: reason=%s cd=%.2f",
					tostring(reason), tonumber(cdRemaining) or 0))
				return
			end
			local cfg = AbilityConfigs.get(abilityId)
			if not cfg then
				print(string.format("[AbilityClient] result success but catalog miss: %s", tostring(abilityId)))
				return
			end
			if cfg.Apply then
				print(string.format("[AbilityClient] activation success: %s — running Apply", abilityId))
				-- pcall so a single bad Apply doesn't strand the listener.
				local ok, err = pcall(cfg.Apply, state)
				if not ok then
					warn(string.format("[AbilityClient] Apply for %s errored: %s", abilityId, tostring(err)))
				end
				-- Relay any one-shot cosmetic animation the ability staged
				-- (KartAnim.stage) so spectators replay it too. The owner already
				-- animates via the fields stage wrote; this just broadcasts the
				-- descriptor over the server. Cleared so it fires exactly once.
				local pending = state.pendingAnim
				state.pendingAnim = nil
				if pending then
					local relay = getRemote("KartAnimRelay")
					if relay then relay:FireServer(pending) end
				end
			else
				print(string.format("[AbilityClient] activation success: %s (no Apply — VFX-only)", abilityId))
			end
		end))
	else
		print("[AbilityClient] WARNING: AbilityActivateResult remote not found — no Apply will run")
	end

	return {
		detach = function()
			for _, c in conns do c:Disconnect() end
			conns = {}
		end,
	}
end

return AbilityClient
