--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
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
-- Ability MODIFIER: held while activating to access an ability's "charged"
-- variant. Bound to LeftAlt because LeftShift is already drift/handbrake.
local ABILITY_MODIFIER_KEY = Enum.KeyCode.LeftAlt

-- ActivationContext ("act"): a snapshot of HOW the ability was cast (input
-- modifier + kart state) captured at the press, sent with the request and used
-- for the driver Apply, so abilities can pick a context variant (cast-while-
-- airborne, while-drifting, Shift-charged) and resolve combos. Server sanitizes
-- it; it never affects security, only which branch runs.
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
	-- The context captured at the last activation press, replayed into Apply
	-- (which runs async on AbilityActivateResult, after the request).
	local lastAct: ActivationContext = NEUTRAL_ACT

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
		lastAct = captureAct(state)
		req:FireServer(equipped, lastAct)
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
				-- pcall so a single bad Apply doesn't strand the listener. Pass the
				-- captured context so context-variant abilities react to how it was cast.
				local ok, err = pcall(cfg.Apply, state, lastAct)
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

	-- Admin-abuse path: the server force-applies an ability to THIS kart by
	-- firing AbilityForceApply(abilityId). Run cfg.Apply on our own predicted
	-- state — identical to a self-cast's success branch, but with no request,
	-- no equip requirement and no cooldown gate. This is the driver-only half
	-- of a forced ability (the real jump impulse / hitbox shrink); the server
	-- already handled OnServerActivated + the OnActivated multicast.
	local function runForcedApply(abilityId: any)
		if type(abilityId) ~= "string" then return end
		local cfg = AbilityConfigs.get(abilityId)
		if not cfg or not cfg.Apply then return end
		-- Force-casts carry no real input; run the neutral/base variant.
		local ok, err = pcall(cfg.Apply, state, NEUTRAL_ACT)
		if not ok then
			warn(string.format("[AbilityClient] forced Apply for %s errored: %s", abilityId, tostring(err)))
			return
		end
		-- Relay any staged one-shot cosmetic anim (jump flip, etc.) so
		-- spectators replay it, mirroring the normal success branch above.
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
