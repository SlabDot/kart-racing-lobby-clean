--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: PoseBatcher
--@description: Holds the newest pose of every kart and sends them out together, one packet per match,
-- a few times a second. Senders should hand over every pose and let this decide when to send.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Net = script:FindFirstAncestor("Net")

local Blink = require(ReplicatedStorage.Net)
local MathUtil = require(ReplicatedStorage.Scripts.Kart.Util.MathUtil)
local NetSettings = require(Net.NetSettings)
local PoseRelevance = require(script.Parent.PoseRelevance)

local U8_MAX = 255
local U32_MAX = 4294967295
local EPOCH_ATTR = "Kart_PoseEpoch"

-- The client reads these bits back in Views/RemoteKartNet, so change both files together.
local F_COLLIDED = 1
local F_DRIFT_TIER = 2 -- bits 1-3
local F_DRIFT = 16
local F_ONGROUND = 32
local F_BOOST = 64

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
	recvT: number,
}

local pending: { [string]: { [number]: Entry } } = {}
local started = false

local PoseBatcher = {}

-- Batch times count milliseconds from this moment. Clients get it too, so they can work out their ping.
PoseBatcher.EPOCH = workspace:GetServerTimeNow()
workspace:SetAttribute(EPOCH_ATTR, PoseBatcher.EPOCH)

local function toMs(seconds: number, max: number): number
	return math.clamp(math.round(seconds * 1000), 0, max)
end

local function packFlags(entry: Entry): number
	return (if entry.collided then F_COLLIDED else 0)
		+ entry.driftTier * F_DRIFT_TIER
		+ (if entry.drift then F_DRIFT else 0)
		+ (if entry.onGround then F_ONGROUND else 0)
		+ (if entry.boost then F_BOOST else 0)
end

local function packPoses(slots: { [number]: Entry }, now: number): { any }
	local poses = {}
	for _, entry in slots do
		table.insert(poses, {
			Slot = entry.slot,
			PosX = entry.px,
			PosY = entry.py,
			PosZ = entry.pz,
			VelX = entry.vx,
			VelY = entry.vy,
			VelZ = entry.vz,
			Yaw = MathUtil.encodeYaw(entry.yaw),
			Flags = packFlags(entry),
			DTime = toMs(now - entry.recvT, U8_MAX),
		})
	end
	return poses
end

local function send(matchId: string, batch: any)
	local recipients = PoseRelevance.recipients(matchId)
	if recipients == nil then
		Blink.KartPoseBroadcast.FireAll(batch)
	elseif #recipients > 0 then
		Blink.KartPoseBroadcast.FireList(recipients, batch)
	end
end

local function flush()
	if next(pending) == nil then
		return
	end
	local now = workspace:GetServerTimeNow()
	local base = toMs(now - PoseBatcher.EPOCH, U32_MAX)
	for matchId, slots in pending do
		local poses = packPoses(slots, now)
		pending[matchId] = nil
		if #poses > 0 then
			send(matchId, { Base = base, Poses = poses })
		end
	end
end

function PoseBatcher.enqueue(matchId: string, entry: Entry)
	local layer = pending[matchId]
	if not layer then
		layer = {}
		pending[matchId] = layer
	end
	layer[entry.slot] = entry
end

-- A newer pose replaces an older one, so a one-off event like a crash could get lost.
-- While this is true, senders should copy the event onto the next pose too.
function PoseBatcher.isPending(matchId: string, slot: number): boolean
	local layer = pending[matchId]
	return layer ~= nil and layer[slot] ~= nil
end

function PoseBatcher.start()
	if started then
		return
	end
	started = true

	local accumulated = 0
	RunService.Heartbeat:Connect(function(dt)
		local interval = 1 / NetSettings.poseHz()
		accumulated += dt
		if accumulated < interval then
			return
		end
		-- Keep the leftover time, but never more than one interval, so a lag spike can't send twice in a row.
		accumulated = if accumulated - interval < interval then accumulated - interval else 0
		flush()
	end)
end

return PoseBatcher
