--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: AbilityPredict
--[[@description:
	Splits a cast in two. The SELF half — the caster's sound, VFX, camera, card and driver physics —
	runs the frame the key goes down, because none of it is authority: the kart sim is already
	driver-authoritative and OnActivated is a cosmetic multicast. The WORLD half (victims, status,
	the cooldown ledger, everyone else's copy) still waits for the server and is unchanged.

	Every press carries a castId. The server echoes it on the caster's own AbilityActivated, which
	the caster drops as an echo of what it already played.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local AbilityConfigs = Import("Scripts/Abilities")
local Predicted = Import("Scripts/Kart/Util/Predicted")
local RemoteKartView = Import("RemoteKartView")

local AbilityPredict = {}

local player = Players.LocalPlayer

-- Everything predicts. An ability that RESOLVES A VICTIM asks its own CanActivate here first, against
-- the world the client is rendering — which is the same instant the server rewinds the cast to, so
-- the two agree on a target far more often than the raw latency suggests (see KartRegistry.
-- MAX_REWIND). A local "no target" skips the prediction but still sends: the server sees a world this
-- client does not, and it may well find one.
--
-- The cost of being wrong is that the caster watches their own cast land on a kart the server picked
-- differently, or on nobody. That is accepted — a visible cast that occasionally mis-resolves beats a
-- cast that reliably does nothing for a third of a second. `Predict = false` opts one out by hand.
function AbilityPredict.eligible(cfg: any): boolean
	if not Predicted.enabled() then return false end
	if not cfg or cfg.Predict == false then return false end
	if not cfg.CanActivate then return true end
	local ok, allowed = pcall(cfg.CanActivate, (player :: Player).UserId)
	return ok and allowed == true
end

type Cast = { abilityId: string, predicted: boolean, echoed: boolean, at: number }

local nextId = 0
local casts: { [number]: Cast } = {}
-- Only ever a handful are live at once (one round trip's worth of presses); the cap is a leak guard,
-- not a policy.
local KEEP = 32

-- How long a press may veil its card while waiting on a verdict. Generous: the verdict clears it
-- long before this, and the ceiling only matters when a reply never comes at all.
local PENDING_MAX = 4

local function reap()
	if nextId <= KEEP then return end
	casts[nextId - KEEP] = nil
end

function AbilityPredict.begin(abilityId: string, predicted: boolean): number
	nextId += 1
	casts[nextId] = { abilityId = abilityId, predicted = predicted, echoed = false, at = os.clock() }
	reap()
	return nextId
end

function AbilityPredict.wasPredicted(castId: any): boolean
	local c = if type(castId) == "number" then casts[castId] else nil
	return c ~= nil and c.predicted
end

-- The server has spoken about this press, so the local veil steps aside: on success the kart
-- attribute now carries the real cooldown, and on refusal there is none. The record itself is kept
-- (the echo may still be in flight behind the verdict).
function AbilityPredict.resolve(castId: any)
	local c = if type(castId) == "number" then casts[castId] else nil
	if c then
		c.at = -math.huge
	end
end

-- True once, for the caster's own copy of a cast this machine already played.
function AbilityPredict.isEcho(ownerId: number, castId: any): boolean
	if not player or ownerId ~= player.UserId then return false end
	local c = if type(castId) == "number" then casts[castId] else nil
	if not c or not c.predicted or c.echoed then return false end
	c.echoed = true
	return true
end

-- "A press for this ability is still in the air." Read by the HUD so the card veils on the press
-- rather than on the reply.
function AbilityPredict.inAir(abilityId: string?): boolean
	if not abilityId then return false end
	local now = os.clock()
	for i = math.max(nextId - KEEP + 1, 1), nextId do
		local c = casts[i]
		if c and c.abilityId == abilityId and now - c.at < PENDING_MAX then
			return true
		end
	end
	return false
end

-- How long this cast is off the table, predicted from the catalog. Mirrors AbilityService's
-- ACTIVE_SHARE. The server's number replaces it the moment the verdict lands, so this only has to be
-- right enough to drop a mashed key.
function AbilityPredict.localCooldown(cfg: any): number
	local active = tonumber(cfg.ActiveSeconds) or 0
	local share = tonumber(cfg.ActiveShare) or 0.5
	return (tonumber(cfg.Cooldown) or 0) + math.round(active * share)
end

-- Held while activating for an ability's "charged" variant.
local ABILITY_MODIFIER_KEY = Enum.KeyCode.LeftAlt

-- ActivationContext ("act"): snapshot of how the ability was cast (modifier + kart state) at the
-- press, replayed into Apply so abilities can pick a context variant. Server sanitizes it; affects
-- branch only, not security.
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
AbilityPredict.NEUTRAL_ACT = NEUTRAL_ACT

-- The instant this cast was aimed at, on the shared server clock: opponents are drawn a render delay
-- in the past, so that -- not "now" -- is the world the player was pointing at. The server clamps it
-- and rewinds targeting to match. Unlike the rest of the act this DOES affect who gets hit, but it
-- only names an instant: the positions come from the server's own pose history, and the clamp bounds
-- how far back a cast can reach. See docs/anticheat.md.
local function aimTimeNow(): number
	return workspace:GetServerTimeNow() - RemoteKartView.renderDelay()
end

-- The driving loop's KartState. A press can arrive from a surface that has none of its own -- a
-- touch card is the whole mobile cast path -- and without this a tapped cast got its cosmetics and
-- nothing else: playSelf skipped Apply for want of a state, and the server's verdict skipped it too,
-- as an echo of a prediction that had already "happened".
local boundState: any = nil

function AbilityPredict.bindState(state: any?)
	boundState = state
end

-- Falls back to the bound state so a tapped cast carries the context a keyed one does: the airborne
-- / drift / tier variants an ability branches on come from the kart, not from the surface pressed.
function AbilityPredict.captureAct(state: any?): ActivationContext
	local live = state or boundState
	if not live then
		local neutral = table.clone(NEUTRAL_ACT)
		neutral.aimTime = aimTimeNow()
		return neutral
	end
	local inp = live.input
	return {
		steer = if inp then (inp.steer or 0) else 0,
		throttle = if inp then inp.throttle == true else false,
		brake = if inp then inp.brake == true else false,
		drift = live.drift == true,
		shift = UserInputService:IsKeyDown(ABILITY_MODIFIER_KEY),
		airborne = live.onGround ~= true,
		grounded = live.onGround == true,
		justJumped = (live.onGround ~= true) and ((live.verticalVel or 0) > 0),
		driftTier = live.driftTier or 0,
		speed = math.abs(live.velocity or 0),
		boosting = (live.boostTimer or 0) > 0,
		yaw = live.yaw or 0,
		velDirAngle = live.velDirAngle or 0,
		aimTime = aimTimeNow(),
	}
end

-- A one-shot cosmetic anim an Apply staged, handed to the server so spectators replay it. Cleared so
-- it fires exactly once.
function AbilityPredict.relayAnim(state: any?)
	local pending = state and state.pendingAnim
	if not pending then return end
	state.pendingAnim = nil
	local relay = ReplicatedStorage:FindFirstChild("Events")
	relay = relay and relay:FindFirstChild("KartAnimRelay")
	if relay and relay:IsA("RemoteEvent") then
		relay:FireServer(pending)
	end
end

-- WHEN A PREDICTED CAST IS NEXT ALLOWED, per ability. The surfaces cannot own this between them: the
-- touch rack re-reads its cooldown off the kart attribute every frame, so for the whole round trip it
-- reads 0 and a mashed card fired again on every one of those frames -- and a predicted cast runs the
-- real driver-side Apply, so that was N boosts, not N sparkles. Booked here, at the one place that
-- decides to run Apply early, so every surface is gated by construction.
local predictedUntil: { [string]: number } = {}

-- A verdict that never came (rate-limited, or the kart view rebuilt under the listener) releases the
-- booking instead of holding the card for a whole cooldown the server never charged.
local function expireUnanswered(abilityId: string, now: number)
	for i = math.max(nextId - KEEP + 1, 1), nextId do
		local c = casts[i]
		if c and c.abilityId == abilityId and c.predicted and c.at ~= -math.huge and now - c.at >= PENDING_MAX then
			c.at = -math.huge
			predictedUntil[abilityId] = nil
		end
	end
end

function AbilityPredict.readyIn(abilityId: string?): number
	if not abilityId then return 0 end
	local now = os.clock()
	expireUnanswered(abilityId, now)
	return math.max(0, (predictedUntil[abilityId] or 0) - now)
end

-- The server has ruled on a cast this machine predicted: its number replaces the guess (it can only go
-- down, under an admin cooldown scale), and a refusal frees the slot the prediction had booked. Called
-- on the verdict rather than left to expire, so the two never disagree for a frame.
function AbilityPredict.settle(abilityId: string?, remaining: number?)
	if not abilityId then return end
	predictedUntil[abilityId] = if remaining and remaining > 0 then os.clock() + remaining else nil
end

-- The self half. `state` is the driver's KartState when the press came from the driving loop; a HUD
-- tap passes none and borrows the bound one. Returns false when the press was inside a predicted
-- cast's own cooldown -- the caller has already been told no by readyIn, this is the backstop.
function AbilityPredict.playSelf(abilityId: string, act: any, state: any?): boolean
	local cfg = AbilityConfigs.get(abilityId)
	if not cfg then return false end
	if AbilityPredict.readyIn(abilityId) > 0 then return false end
	predictedUntil[abilityId] = os.clock() + AbilityPredict.localCooldown(cfg)
	local live = state or boundState
	if live and cfg.Apply then
		local ok, err = pcall(cfg.Apply, live, act)
		if not ok then
			warn(string.format("[AbilityPredict] Apply for %s errored: %s", abilityId, tostring(err)))
		end
		AbilityPredict.relayAnim(live)
	end
	-- Both lazy to break a cycle: AbilityFX requires this module to drop the echo, and AbilitySlots
	-- to veil on the press.
	local fxOk, fx = pcall(require, script.Parent:WaitForChild("AbilityFX"))
	if fxOk and fx then
		fx.playFor((player :: Player).UserId, abilityId, act)
	end
	local hudOk, hud = pcall(Import, "AbilitySlots")
	if hudOk and hud then
		hud.confirm(abilityId)
	end
	return true
end

return AbilityPredict
