--!nonstrict
-- Mech/Stats: per-player stat container with stacked multipliers.
-- Base value + flat adds + percent multipliers from named sources.
--
-- local s = Stats.new({ Speed = 16, Strength = 1, Luck = 1 })
-- s:setMultiplier("VIP", "Speed", 1.5)        -- + 50% from VIP
-- s:setAdd("Boots", "Speed", 4)               -- +4 flat from boots
-- s:get("Speed")  -> finalValue
-- s:clear("VIP")  -- remove all VIP sources
-- s.Changed:Connect(function(stat, new, old) end)

local Signal = require(script.Parent.Parent.Signal)

local Stats = {}
Stats.__index = Stats

function Stats.new(base)
	return setmetatable({
		_base = base or {},
		_mults = {},   -- [source] = { [stat] = number }
		_adds  = {},   -- [source] = { [stat] = number }
		_cache = {},
		Changed = Signal.new(),
	}, Stats)
end

local function recompute(self, stat)
	local v = self._base[stat] or 0
	for _, adds in pairs(self._adds) do v += (adds[stat] or 0) end
	for _, mults in pairs(self._mults) do v *= (mults[stat] or 1) end
	local old = self._cache[stat]
	self._cache[stat] = v
	if v ~= old then self.Changed:Fire(stat, v, old) end
end

function Stats:setBase(stat, val) self._base[stat] = val; recompute(self, stat) end

function Stats:setMultiplier(source, stat, val)
	local m = self._mults[source]; if not m then m = {}; self._mults[source] = m end
	m[stat] = val; recompute(self, stat)
end

function Stats:setAdd(source, stat, val)
	local m = self._adds[source]; if not m then m = {}; self._adds[source] = m end
	m[stat] = val; recompute(self, stat)
end

function Stats:clear(source)
	local touched = {}
	local m = self._mults[source]
	if m then for k in pairs(m) do touched[k] = true end; self._mults[source] = nil end
	local a = self._adds[source]
	if a then for k in pairs(a) do touched[k] = true end; self._adds[source] = nil end
	for stat in pairs(touched) do recompute(self, stat) end
end

function Stats:get(stat)
	if self._cache[stat] == nil then recompute(self, stat) end
	return self._cache[stat]
end

function Stats:snapshot()
	local out = {}
	for stat in pairs(self._base) do out[stat] = self:get(stat) end
	return out
end

return Stats
