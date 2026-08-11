--!strict
--@title: KartPoseCache
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Client-local pose handoff from the kart views to the contact resolver.

	This channel used to be five SetAttribute calls per kart per FRAME (Snap*) -- a property
	write, a string hash and a changed-signal fan-out each, on data that never leaves this
	client. A table write does the same job for nothing.

	The Snap* attributes still exist and still win when they are fresher: the SERVER writes
	them on a respawn/unstuck retarget, and that is a fact this cache cannot know.
]]

export type Pose = {
	pos: Vector3,
	yaw: number,
	vel: Vector3,
	yawRate: number,
	-- Server clock (GetServerTimeNow), so it compares directly against SnapTimestamp.
	t: number,
}

local KartPoseCache = {}

-- Weak keys, so a destroyed kart drops out without every view having to remember to clear it.
local byModel: { [Model]: Pose } = (setmetatable({}, { __mode = "k" }) :: any)

-- One shared server-clock read per frame slice. Every kart's render bind wants this stamp, and
-- GetServerTimeNow is a service call -- N karts x 60Hz of it was most of what publishing cost.
-- Staleness is bounded by CLOCK_SLICE against consumers whose freshness window is 0.25s.
local CLOCK_SLICE = 1 / 240
local cachedNow = 0
local cachedAt = -math.huge

function KartPoseCache.serverNow(): number
	local c = os.clock()
	if c - cachedAt >= CLOCK_SLICE then
		cachedAt = c
		cachedNow = workspace:GetServerTimeNow()
	end
	return cachedNow
end

-- The per-model record is reused, so a publishing view allocates nothing per frame.
function KartPoseCache.publish(model: Model, pos: Vector3, yaw: number, vel: Vector3, yawRate: number, t: number)
	local p = byModel[model]
	if p then
		p.pos = pos
		p.yaw = yaw
		p.vel = vel
		p.yawRate = yawRate
		p.t = t
	else
		byModel[model] = { pos = pos, yaw = yaw, vel = vel, yawRate = yawRate, t = t }
	end
end

function KartPoseCache.get(model: Model): Pose?
	return byModel[model]
end

function KartPoseCache.clear(model: Model)
	byModel[model] = nil
end

return KartPoseCache
