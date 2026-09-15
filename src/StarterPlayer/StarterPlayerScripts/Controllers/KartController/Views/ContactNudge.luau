--!strict
--@title: ContactNudge
--[[@description:
	Predicts the OTHER kart's reaction to a bump this client resolved, once per contact episode. Our own
	kart reacts the tick it touches, but the kart we hit is drawn a network round trip late, so its shove
	and tip would land visibly after the contact. RemoteKartView draws the eased, fading offset.
]]

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local ChassisTilt = Import("ChassisTilt")

local ContactNudge = {}

local STUDS_PER_CLOSING = 0.06
local MAX_STUDS = 3.5
-- Eased in, never a jump: the offset rises over RISE_TAU and fades over DECAY_TAU (~the reply's travel time).
local RISE_TAU = 0.035
local DECAY_TAU = 0.3
local LIFETIME = 1.2
-- A server tilt stamp for a kart we already tipped locally is the same shove arriving late.
local PREDICTED_TIP_WINDOW = 0.8

type Nudge = { dirX: number, dirZ: number, studs: number, at: number, kx: number, kz: number, kAt: number, kSeconds: number }

local nudges: { [Model]: Nudge } = setmetatable({}, { __mode = "k" }) :: any
local tippedAt: { [Model]: number } = setmetatable({}, { __mode = "k" }) :: any

function ContactNudge.begin(model: Model, dirX: number, dirZ: number, closing: number, share: number)
	local studs = math.min(closing * STUDS_PER_CLOSING, MAX_STUDS) * math.clamp(share, 0, 1)
	if studs <= 0 then
		return
	end
	local nudge = nudges[model]
	if nudge then
		nudge.dirX, nudge.dirZ, nudge.studs, nudge.at = dirX, dirZ, studs, os.clock()
	else
		nudges[model] = { dirX = dirX, dirZ = dirZ, studs = studs, at = os.clock(), kx = 0, kz = 0, kAt = 0, kSeconds = 1 }
	end
end

-- The server's knock (KartHealthService, Effects.shove) predicted on the kart we hit: eased in over the same
-- window, then faded as its real pose, a round trip late, carries the same offset.
function ContactNudge.knock(model: Model, x: number, z: number, seconds: number)
	local nudge = nudges[model]
	if not nudge then
		nudge = { dirX = 0, dirZ = 0, studs = 0, at = 0, kx = 0, kz = 0, kAt = 0, kSeconds = 1 }
		nudges[model] = nudge
	end
	nudge.kx, nudge.kz, nudge.kAt, nudge.kSeconds = x, z, os.clock(), math.max(seconds, 1e-3)
end

function ContactNudge.tip(model: Model, dir: Vector3, amount: number)
	tippedAt[model] = os.clock()
	ChassisTilt.tip(model, dir, amount)
end

function ContactNudge.recentlyTipped(model: Model): boolean
	local at = tippedAt[model]
	return at ~= nil and os.clock() - at < PREDICTED_TIP_WINDOW
end

-- This frame's offset; zero (and forgotten) once it has faded out.
function ContactNudge.take(model: Model, _dt: number): Vector3
	local nudge = nudges[model]
	if not nudge then
		return Vector3.zero
	end
	local clock = os.clock()
	local t = clock - nudge.at
	local kt = clock - nudge.kAt
	if t > LIFETIME and kt > LIFETIME + nudge.kSeconds then
		nudges[model] = nil
		return Vector3.zero
	end
	local amount = if t > LIFETIME then 0 else nudge.studs * (1 - math.exp(-t / RISE_TAU)) * math.exp(-t / DECAY_TAU)
	local share = math.min(kt / nudge.kSeconds, 1)
	local k = (1 - (1 - share) * (1 - share)) * math.exp(-math.max(kt - nudge.kSeconds, 0) / DECAY_TAU)
	return Vector3.new(nudge.dirX * amount + nudge.kx * k, 0, nudge.dirZ * amount + nudge.kz * k)
end

return ContactNudge
