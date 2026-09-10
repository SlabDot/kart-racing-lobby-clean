--!strict
--@title: MathUtil
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description: Tiny shared math helpers for the kart system. ]]

local MathUtil = {}

local TWO_PI = math.pi * 2

-- Broadcast pose position is sent as i16 offsets from a per-kart origin (its spawn), at
-- POSE_POS_SCALE units/stud. Range = ±(32767/SCALE) studs from origin; SCALE 2 -> ±16383 studs at a
-- 0.5-stud grid (imperceptible once the two endpoints are interpolated). The encoder CLAMPS, so a
-- kart beyond range degrades to the boundary instead of wrapping. Server encodes, spectator decodes
-- with the SAME origin (the kart's replicated PoseOrigin attribute) — keep the two in lockstep.
--
-- THE RANGE IS A MAP-SIZE LIMIT, and it must clear the LONGEST run a kart can make from its grid pad:
-- at SCALE 4 every kart on LongHallway (14,760 studs point to point) froze on every spectator's screen
-- 8,192 studs in, still streaming poses, while the server drove on. warnOnce below is why that took a
-- day to find rather than a minute.
local POSE_POS_SCALE = 2

local clampWarned = false

function MathUtil.encodePoseOffset(worldPos: Vector3, origin: Vector3): (number, number, number)
	local s = POSE_POS_SCALE
	local x, y, z = (worldPos.X - origin.X) * s, (worldPos.Y - origin.Y) * s, (worldPos.Z - origin.Z) * s
	if not clampWarned and (math.abs(x) > 32767 or math.abs(y) > 32767 or math.abs(z) > 32767) then
		clampWarned = true
		warn(string.format(
			"[MathUtil] pose position CLAMPED: %.0f studs from origin, past the ±%.0f the wire can carry."
				.. " Every viewer freezes this kart at the boundary while it keeps driving.",
			(worldPos - origin).Magnitude, 32767 / s))
	end
	return
		math.clamp(math.round(x), -32768, 32767),
		math.clamp(math.round(y), -32768, 32767),
		math.clamp(math.round(z), -32768, 32767)
end

function MathUtil.decodePoseOffset(dx: number, dy: number, dz: number, origin: Vector3): Vector3
	local inv = 1 / POSE_POS_SCALE
	return Vector3.new(origin.X + dx * inv, origin.Y + dy * inv, origin.Z + dz * inv)
end

-- Broadcast pose VELOCITY, same i16 treatment as position but absolute rather than origin-relative
-- (a velocity has no anchor). Range +-8191 studs/s at 0.25 studs/s resolution -- the fastest thing in
-- the game is a ~500 studs/s void plunge against a 318 studs/s peak on the ground, so the range is
-- never the binding constraint, and 0.25 is two orders below the +-7.5 studs/s of noise that deriving
-- velocity from quantized positions used to carry. Clamps rather than wraps, like the position codec.
local POSE_VEL_SCALE = 4

function MathUtil.encodePoseVel(v: Vector3): (number, number, number)
	local s = POSE_VEL_SCALE
	return
		math.clamp(math.round(v.X * s), -32768, 32767),
		math.clamp(math.round(v.Y * s), -32768, 32767),
		math.clamp(math.round(v.Z * s), -32768, 32767)
end

-- The sim stores velocity in two different shapes -- grounded it is a signed speed along
-- velDirAngle, airborne it is a free horizontal vector (airHorizontalVel) plus verticalVel -- and
-- both pose senders (OwnKartView, BotDriver) have to flatten that into one world vector. Doing it
-- here means the airborne case can't be got right in one sender and wrong in the other, which is
-- exactly the sort of split that only shows up on ramps.
function MathUtil.worldVelocity(
	onGround: boolean,
	velocity: number,
	velDirAngle: number,
	verticalVel: number?,
	airHorizontalVel: Vector3?,
	-- Measured d(chassis Y)/dt for a GROUNDED kart. Required for a correct grounded vector and there
	-- is no way to derive it here: the sim zeroes verticalVel on the ground (vertical motion there is
	-- the suspension's business, not the mover's), so without this the grounded case is flat -- a kart
	-- climbing a 32 deg ramp at 200 studs/s reports (-200, 0, 0). Spectators use this vector as their
	-- interpolation tangent AND their prediction ray, so a flat one draws a flat path while the kart
	-- climbs, and the remote kart sinks into every slope in proportion to its speed.
	groundedVerticalRate: number?
): Vector3
	local vy = verticalVel or 0
	if not onGround and airHorizontalVel then
		return Vector3.new(airHorizontalVel.X, vy, airHorizontalVel.Z)
	end
	local fwd = MathUtil.forwardFromYaw(velDirAngle)
	return Vector3.new(fwd.X * velocity, groundedVerticalRate or vy, fwd.Z * velocity)
end

function MathUtil.decodePoseVel(vx: number, vy: number, vz: number): Vector3
	local inv = 1 / POSE_VEL_SCALE
	return Vector3.new(vx * inv, vy * inv, vz * inv)
end

-- Yaw (heading, radians) as a u16: quantize [0, 2pi) to [0, 65535]. Precision 2pi/65535 ~= 0.0001 rad
-- (~0.005deg) -- far finer than the pose stream needs. Luau `%` returns a non-negative result for a
-- positive divisor, so negative yaw normalizes correctly.
function MathUtil.encodeYaw(yaw: number): number
	return math.round((yaw % TWO_PI) / TWO_PI * 65535)
end

function MathUtil.decodeYaw(u: number): number
	return u / 65535 * TWO_PI
end

function MathUtil.shortestArcDelta(target: number, current: number): number
	return ((target - current + math.pi) % TWO_PI) - math.pi
end

function MathUtil.yawRotate(localOffset: Vector3, yaw: number): Vector3
	local cosY = math.cos(yaw)
	local sinY = math.sin(yaw)
	return Vector3.new(
		localOffset.X * cosY + localOffset.Z * sinY,
		localOffset.Y,
		-localOffset.X * sinY + localOffset.Z * cosY
	)
end

-- Frame-rate-independent exponential smoothing factor for step `dt` with time
-- constant `tau` (larger = slower follow): same tau converges at the same
-- wall-clock rate regardless of frame time.
function MathUtil.expAlpha(dt: number, tau: number): number
	return 1 - math.exp(-dt / tau)
end

-- World-space forward unit vector at heading `yaw`. PrimaryPart local -X is
-- forward, so forward is (-cos yaw, 0, sin yaw).
function MathUtil.forwardFromYaw(yaw: number): Vector3
	return Vector3.new(-math.cos(yaw), 0, math.sin(yaw))
end

-- Vertical ride-height offset on a slope. The chassis tilts to the surface about its
-- center (ChassisTilt), so the VERTICAL center-to-wheels distance grows to
-- baseOffset / cos(theta), where cos(theta) = the ground normal's Y. Without this a
-- tilted chassis on an up-ramp sinks its wheels into the road. Clamped so a
-- near-vertical face can't lift the kart toward infinity.
local RIDE_MIN_COS = 0.34 -- ~70deg; steeper reads as a wall/launch, not a drivable ramp
function MathUtil.slopeRideOffset(baseOffset: number, normalY: number): number
	return baseOffset / math.clamp(normalY, RIDE_MIN_COS, 1)
end

return MathUtil