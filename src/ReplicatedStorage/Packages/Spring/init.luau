--!nonstrict
-- Spring: critically-dampable numeric spring. Drives one scalar; vectorize by
-- composing N springs. Used by Motion to animate properties physically rather
-- than with TweenInfo.
--
-- spring = Spring.new({ p=0, v=0, t=1, d=1, f=4 })  -- target=1, damping=1, freq=4
-- spring:step(dt)             -- advances state, returns new position
-- spring:setTarget(x)
-- spring:setPosition(x, vel?)

local Spring = {}
Spring.__index = Spring

function Spring.new(opts: { p: number?, v: number?, t: number?, d: number?, f: number? })
	return setmetatable({
		p = opts.p or 0,        -- position
		v = opts.v or 0,        -- velocity
		t = opts.t or 0,        -- target
		d = opts.d or 1,        -- damping (1 = critical, <1 underdamped, >1 overdamped)
		f = opts.f or 4,        -- frequency (Hz-ish)
	}, Spring)
end

function Spring:setTarget(t: number) self.t = t end
function Spring:setPosition(p: number, v: number?) self.p = p; self.v = v or 0 end
function Spring:settled(epsilon: number?)
	local e = epsilon or 1e-3
	return math.abs(self.p - self.t) < e and math.abs(self.v) < e
end

-- Semi-implicit Euler integration (stable at large dt)
function Spring:step(dt: number): number
	local omega = 2 * math.pi * self.f
	local accel = -2 * self.d * omega * self.v - omega * omega * (self.p - self.t)
	self.v += accel * dt
	self.p += self.v * dt
	return self.p
end

return Spring
