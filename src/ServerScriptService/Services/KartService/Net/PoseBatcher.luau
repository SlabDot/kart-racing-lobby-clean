--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: PoseBatcher
--[[@description:
	Aggregates every kart's latest pose per match layer and flushes ONE packed KartPoseBatch per
	layer at REBROADCAST_HZ, instead of firing a separate event per kart per tick. Wins:
	  - bulk: one event id + one shared Base timestamp for the whole grid, not per kart
	  - rate: rebroadcast is decoupled from the upload the server needs for anti-cheat/laps,
	    and it caps the every-frame training-dummy stream to the flush rate for free
	  - latest-wins: multiple uploads between flushes collapse to the newest pose per kart
	Callers (Inbound for humans, BotDriver for bots) just enqueue; culling + gating stay at the
	call site (they decide WHICH poses enter). Kart_PoseHz overrides the flush rate live.

	ENQUEUE FREELY — DO NOT PRE-THROTTLE. A sender that can produce poses faster than the flush should
	hand over its freshest one every frame and let latest-wins discard the rest. A second rate limiter
	at the call site does not save bandwidth (this one already caps the wire) and it BEATS against the
	flush: whichever pose happens to be pending when the flush comes round is sometimes one frame old
	and sometimes two, so the delivered stream is ragged even though both rates are constant. A viewer
	cannot undo that. Two consequences for senders:
	  - stamp `recvT` with the instant the pose DESCRIBES, not the instant you enqueued it
	  - EVENT flags (collided) must be ORed forward while isPending() says the last pose is still here
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Net = require(ReplicatedStorage:WaitForChild("Net"))
local MathUtil = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Kart"):WaitForChild("Util"):WaitForChild("MathUtil"))
local PoseRelevance = require(script.Parent:WaitForChild("PoseRelevance"))

-- MUST be STRICTLY BELOW the upload rate -- senders outrun this and latest-wins collapses them, which
-- is the whole point of the enqueue-freely rule above. Two things go wrong otherwise:
--   flushing SLOWER than the upload downsamples, aliasing into irregular 50/100ms snapshot gaps --
--   invisible on the ground but, across a ballistic arc, linear interpolation cuts the 100ms chord and
--   the kart visibly snaps to the arc each gap;
--   flushing at EXACTLY the upload rate is worse, and it shipped: two independent 30Hz clocks beat, so
--   some intervals caught two uploads (one thrown away) and some caught none, leaving 66ms holes in ONE
--   kart's stream while the batch cadence stayed perfectly regular. That is why bots (which enqueue
--   every server frame) looked smooth and players did not. Drivers upload at the sim rate now.
-- The bandwidth win is the PACKING (23B->12B) + bulk header, not the downsampling.
local DEFAULT_HZ = 30
local HZ_ATTR = "Kart_PoseHz"
local U32_MAX = 4294967295

export type Entry = {
	slot: number,
	px: number,
	py: number,
	pz: number,
	vx: number,
	vy: number,
	vz: number,
	yaw: number,
	collided: boolean,
	driftTier: number,
	drift: boolean,
	onGround: boolean,
	boost: boolean,
	recvT: number, -- workspace:GetServerTimeNow() at enqueue
}

-- Flags is a u8 and only bits 0-2 were spoken for, so the three cosmetic bools ride here rather than
-- as replicated attributes. They used to be SetAttribute'd behind the Kart_ReplicateAttrs debug gate
-- — which meant switching that gate off silently killed every remote kart's nitro flames, drift jet
-- and jump flip, because a missing OnGround attribute reads as "grounded" and gates the trick off.
-- Same reasoning that already moved Speed and DriftTier off attributes: cosmetics belong on the
-- match-culled stream that carries the pose they decorate.
-- Flags is a u8. The tier owns THREE bits (0..7), not two: at two bits a tier-4 drift packed as 8,
-- which is exactly the old F_DRIFT bit -- it arrived as "tier 0, drifting" and the mini-turbo
-- vanished on every screen but the driver's. Decoded in Views/RemoteKartNet; the two must move
-- together.
local F_COLLIDED = 1 -- bit 0
local F_DRIFT_TIER = 2 -- bits 1-3 (tier 0..7)
local F_DRIFT = 16 -- bit 4
local F_ONGROUND = 32 -- bit 5
local F_BOOST = 64 -- bit 6

local PoseBatcher = {}

-- matchId ("" = free-roam) -> slot -> latest entry. Latest-wins overwrite; drained each flush.
local pending: { [string]: { [number]: Entry } } = {}

function PoseBatcher.enqueue(matchId: string, entry: Entry)
	local layer = pending[matchId]
	if not layer then
		layer = {}
		pending[matchId] = layer
	end
	layer[entry.slot] = entry
end

-- True if this slot has a pose queued that has NOT been flushed yet. Latest-wins is right for state
-- (position, drift, boost: the newest value is the truth) and wrong for an EVENT: a `collided` that
-- lands on a pose which is then overwritten before the flush never reaches anyone. A sender that
-- enqueues faster than the flush asks this and ORs its event flags forward while its last pose is
-- still sitting here.
function PoseBatcher.isPending(matchId: string, slot: number): boolean
	local layer = pending[matchId]
	return layer ~= nil and layer[slot] ~= nil
end

local function flush()
	if next(pending) == nil then return end
	local nowServer = workspace:GetServerTimeNow()
	local base = math.clamp(math.round((nowServer - PoseRelevance.EPOCH) * 1000), 0, U32_MAX)

	for matchId, slots in pending do
		local poses = {}
		for _, e in slots do
			-- ms this pose predates the batch (bounded by the flush interval, so u8 is ample).
			local dtime = math.clamp(math.round((nowServer - e.recvT) * 1000), 0, 255)
			poses[#poses + 1] = {
				Slot = e.slot,
				PosX = e.px,
				PosY = e.py,
				PosZ = e.pz,
				VelX = e.vx,
				VelY = e.vy,
				VelZ = e.vz,
				Yaw = MathUtil.encodeYaw(e.yaw),
				Flags = (if e.collided then F_COLLIDED else 0)
					+ e.driftTier * F_DRIFT_TIER
					+ (if e.drift then F_DRIFT else 0)
					+ (if e.onGround then F_ONGROUND else 0)
					+ (if e.boost then F_BOOST else 0),
				DTime = dtime,
			}
		end
		pending[matchId] = nil

		if #poses > 0 then
			local batch = { Base = base, Poses = poses }
			-- nil = free-roam -> everyone renders it (own slot dropped client-side); a match layer ->
			-- only that layer's clients. Sender is in the match list but drops its own slot on arrival,
			-- so a shared batch needs no per-recipient filtering.
			local recipients = PoseRelevance.recipients(matchId)
			if recipients == nil then
				Net.KartPoseBroadcast.FireAll(batch)
			elseif #recipients > 0 then
				Net.KartPoseBroadcast.FireList(recipients, batch)
			end
		end
	end
end

local started = false
function PoseBatcher.start()
	if started then return end
	started = true
	local acc = 0
	local interval = 1 / DEFAULT_HZ
	local function readHz()
		local hz = workspace:GetAttribute(HZ_ATTR)
		interval = 1 / (if typeof(hz) == "number" and hz > 0 then hz else DEFAULT_HZ)
	end
	readHz()
	workspace:GetAttributeChangedSignal(HZ_ATTR):Connect(readHz)

	RunService.Heartbeat:Connect(function(dt)
		acc += dt
		if acc < interval then return end
		-- Carry the remainder (phase-preserving cadence, not reset-to-0 which drifts by up to a frame),
		-- but never bank more than one interval so a frame-time spike can't cause a flush burst.
		acc = if acc - interval < interval then acc - interval else 0
		flush()
	end)
end

return PoseBatcher
