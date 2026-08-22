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

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local AbilityConfigs = Import("Scripts/Abilities")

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
	return (tonumber(cfg.Cooldown) or 0) + math.round(active * 0.5)
end

-- The self half. `state` is the driver's KartState when the press came from the driving loop, and
-- absent when it came from a HUD tap — where the keyboard path owns Apply.
function AbilityPredict.playSelf(abilityId: string, act: any, state: any?)
	local cfg = AbilityConfigs.get(abilityId)
	if not cfg then return end
	if state and cfg.Apply then
		local ok, err = pcall(cfg.Apply, state, act)
		if not ok then
			warn(string.format("[AbilityPredict] Apply for %s errored: %s", abilityId, tostring(err)))
		end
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
end

return AbilityPredict
