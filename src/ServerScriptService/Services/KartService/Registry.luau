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

return KartRegistry
