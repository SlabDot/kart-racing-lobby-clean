--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: AbilityClient
--[[@description:
	Driver-side ability input + effect application. Attached by OwnKartView with the
	kart's predicted KartState so activations can mutate it directly. Pressing a slot
	key fires AbilityActivateRequest (vanilla RemoteEvent under Events); the server
	validates ownership + cooldown and replies via AbilityActivateResult, on which
	the matching AbilityConfigs.Apply runs against the kart state.
]]

local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AbilityConfigs = require(ReplicatedStorage.Shared.Abilities)
local Types = require(ReplicatedStorage.Shared.Kart:WaitForChild("Types"))
local DataController = require(script.Parent.Parent.DataController)
local SlotConfig = require(ReplicatedStorage.Shared.Abilities.Util.AbilitySlotConfig)
local SlotState = require(script.Parent:WaitForChild("AbilitySlotState"))

-- 3-slot loadout keys. ABILITY_KEYS[i] fires EquippedAbilities[i].
-- Full bind list (Q/E/R/F/C/V/...); only the first SlotState.get() are live.
local ABILITY_KEYS = SlotConfig.KEYS
-- Held while activating for an ability's "charged" variant. LeftShift is drift.
local ABILITY_MODIFIER_KEY = Enum.KeyCode.LeftAlt

-- ActivationContext ("act"): snapshot of HOW the ability was cast (modifier + kart
-- state) at the press, sent with the request and replayed into Apply so abilities
-- can pick a context variant. Server sanitizes it; affects branch only, not security.
export type ActivationContext = {
	steer: number, throttle: boolean, brake: boolean, drift: boolean, shift: boolean,
	airborne: boolean, grounded: boolean, justJumped: boolean, driftTier: number,
	speed: number, boosting: boolean, yaw: number, velDirAngle: number,
}

local NEUTRAL_ACT: ActivationContext = {
	steer = 0, throttle = false, brake = false, drift = false, shift = false,
	airborne = false, grounded = true, justJumped = false, driftTier = 0,
	speed = 0, boosting = false, yaw = 0, velDirAngle = 0,
}

local function captureAct(state: any): ActivationContext
	local inp = state.input
	return {
		steer = if inp then (inp.steer or 0) else 0,
		throttle = if inp then inp.throttle == true else false,
		brake = if inp then inp.brake == true else false,
		drift = state.drift == true,
		shift = UserInputService:IsKeyDown(ABILITY_MODIFIER_KEY),
		airborne = state.onGround ~= true,
		grounded = state.onGround == true,
		justJumped = (state.onGround ~= true) and ((state.verticalVel or 0) > 0),
		driftTier = state.driftTier or 0,
		speed = math.abs(state.velocity or 0),
		boosting = (state.boostTimer or 0) > 0,
		yaw = state.yaw or 0,
		velDirAngle = state.velDirAngle or 0,
	}
end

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
	-- Context captured at each press, keyed by abilityId so chaining slot casts
	-- never crosses the wrong context into a pending async Apply.
	local lastActByAbility: { [string]: ActivationContext } = {}
	-- Client-side cooldown gate (per ability), fed by the server's result. Stops a
	-- mashed key from flooding the server with requests that'll just be rejected — the
	-- press is dropped locally instead of queueing up and firing "late".
	local cdEndsAt: { [string]: number } = {}

	local function requestActivate(slot: number)
		local req = getRemote("AbilityActivateRequest")
		if not req then
			print("[AbilityClient] press ignored: AbilityActivateRequest remote not yet replicated")
			return
		end
		local loadout: any = nil
		pcall(function() loadout = DataController:Get("EquippedAbilities") end)
		local equipped: any = if type(loadout) == "table" then loadout[slot] else nil
		if (type(equipped) ~= "string" or #equipped == 0) and slot == 1 then
			-- legacy single-equip fallback for slot 1 while a profile is still loading
			pcall(function() equipped = DataController:Get("EquippedAbility") end)
		end
		if type(equipped) ~= "string" or #equipped == 0 then
			return
		end
		if not AbilityConfigs.exists(equipped) then
			print(string.format("[AbilityClient] press ignored: unknown abilityId %q in catalog", equipped))
			return
		end
		if os.clock() < (cdEndsAt[equipped] or 0) then
			return -- still cooling down locally; drop the press instead of flooding the server
		end
		print(string.format("[AbilityClient] slot %d firing request: %s", slot, equipped))
		local act = captureAct(state)
		lastActByAbility[equipped] = act
		req:FireServer(equipped, act)
	end

	table.insert(conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then return end
		local active = SlotState.get()
		for slot, key in ABILITY_KEYS do
			if slot > active then break end
			if input.KeyCode == key then
				requestActivate(slot)
				break
			end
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
			-- Start the local cooldown gate from the server's actual remaining time.
			cdEndsAt[abilityId] = os.clock() + (tonumber(cdRemaining) or cfg.Cooldown)
			if cfg.Apply then
				print(string.format("[AbilityClient] activation success: %s — running Apply", abilityId))
				-- pcall so one bad Apply doesn't strand the listener.
				local act = lastActByAbility[abilityId] or NEUTRAL_ACT
				local ok, err = pcall(cfg.Apply, state, act)
				if not ok then
					warn(string.format("[AbilityClient] Apply for %s errored: %s", abilityId, tostring(err)))
				end
				-- Relay any one-shot cosmetic anim the ability staged so spectators
				-- replay it. Cleared so it fires exactly once.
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

	-- Admin-abuse path: server force-applies an ability to THIS kart via
	-- AbilityForceApply(abilityId). Driver-only half (the real impulse / hitbox
	-- shrink); server already did OnServerActivated + the OnActivated multicast.
	local function runForcedApply(abilityId: any)
		if type(abilityId) ~= "string" then return end
		local cfg = AbilityConfigs.get(abilityId)
		if not cfg or not cfg.Apply then return end
		-- Force-casts carry no real input; run the neutral variant.
		local ok, err = pcall(cfg.Apply, state, NEUTRAL_ACT)
		if not ok then
			warn(string.format("[AbilityClient] forced Apply for %s errored: %s", abilityId, tostring(err)))
			return
		end
		local pending = state.pendingAnim
		state.pendingAnim = nil
		if pending then
			local relay = getRemote("KartAnimRelay")
			if relay then relay:FireServer(pending) end
		end
	end

	local forceApply = getRemote("AbilityForceApply")
	if forceApply then
		table.insert(conns, forceApply.OnClientEvent:Connect(runForcedApply))
	else
		-- May replicate after this script runs; bind via ChildAdded.
		local events = ReplicatedStorage:FindFirstChild("Events")
		if events then
			local addConn: RBXScriptConnection
			addConn = events.ChildAdded:Connect(function(child)
				if child:IsA("RemoteEvent") and child.Name == "AbilityForceApply" then
					addConn:Disconnect()
					table.insert(conns, child.OnClientEvent:Connect(runForcedApply))
				end
			end)
			table.insert(conns, addConn)
		end
	end

	return {
		detach = function()
			for _, c in conns do c:Disconnect() end
			conns = {}
		end,
	}
end

return AbilityClient
