--!strict
--@title: CollisionVFX
--@author: wharkk
--@date: 05/19/26
--[[@description:
	Kart-vs-kart impact burst. Client-side, snapshot-driven.

	Reads CollidedThisTick from each KartSnapshot in a batch. Walls
	set a separate wallHitFlag in the integrator and never reach this
	flag, so any positive entry here is a kart-on-kart contact at the
	tick the impulse fired server-side.

	Pairing: every two collided karts within PAIR_MAX_DIST form a
	pair, deduped by unordered (minId_maxId) key. Chains (A-B and
	B-C in one tick) fire both pairs independently with their own
	cooldowns. A kart can appear in multiple pairs per batch.

	Pool: POOL_SIZE pre-cloned Collision Parts live with Parent =
	nil until a fire. On fire the slot is CFramed to the impact
	midpoint, parented to workspace.VFX, EmitAll'd, and scheduled
	for re-parent-to-nil after the longest particle Lifetime in the
	template (plus a small buffer). A per-slot generation counter
	makes the delayed re-parent a no-op when the slot has already
	been re-fired, so back-to-back uses never cut off a live burst.

	No server work, no replication. Visual only.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local POOL_SIZE = 12
local PAIR_MAX_DIST = 8
local PAIR_COOLDOWN = 0.15
local UNPARENT_BUFFER = 0.1

local TEMPLATE = ReplicatedStorage:WaitForChild("Assets"):WaitForChild("VFX"):WaitForChild("Collision") :: BasePart

local function computeMaxLifetime(template: Instance): number
	local maxLT = 0
	for _, emitter in template:QueryDescendants("ParticleEmitter") do
		local lt = (emitter :: ParticleEmitter).Lifetime.Max
		if lt > maxLT then maxLT = lt end
	end
	return maxLT
end

local MAX_LIFETIME = computeMaxLifetime(TEMPLATE)

local function emitAll(parent: Instance)
	for _, emitter: ParticleEmitter in parent:QueryDescendants("ParticleEmitter") do
		emitter:Emit(emitter:GetAttribute("EmitCount"))
	end
end

type Slot = {
	part: BasePart,
	gen: number,
}

export type Handle = {
	onSnapshotBatch: (payload: any) -> (),
	onKartDetached: (ownerUserId: number) -> (),
	detach: () -> (),
}

local CollisionVFX = {}

function CollisionVFX.attach(): Handle
	local vfxFolder: Folder
	local existing = Workspace:FindFirstChild("VFX")
	if existing and existing:IsA("Folder") then
		vfxFolder = existing
	else
		vfxFolder = Instance.new("Folder")
		vfxFolder.Name = "VFX"
		vfxFolder.Parent = Workspace
	end

	local slots: { Slot } = {}
	for _ = 1, POOL_SIZE do
		local clone = TEMPLATE:Clone()
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
		clone.Parent = nil
		table.insert(slots, { part = clone, gen = 0 })
	end

	local ringIndex = 1
	local pairCooldowns: { [string]: number } = {}
	local destroyed = false

	local function fireAt(impactPos: Vector3)
		local slot = slots[ringIndex]
		ringIndex = ringIndex % POOL_SIZE + 1
		slot.gen += 1
		local g = slot.gen
		slot.part.CFrame = CFrame.new(impactPos)
		slot.part.Parent = vfxFolder
		emitAll(slot.part)
		task.delay(MAX_LIFETIME + UNPARENT_BUFFER, function()
			if destroyed then return end
			if slot.gen ~= g then return end
			slot.part.Parent = nil
		end)
	end

	local function onSnapshotBatch(payload)
		if destroyed then return end
		local collided: { { id: number, pos: Vector3 } } = {}
		for _, batchEntry in payload.Entries do
			if batchEntry.Snap.CollidedThisTick then
				table.insert(collided, {
					id = batchEntry.OwnerUserId,
					pos = batchEntry.Snap.Position,
				})
			end
		end
		if #collided < 2 then return end

		local now = os.clock()
		local seen: { [string]: boolean } = {}
		for i = 1, #collided do
			local a = collided[i]
			for j = i + 1, #collided do
				local b = collided[j]
				if (a.pos - b.pos).Magnitude > PAIR_MAX_DIST then continue end
				local lo = math.min(a.id, b.id)
				local hi = math.max(a.id, b.id)
				local key = lo .. "_" .. hi
				if seen[key] then continue end
				seen[key] = true
				local last = pairCooldowns[key]
				if last ~= nil and now - last < PAIR_COOLDOWN then continue end
				pairCooldowns[key] = now
				fireAt((a.pos + b.pos) * 0.5)
			end
		end
	end

	local function onKartDetached(ownerUserId: number)
		local prefix = tostring(ownerUserId) .. "_"
		local suffix = "_" .. tostring(ownerUserId)
		for key in pairCooldowns do
			if string.sub(key, 1, #prefix) == prefix or string.sub(key, -#suffix) == suffix then
				pairCooldowns[key] = nil
			end
		end
	end

	local function detach()
		if destroyed then return end
		destroyed = true
		for _, slot in slots do
			slot.part:Destroy()
		end
		table.clear(slots)
		table.clear(pairCooldowns)
	end

	return {
		onSnapshotBatch = onSnapshotBatch,
		onKartDetached = onKartDetached,
		detach = detach,
	}
end

return CollisionVFX
