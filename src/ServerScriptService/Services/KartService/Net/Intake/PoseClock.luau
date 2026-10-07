--!strict
--@title: PoseClock
--@description: Works out when, in server time, a driver actually recorded each pose. Stamping poses on
-- arrival instead would pass network jitter on to everyone watching, and karts would stutter.

local OFFSET_LEAK = 0.002
local OFFSET_RESYNC = 1
local MAX_AGE = 0.2 -- this plus one send interval has to stay under 255 ms, the most a batch can store
local UPLINK_REFRESH = 1

type ClockedKart = {
	poseClockOffset: number?,
	poseClockAt: number?,
	uplinkTrip: number?,
	uplinkReadAt: number?,
	poseSampleLast: number?,
	poseSendLast: number?,
}

local PoseClock = {}

-- Remembers the fastest packet we've seen as the real delay, and only creeps back up to follow clock drift.
local function offsetEstimate(kart: ClockedKart, offset: number, now: number): number
	local previous = kart.poseClockOffset
	local estimate = offset
	if previous and offset >= previous and offset - previous <= OFFSET_RESYNC then
		local elapsed = math.max(now - (kart.poseClockAt or now), 0)
		estimate = math.min(offset, previous + OFFSET_LEAK * elapsed)
	end
	kart.poseClockOffset = estimate
	kart.poseClockAt = now
	return estimate
end

local function uplinkTrip(kart: ClockedKart, player: Player, now: number): number
	local cached = kart.uplinkTrip
	if cached and now - (kart.uplinkReadAt or -math.huge) < UPLINK_REFRESH then
		return cached
	end
	local trip = player:GetNetworkPing() * 0.5
	kart.uplinkTrip = trip
	kart.uplinkReadAt = now
	return trip
end

-- Call this once per packet; calling it twice would skew the estimate.
function PoseClock.sampleTime(kart: ClockedKart, player: Player, sendTime: number, now: number): number
	if sendTime ~= sendTime then
		return now
	end
	local sampled = sendTime + offsetEstimate(kart, now - sendTime, now) - uplinkTrip(kart, player, now)

	local lastSampled, lastSent = kart.poseSampleLast, kart.poseSendLast
	if lastSampled and lastSent and sendTime > lastSent then
		-- Clients throw away a pose that isn't newer than the last one, so never step backwards.
		sampled = math.max(sampled, lastSampled + (sendTime - lastSent) * 0.5)
	end
	sampled = math.clamp(sampled, now - MAX_AGE, now)

	kart.poseSampleLast, kart.poseSendLast = sampled, sendTime
	return sampled
end

return PoseClock
