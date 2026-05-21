--!nonstrict
-- UI/State: Vide-style signal-callable reactive primitive. Tiny, optional.
-- Components that accept a State auto-subscribe and re-render on change.
--
-- local cash = State.new(0)
-- cash()                  --> 0      (read)
-- cash(42)                --> 42     (write; fires subscribers if changed)
-- cash:subscribe(fn)      --> unsubscribe fn(new, old)
-- cash:bind(label, "Text")--> writes label.Text = tostring(cash()) on change
-- cash:map(fn)            --> derived (read-only) source that follows cash
--
-- Computed (tracks deps automatically):
--   local total = State.computed(function() return cash() + bonus() end)
--   total()                  --> latest value
--
-- Effect (runs on any dep change):
--   local stop = State.effect(function() print(cash()) end)
--   stop()                   --> dispose
--
-- This is a 90-line take on littensy/Charm + centau/Vide ideas. Use this when
-- you want components to react automatically; ignore it when you'd rather
-- mutate instances directly.

local State = {}
local Source = {}
Source.__index = Source
Source.__call = function(self, ...)
	if select("#", ...) == 0 then
		if currentTracker then currentTracker[self] = true end
		return self._value
	end
	local new = select(1, ...)
	local old = self._value
	if old == new then return new end
	self._value = new
	local subs = self._subs
	for i = 1, #subs do
		task.spawn(subs[i], new, old)
	end
	return new
end

-- Dep-tracking context for Computed / Effect
currentTracker = nil

function State.new(initial)
	return setmetatable({
		_value = initial,
		_subs = {},
	}, Source)
end

function Source:subscribe(fn)
	table.insert(self._subs, fn)
	return function()
		for i, f in ipairs(self._subs) do
			if f == fn then table.remove(self._subs, i); break end
		end
	end
end

function Source:bind(instance, property)
	local function apply(v) (instance :: any)[property] = v end
	apply(self._value)
	return self:subscribe(apply)
end

function Source:map(fn)
	return State.computed(function() return fn(self()) end)
end

function Source:destroy() self._subs = {} end

-- Computed: a derived Source whose value is recomputed when any tracked dep changes.
function State.computed(fn)
	local derived = State.new(nil)
	local deps = {}
	local function recompute()
		for src in pairs(deps) do deps[src] = nil end
		local prev = currentTracker
		currentTracker = deps
		local ok, v = pcall(fn)
		currentTracker = prev
		if ok then derived(v) end
		-- Re-subscribe to deps that have unsubscribe handles
	end
	local function setupSubs()
		local unsubs = {}
		for src in pairs(deps) do
			table.insert(unsubs, src:subscribe(function()
				for _, u in ipairs(unsubs) do u() end
				recompute()
				setupSubs()
			end))
		end
	end
	recompute()
	setupSubs()
	return derived
end

-- Effect: runs fn now and whenever any tracked dep changes.
function State.effect(fn)
	local deps = {}
	local unsubs = {}
	local function dispose()
		for _, u in ipairs(unsubs) do u() end
		unsubs = {}
	end
	local function run()
		dispose()
		for src in pairs(deps) do deps[src] = nil end
		local prev = currentTracker
		currentTracker = deps
		pcall(fn)
		currentTracker = prev
		for src in pairs(deps) do
			table.insert(unsubs, src:subscribe(run))
		end
	end
	run()
	return dispose
end

-- Helper: get value whether `v` is a State or a plain value.
function State.peek(v)
	if type(v) == "table" and getmetatable(v) == Source then return v() end
	return v
end

function State.isState(v)
	return type(v) == "table" and getmetatable(v) == Source
end

return State
