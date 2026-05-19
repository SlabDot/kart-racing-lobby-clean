-- Lightweight signal with optional "replay last" semantics — handlers connected
-- AFTER a fire still receive the most recent payload, eliminating boot-order races.

local Signal = {}
Signal.__index = Signal

function Signal.new(replay)
	return setmetatable({
		_handlers = {},
		_replay = replay == true,
		_last = nil,
	}, Signal)
end

function Signal:Connect(fn)
	table.insert(self._handlers, fn)
	if self._replay and self._last then
		local args = self._last
		task.spawn(fn, table.unpack(args, 1, args.n))
	end
	return {
		Disconnect = function()
			for i, h in ipairs(self._handlers) do
				if h == fn then table.remove(self._handlers, i); break end
			end
		end,
	}
end

function Signal:Fire(...)
	if self._replay then self._last = table.pack(...) end
	for _, fn in ipairs(self._handlers) do
		task.spawn(fn, ...)
	end
end

function Signal:Destroy()
	self._handlers = {}
	self._last = nil
end

return Signal
