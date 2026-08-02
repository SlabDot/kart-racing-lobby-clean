--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: KartRegistry
--[[@description:
	Single source of truth for live server-side kart position/state. Every kart (human and
	bot) registers here at spawn and unregisters at destroy; lap/checkpoint, water, and any
	server system read `inst.state` through this instead of the physical Body -- the server
	no longer moves the Body, so its CFrame is stale. Indexed by userId and by Model.
]]

local KartRegistry = {}

local byUserId: { [number]: any } = {}
local byModel: { [Instance]: any } = {}

function KartRegistry.register(inst: any)
	if not inst or not inst.kartModel then return end
	byModel[inst.kartModel] = inst
	if typeof(inst.ownerUserId) == "number" then
		byUserId[inst.ownerUserId] = inst
	end
end

function KartRegistry.unregister(inst: any)
	if not inst then return end
	if inst.kartModel then
		byModel[inst.kartModel] = nil
	end
	local uid = inst.ownerUserId
	if typeof(uid) == "number" and byUserId[uid] == inst then
		byUserId[uid] = nil
	end
end

function KartRegistry.instByUserId(userId: number): any?
	return byUserId[userId]
end

function KartRegistry.instByModel(model: Instance): any?
	return byModel[model]
end

-- Live authoritative world position (the pose stream / bot sim keeps inst.state current).
function KartRegistry.positionByUserId(userId: number): Vector3?
	local inst = byUserId[userId]
	return if inst and inst.state then inst.state.position else nil
end

function KartRegistry.positionByModel(model: Instance): Vector3?
	local inst = byModel[model]
	return if inst and inst.state then inst.state.position else nil
end

function KartRegistry.stateByModel(model: Instance): any?
	local inst = byModel[model]
	return if inst then inst.state else nil
end

-- Live forward speed (studs/sec, signed) -- server side, since Speed is no longer replicated.
function KartRegistry.velocityByModel(model: Instance): number?
	local inst = byModel[model]
	return if inst and inst.state then inst.state.velocity else nil
end

-- Headroom over a kart's own BaseTopSpeed covering every bonus that legally stacks on it: coins
-- (1.15x), surface speedMult, drift-release (+13), NitroBoost (+30), sustain, catch-up, ability
-- multipliers. 2.0 clears all of that at once, which is the right size: these gates exist to catch
-- 200x, not 1.1x, and the lap cap makes a small overshoot worth nothing anyway.
local SPEED_HEADROOM = 2.0
local FALLBACK_TOP_SPEED = 140

-- The fastest a kart could plausibly be travelling. BOTH anti-cheat gates (the pose budget in
-- Net/PoseGuard and the lap-progress cap in LapTracker) bound against this one number rather than
-- each inventing their own, so they can never disagree about what "too fast" means.
-- See docs/anticheat.md.
function KartRegistry.plausibleTopSpeed(userId: number): number
	local inst = byUserId[userId]
	local base = inst and inst.stats and inst.stats.BaseTopSpeed
	return (if typeof(base) == "number" and base > 0 then base else FALLBACK_TOP_SPEED) * SPEED_HEADROOM
end

return KartRegistry
