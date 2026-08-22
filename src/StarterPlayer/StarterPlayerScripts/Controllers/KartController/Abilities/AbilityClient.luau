--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AbilityClient
--[[@description:
	Driver-side ability input. A slot key fires AbilityActivateRequest; the server
	validates ownership/cooldown and replies via AbilityActivateResult, where the
	matching AbilityConfigs.Apply runs against the predicted KartState.
]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local AbilityConfigs = Import("Scripts/Abilities")
local Types = Import("Scripts/Kart/Types")
local DataController = Import("DataController")
local Keybinds = Import("Keybinds")
local KeybindConfig = Import("Config/KeybindConfig")
local NoticeConfig = Import("Config/NoticeConfig")
local InputGather = Import("InputGather")
local SlotState = require(script.Parent:WaitForChild("AbilitySlotState"))
local AbilityPredict = require(script.Parent:WaitForChild("AbilityPredict"))
local CastGate = Import("Scripts/Abilities/Util/CastGate")
local MatchScene = Import("Scripts/MatchScene")
local RemoteKartView = Import("RemoteKartView")
local Notice = Import("Notice")
local IconConfig = Import("Config/IconConfig")

-- Refusals the PLAYER can do something about, and what to tell them. Everything else (cooldown,
-- no-target) is ordinary play and stays silent — a toast on every early key press would be noise.
-- Before this the reason was received and dropped on the floor, so "my abilities don't work" came
-- with no way to tell which gate said no.
local BLOCKED_REASON = NoticeConfig.Reason.Ability

-- A press can die in five places before the server ever hears it, and every one of them used to be a
-- bare `return` — which is why "my abilities don't work" came with an empty output window. Rate-limited
-- per reason so a held key logs once, not once a frame.
local DROP_GAP = 2
local lastDrop: { [string]: number } = {}
-- Pressing a key on cooldown, with a panel up, or on an empty slot is ordinary play rather than a
-- fault -- the HUD answers each one already. Kept in Studio, silent live, where these drowned out the
-- drops that ARE faults.
local ROUTINE_DROP: { [string]: boolean } = {
	["local-cooldown"] = true,
	["menu-open"] = true,
	["ui-locked"] = true,
	["empty-slot"] = true,
	-- CastGate's verdicts. Cruising the lobby on a bound key is ordinary play, and the veiled card
	-- already says so; these only used to reach the log because the server had to answer them.
	["not-racing"] = true,
	["parked"] = true,
	["race-over"] = true,
	["in-garage"] = true,
}
local function logDrop(reason: string, detail: string?)
	if ROUTINE_DROP[reason] and not RunService:IsStudio() then
		return
	end
	local now = os.clock()
	if now - (lastDrop[reason] or -math.huge) < DROP_GAP then
		return
	end
	lastDrop[reason] = now
	warn(string.format("[AbilityClient] press dropped before send: %s%s",
		reason, if detail then " (" .. detail .. ")" else ""))
end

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

local localPlayer = Players.LocalPlayer

export type Handle = { detach: () -> () }

-- A one-shot cosmetic anim an Apply staged, handed to the server so spectators replay it. Cleared
-- so it fires exactly once.
local function relayPendingAnim(state: any)
	local pending = state.pendingAnim
	state.pendingAnim = nil
	if not pending then return end
	local relay = ReplicatedStorage:FindFirstChild("Events")
	relay = relay and relay:FindFirstChild("KartAnimRelay")
	if relay and relay:IsA("RemoteEvent") then
		relay:FireServer(pending)
	end
end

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
			logDrop("ui-locked", "a loadout picker is up")
			return
		end
		-- Circle is BOTH ability 3 and the console back button, so a press with a panel up would close it
		-- and cast in the same frame. `gameProcessed` catches this only while the pointer happens to be
		-- over a button; the panel being open is the honest test. Lazy require (cached) so kart input
		-- keeps its "no hard dependency on the menu layer" rule -- same reason InputGather does it.
		local menusOk, menus = pcall(Import, "MenuManager")
		if menusOk and menus and menus.anyOpen() then
			-- Names the panel: a screen that stays "open" while you drive silences every cast, and
			-- without the name that is indistinguishable from the ability itself being broken.
			local top = if type(menus.topOpen) == "function" then menus.topOpen() else nil
			logDrop("menu-open", if type(top) == "string" then top else "a panel is open")
			return
		end
		local req = getRemote("AbilityActivateRequest")
		if not req then
			logDrop("no-remote", "AbilityActivateRequest missing")
			return
		end
		local loadout: any = nil
		pcall(function() loadout = DataController:Get("EquippedAbilities") end)
		local equipped: any = if type(loadout) == "table" then loadout[slot] else nil
		if type(loadout) ~= "table" and slot == 1 then
			-- Legacy single-equip only while the profile hasn't produced the array at all; with a live
			-- array an empty slot is empty, not "read the old single" (stale-slot-1 casts).
			pcall(function() equipped = DataController:Get("EquippedAbility") end)
		end
		if type(equipped) ~= "string" or #equipped == 0 then
			logDrop("empty-slot", string.format("slot %d has no ability", slot))
			return
		end
		if not AbilityConfigs.exists(equipped) then
			warn(string.format("[AbilityClient] unknown abilityId %q in catalog", equipped))
			return
		end
		local blocked = CastGate.blocked(localPlayer, MatchScene.findByOwner(localPlayer.UserId))
		if blocked then
			-- The server would answer this press with the same word a round trip later; say it here so
			-- the card squashes on the frame the key went down.
			logDrop(blocked, equipped)
			local hudOk, hud = pcall(Import, "AbilitySlots")
			if hudOk and hud then
				hud.deny(equipped, nil)
			end
			return
		end
		if os.clock() < (cdEndsAt[equipped] or 0) then
			-- still cooling down locally; drop the press instead of flooding the server
			local remain = cdEndsAt[equipped] - os.clock()
			logDrop("local-cooldown", string.format("%s, %.1fs left", equipped, remain))
			-- Dropped here means no AbilityActivateResult answers it, so a keyed press was silent and
			-- still. Lazily imported for the same reason MenuManager above is: kart input must not take a
			-- hard dependency on the HUD, which isn't mounted in every place.
			local hudOk, hud = pcall(Import, "AbilitySlots")
			if hudOk and hud then
				hud.deny(equipped, remain)
			end
			return
		end
		local act = captureAct(state)
		lastActByAbility[equipped] = act
		local cfg = AbilityConfigs.get(equipped)
		local predicted = AbilityPredict.eligible(cfg)
		local castId = AbilityPredict.begin(equipped, predicted)
		if predicted then
			-- Booked from the catalog so a mashed key is dropped here; the server's number replaces it
			-- when the verdict lands, and only ever downward under an admin cooldown scale.
			cdEndsAt[equipped] = os.clock() + AbilityPredict.localCooldown(cfg)
			AbilityPredict.playSelf(equipped, act, state)
			relayPendingAnim(state)
		end
		req:FireServer(equipped, act, castId)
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
		table.insert(conns, result.OnClientEvent:Connect(function(success, abilityId, reason, cdRemaining, castId)
			local wasPredicted = AbilityPredict.wasPredicted(castId)
			AbilityPredict.resolve(castId)
			if not success then
				-- A predicted cast the server threw out. Nothing to unwind — its VFX is already playing
				-- and its cooldown was never real — but the slot has to go ready again or the press is
				-- punished for the server's refusal.
				if wasPredicted and type(abilityId) == "string" then
					cdEndsAt[abilityId] = nil
				end
				local why = if type(reason) == "string" then reason else "unknown"
				local told = BLOCKED_REASON[why]
				if told then
					local blocked = AbilityConfigs.get(abilityId)
					Notice.fail(told, { icon = (blocked and blocked.Image) or IconConfig.ABILITY })
					-- Named in the log too, so a silent "my abilities stopped working" is always
					-- traceable to the gate that said no. Only the blocked class: cooldown and
					-- no-target fire on ordinary presses and would bury the log.
					warn(string.format("[AbilityClient] %s refused: %s", tostring(abilityId), why))
				end
				return
			end
			local cfg = AbilityConfigs.get(abilityId)
			if not cfg then
				warn(string.format("[AbilityClient] result success but catalog miss: %s", tostring(abilityId)))
				return
			end
			-- Start the local cooldown gate from the server's actual remaining time.
			cdEndsAt[abilityId] = os.clock() + (tonumber(cdRemaining) or cfg.Cooldown)
			if wasPredicted then
				return
			end
			if cfg.Apply then
				-- pcall so one bad Apply doesn't strand the listener.
				local act = lastActByAbility[abilityId] or NEUTRAL_ACT
				local ok, err = pcall(cfg.Apply, state, act)
				if not ok then
					warn(string.format("[AbilityClient] Apply for %s errored: %s", abilityId, tostring(err)))
				end
				relayPendingAnim(state)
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
			local d = tonumber(dur) or 0
			-- A RELEASE (0) has to clear it. This gate only ever extended, so a tutorial hold that was
			-- later handed back left the KEY dead while the card, the server and the HUD all agreed the
			-- ability was ready — the press was dropped here, before the server ever heard it, and the
			-- only trace was a logDrop. Same value the server gates on, so the two cannot disagree.
			if d > 0 then
				cdEndsAt[abilityId] = os.clock() + d
			else
				cdEndsAt[abilityId] = nil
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
		relayPendingAnim(state)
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
