--!nonstrict
-- Promise: minimal thenable for chaining async work. Three states (Pending,
-- Resolved, Rejected). Not A+ spec-compliant — keeps surface tiny because the
-- main consumer is Motion sequencing and one-shot remotes. Use evaera/promise
-- if you need full spec behavior.

local Promise = {}
Promise.__index = Promise

local PENDING, RESOLVED, REJECTED = "Pending", "Resolved", "Rejected"

local function settle(self, state, value)
	if self._state ~= PENDING then return end
	self._state = state
	self._value = value
	for _, h in ipairs(self._handlers) do
		task.spawn(h, state, value)
	end
	self._handlers = nil
end

function Promise.new(executor: (resolve: (any) -> (), reject: (any) -> ()) -> ())
	local self = setmetatable({
		_state = PENDING,
		_value = nil,
		_handlers = {},
		_cancelled = false,
		_onCancel = nil,
	}, Promise)
	local function resolve(v) settle(self, RESOLVED, v) end
	local function reject(v) settle(self, REJECTED, v) end
	local ok, err = pcall(executor, resolve, reject)
	if not ok then reject(err) end
	return self
end

function Promise.resolved(v)
	return Promise.new(function(res) res(v) end)
end

function Promise.rejected(v)
	return Promise.new(function(_, rej) rej(v) end)
end

function Promise.delay(seconds: number)
	return Promise.new(function(res)
		task.delay(seconds, res)
	end)
end

function Promise.all(list)
	return Promise.new(function(resolve, reject)
		local results, remaining = {}, #list
		if remaining == 0 then resolve(results); return end
		for i, p in ipairs(list) do
			p:andThen(function(v)
				results[i] = v
				remaining -= 1
				if remaining == 0 then resolve(results) end
			end, reject)
		end
	end)
end

function Promise:andThen(onResolve, onReject)
	return Promise.new(function(resolve, reject)
		local function handle(state, value)
			if state == RESOLVED then
				if onResolve then
					local ok, r = pcall(onResolve, value)
					if ok then resolve(r) else reject(r) end
				else
					resolve(value)
				end
			else
				if onReject then
					local ok, r = pcall(onReject, value)
					if ok then resolve(r) else reject(r) end
				else
					reject(value)
				end
			end
		end
		if self._state == PENDING then
			table.insert(self._handlers, handle)
		else
			task.spawn(handle, self._state, self._value)
		end
	end)
end

function Promise:catch(fn) return self:andThen(nil, fn) end
function Promise:finally(fn)
	return self:andThen(function(v) fn(); return v end, function(e) fn(); error(e) end)
end

function Promise:await()
	local co = coroutine.running()
	self:andThen(
		function(v) task.spawn(co, true, v) end,
		function(e) task.spawn(co, false, e) end
	)
	return coroutine.yield()
end

function Promise:cancel()
	if self._state ~= PENDING then return end
	self._cancelled = true
	if self._onCancel then pcall(self._onCancel) end
	settle(self, REJECTED, "cancelled")
end

function Promise:onCancel(fn)
	self._onCancel = fn
end

function Promise:getStatus() return self._state end

return Promise
