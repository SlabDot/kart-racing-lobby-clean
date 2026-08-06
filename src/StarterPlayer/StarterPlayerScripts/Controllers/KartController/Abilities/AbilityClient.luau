--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AbilityClient
--[[@description:
	Driver-side ability input. A slot key fires AbilityActivateRequest; the server
	validates ownership/cooldown and replies via AbilityActivateResult, where the
	matching AbilityConfigs.Apply runs against the predicted KartState.
]]

local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local AbilityConfigs = Import("Scripts/Abilities")
local Types = Import("Scripts/Kart/Types")
local DataController = Import("DataController")
local Keybinds = Import("Keybinds")
local KeybindConfig = Import("Config/KeybindConfig")
local InputGather = Import("InputGather")
local SlotState = require(script.Parent:WaitForChild("AbilitySlotState"))
local RemoteKartView = Import("RemoteKartView")

-- Held while activating for an ability's "charged" variant. LeftShift is drift.
local ABILITY_MODIFIER_KEY = Enum.KeyCode.LeftAlt

-- ActivationContext ("act"): snapshot of how the ability was cast (modifier + kart
-- state) at the press, replayed into Apply so abilities can pick a context variant.
-- Server sanitizes it; affects branch only, not security.
export type ActivationContext = {
	steer: number, throttle: boolean, brake: boolean, drift: boolean, shift: boolean,
	airborne: boolean, grounded: boolean, justJumped: boolean, driftTier: number,
	speed: number, boosting: boolean, yaw: number, velDirAngle: number,
	aimTime: number,
}

local NEUTRAL_ACT: ActivationContext = {
	steer = 0, throttle = false, brake = false, drift = false, shift = false,
	airborne = false, grounded = true, justJumped = false, driftTier = 0,
	speed = 0, boosting = false, yaw = 0, velDirAngle = 0, aimTime = 0,
}

-- The instant this cast was aimed at, on the shared server clock: opponents are drawn a render delay
-- in the past, so that -- not "now" -- is the world the player was pointing at. The server clamps it
-- and rewinds targeting to match. Unlike the rest of the act this DOES affect who gets hit, but it
-- only names an instant: the positions come from the server's own pose history, and the clamp bounds
-- how far back a cast can reach. See docs/anticheat.md.
local function aimTimeNow(): number
	return workspace:GetServerTimeNow() - RemoteKartView.renderDelay()
end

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
		aimTime = aimTimeNow(),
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
	-- Client-side cooldown gate (per ability), fed by the server's result. Drops a
	-- mashed key locally instead of flooding the server with requests it'll reject.
	local cdEndsAt: { [string]: number } = {}

	local function requestActivate(slot: number)
		-- A loadout picker is up: the ability you would be casting is the one you have not chosen yet.
		if InputGather.uiLocked then
			return
		end
		-- Circle is BOTH ability 3 and the console back button, so a press with a panel up would close it
		-- and cast in the same frame. `gameProcessed` catches this only while the pointer happens to be
		-- over a button; the panel being open is the honest test. Lazy require (cached) so kart input
		-- keeps its "no hard dependency on the menu layer" rule -- same reason InputGather does it.
		local menusOk, menus = pcall(Import, "MenuManager")
		if menusOk and menus and menus.anyOpen() then
			return
		end
		local req = getRemote("AbilityActivateRequest")
		if not req then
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
			warn(string.format("[AbilityClient] unknown abilityId %q in catalog", equipped))
			return
		end
		if os.clock() < (cdEndsAt[equipped] or 0) then
			return -- still cooling down locally; drop the press instead of flooding the server
		end
		local act = captureAct(state)
		lastActByAbility[equipped] = act
		req:FireServer(equipped, act)
	end

	-- `gameProcessed` is the right test for a KEYBOARD press: it means the player is typing, and a cast
	-- would be a stray letter. It is the wrong test for a PAD press. ButtonA is the gamepad's
	-- UI-activate button, so Roblox sets the flag on it whenever anything on screen is selectable —
	-- which on a lobby full of buttons is essentially always — and an ability bound there never fires.
	-- A controller has no text entry, so there is nothing to protect against; requestActivate already
	-- asks the questions that actually matter (a picker up, a panel open).
	local function padPress(input: InputObject): boolean
		return string.sub(input.UserInputType.Name, 1, 7) == "Gamepad"
	end

	table.insert(conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed and not padPress(input) then
			return
		end
		for slot = 1, SlotState.get() do
			if Keybinds.matches(KeybindConfig.abilityAction(slot), input) then
				requestActivate(slot)
				break
			end
		end
	end))

	local result = getRemote("AbilityActivateResult")
	if result then
		table.insert(conns, result.OnClientEvent:Connect(function(success, abilityId, reason, cdRemaining)
			if not success then
				return
			end
			local cfg = AbilityConfigs.get(abilityId)
			if not cfg then
				warn(string.format("[AbilityClient] result success but catalog miss: %s", tostring(abilityId)))
				return
			end
			-- Start the local cooldown gate from the server's actual remaining time.
			cdEndsAt[abilityId] = os.clock() + (tonumber(cdRemaining) or cfg.Cooldown)
			if cfg.Apply then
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
			end
		end))
	else
		warn("[AbilityClient] AbilityActivateResult remote not found — no Apply will run")
	end

	local cdSync = getRemote("AbilityCooldownSet")
	if cdSync then
		-- Server seeds the local gate at race start (GO) so a mashed key is dropped here instead of
		-- flooding the server with casts it'll reject as "parked"/"cooldown". No Apply — this is a gate,
		-- not a cast.
		table.insert(conns, cdSync.OnClientEvent:Connect(function(abilityId, dur)
			if type(abilityId) ~= "string" then return end
			local d = tonumber(dur)
			if d and d > 0 then
				cdEndsAt[abilityId] = os.clock() + d
			end
		end))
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
