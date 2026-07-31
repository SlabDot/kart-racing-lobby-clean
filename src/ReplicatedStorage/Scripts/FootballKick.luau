--!strict
--@title: FootballKick
--[[@description:
	The football's kart-contact maths, shared by the server (FootballBall, the authority) and the
	client (FootballBallView, which predicts your own kick so the ball answers on contact instead of
	a round trip later).

	It lives here because the two MUST agree: the client only stays invisible if its prediction lands
	where the server independently decides the ball goes. Two copies of this would drift and the
	visual would snap on every touch. Pure functions — no state, no instances.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FootballConfig = require(ReplicatedStorage.Config.FootballConfig)
local MathUtil = require(ReplicatedStorage.Scripts.Kart.Util.MathUtil)

local FootballKick = {}

local KICK = FootballConfig.Kick

FootballKick.MIN_CLOSING = 2 -- studs/s of approach below which a kart just leans on the ball
FootballKick.SKIN = 0.3 -- studs of clearance left after pushing the ball out of a kart

-- Velocity of a kart travelling along velDirAngle, as the ball sees it.
function FootballKick.kartVelocity(velDirAngle: number, velocity: number, verticalVel: number): Vector3
	local along = MathUtil.forwardFromYaw(velDirAngle) * velocity
	return Vector3.new(along.X, verticalVel, along.Z)
end

-- Closest point on the kart box to the ball centre, in the box's own space, plus the outward normal.
-- Returns (distance, world normal, world surface point offset by the ball radius).
function FootballKick.contact(kartCF: CFrame, half: Vector3, centre: Vector3, radius: number): (number, Vector3, Vector3)
	local rel = kartCF:PointToObjectSpace(centre)
	local closest = Vector3.new(
		math.clamp(rel.X, -half.X, half.X),
		math.clamp(rel.Y, -half.Y, half.Y),
		math.clamp(rel.Z, -half.Z, half.Z)
	)
	local delta = rel - closest
	local dist = delta.Magnitude
	local normal: Vector3
	if dist > 1e-3 then
		normal = delta / dist
	else
		-- Centre swallowed by the box: leave along the face it is nearest, so a ball that ended up
		-- inside a kart pops out sideways rather than through the length of it.
		local px = half.X - math.abs(rel.X)
		local py = half.Y - math.abs(rel.Y)
		local pz = half.Z - math.abs(rel.Z)
		if px <= py and px <= pz then
			normal = Vector3.new(if rel.X >= 0 then 1 else -1, 0, 0)
		elseif py <= pz then
			normal = Vector3.new(0, if rel.Y >= 0 then 1 else -1, 0)
		else
			normal = Vector3.new(0, 0, if rel.Z >= 0 then 1 else -1)
		end
		dist = 0
	end
	return dist, kartCF:VectorToWorldSpace(normal), kartCF:PointToWorldSpace(closest + normal * radius)
end

-- Resolve one kart's contact into a new ball velocity. Returns (velocity, spin?) — spin nil when the
-- hit was too soft to be worth spinning. `closing` is the kart's speed along the outward normal, so
-- only a kart moving INTO the ball kicks it: without that the base kick fires on mere contact, the
-- ball squirts away from anyone parked against it, and it can never be dribbled.
function FootballKick.resolve(vel: Vector3, normal: Vector3, closing: number, radius: number): (Vector3, Vector3?)
	local desired = if closing > FootballKick.MIN_CLOSING
		then math.clamp(closing * KICK.transfer + KICK.base, 0, KICK.maxSpeed)
		else 0
	local outward = vel:Dot(normal)
	if desired <= outward then
		return vel, nil
	end
	vel += normal * (desired - outward)
	-- The normal runs kart -> ball, so a downward one means the kart came down ON the ball: that's
	-- the spike (what Jump is for). Anything flatter gets the usual loft.
	local lift = if normal.Y < -0.3
		then -desired * (KICK.spike or 0)
		else desired * KICK.up
	vel = Vector3.new(vel.X, math.clamp(vel.Y + lift, -KICK.maxUp, KICK.maxUp), vel.Z)

	local spin: Vector3? = nil
	if desired - outward > KICK.hitBoost then
		spin = Vector3.yAxis:Cross(normal) * math.min(desired / math.max(radius, 1), KICK.maxSpin)
	end
	return vel, spin
end

return FootballKick
