--!nonstrict
-- Signal: lightweight event with optional replay-last semantics.
--
-- Two flavors:
--   Signal.new()       -- normal: handlers only see events fired after they connect.
--   Signal.replay()    -- replay-last: late connectors receive the most recent
--                         payload synchronously on Connect. Fixes boot-order races
--                         (handler registered after the only :Fire still wakes up).
--
-- API: :Connect(fn) -> connection (with :Disconnect),
--      :Once(fn), :Wait(), :Fire(...), :DisconnectAll(), :Destroy()

local Signal = {}
Signal.__index = Signal

local Connection = {}
Connection.__index = Connection

function Connection:Disconnect()
	if not self.Connected then return end
	self.Connected = false
	local handlers = self._signal._handlers
	for i, c in ipairs(handlers) do
		if c == self then
			table.remove(handlers, i)
			break
		end
	end
end
Connection.disconnect = Connection.Disconnect

local function makeSignal(replay: boolean)
	return setmetatable({
		_handlers = {},
		_replay = replay,
		_hasFired = false,
		_lastArgs = nil,
	}, Signal)
end

function Signal.new()
	return makeSignal(false)
end

function Signal.replay()
	return makeSignal(true)
end

function Signal:Connect(fn: (...any) -> ())
	local c = setmetatable({
		Connected = true,
		_fn = fn,
		_signal = self,
	}, Connection)
	table.insert(self._handlers, c)
	if self._replay and self._hasFired then
		task.spawn(fn, table.unpack(self._lastArgs, 1, self._lastArgs.n))
	end
	return c
end

function Signal:Once(fn)
	local c
	c = self:Connect(function(...)
		c:Disconnect()
		fn(...)
	end)
	return c
end

function Signal:Wait()
	local co = coroutine.running()
	local c
	c = self:Connect(function(...)
		c:Disconnect()
		task.spawn(co, ...)
	end)
	return coroutine.yield()
end

function Signal:Fire(...)
	if self._replay then
		self._hasFired = true
		self._lastArgs = table.pack(...)
	end
	-- Snapshot so handlers can disconnect mid-fire safely
	local snapshot = table.move(self._handlers, 1, #self._handlers, 1, table.create(#self._handlers))
	for _, c in ipairs(snapshot) do
		if c.Connected then
			task.spawn(c._fn, ...)
		end
	end
end

function Signal:DisconnectAll()
	for _, c in ipairs(self._handlers) do
		c.Connected = false
	end
	self._handlers = {}
end

function Signal:Destroy()
	self:DisconnectAll()
	self._lastArgs = nil
end

return Signal
