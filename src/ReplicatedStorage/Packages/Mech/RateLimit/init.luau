--!nonstrict
-- Mech/RateLimit: per-player token-bucket gate for actions that need a ceiling
-- (purchases, remote spam, ability spam). A bucket holds up to `rate` tokens
-- and refills at rate/per per second. :check consumes one token and returns
-- whether it was allowed. Buckets are lazily created per player and cleaned
-- up on PlayerRemoving. Suitable as drop-in middleware for OnServerEvent.
--
-- local buyLimit = RateLimit.new({ rate = 5, per = 1 })   -- 5 per second
-- if not buyLimit:check(player) then return end           -- consumes a token
-- buyLimit:reset(player)
-- buyLimit:tokens(player)        -- inspect current token count
-- buyLimit:Destroy()
--
-- Remotes.Buy.OnServerEvent:Connect(function(player, ...)
--   if not buyLimit:check(player) then return end
--   ...
-- end)

local Players = game:GetService("Players")

local RateLimit = {}
RateLimit.__index = RateLimit

function RateLimit.new(opts)
	opts = opts or {}
	local rate = opts.rate or 1
	local per = opts.per or 1
	assert(rate > 0 and per > 0, "[RateLimit] rate and per must be > 0")
	local self = setmetatable({
		_rate = rate,
		_per = per,
		_refillPerSecond = rate / per,
		_buckets = {},     -- [player] = { tokens, lastRefill }
		_conn = nil,
	}, RateLimit)
	self._conn = Players.PlayerRemoving:Connect(function(p)
		self._buckets[p] = nil
	end)
	return self
end

local function ensureBucket(self, key)
	local b = self._buckets[key]
	if not b then
		b = { tokens = self._rate, lastRefill = os.clock() }
		self._buckets[key] = b
	end
	return b
end

local function refill(self, b)
	local now = os.clock()
	local elapsed = now - b.lastRefill
	if elapsed > 0 then
		b.tokens = math.min(self._rate, b.tokens + elapsed * self._refillPerSecond)
		b.lastRefill = now
	end
end

function RateLimit:check(key): boolean
	local b = ensureBucket(self, key)
	refill(self, b)
	if b.tokens >= 1 then
		b.tokens -= 1
		return true
	end
	return false
end

function RateLimit:peek(key): boolean
	local b = ensureBucket(self, key)
	refill(self, b)
	return b.tokens >= 1
end

function RateLimit:tokens(key): number
	local b = ensureBucket(self, key)
	refill(self, b)
	return b.tokens
end

function RateLimit:reset(key)
	local b = self._buckets[key]
	if b then
		b.tokens = self._rate
		b.lastRefill = os.clock()
	end
end

function RateLimit:clear(key)
	self._buckets[key] = nil
end

function RateLimit:clearAll()
	self._buckets = {}
end

function RateLimit:Destroy()
	if self._conn then
		self._conn:Disconnect()
		self._conn = nil
	end
	self._buckets = {}
end

return RateLimit
