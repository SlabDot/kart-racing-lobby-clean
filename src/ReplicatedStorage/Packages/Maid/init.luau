--!nonstrict
-- Maid: tracks RBXScriptConnections, Instances, threads, functions, and other
-- Maids; calls :Destroy on each when :Destroy is invoked.
--
-- Single source of cleanup truth — every long-lived object should own a Maid
-- and stash subscriptions on it. Set keys are stable handles so you can swap
-- (maid.foo = newConnection auto-destroys the old one).

local Maid = {}
Maid.__index = Maid

local function disposeOne(item)
	local t = typeof(item)
	if t == "RBXScriptConnection" then
		item:Disconnect()
	elseif t == "function" then
		item()
	elseif t == "Instance" then
		item:Destroy()
	elseif t == "thread" then
		pcall(task.cancel, item)
	elseif t == "table" then
		if type(item.Destroy) == "function" then
			item:Destroy()
		elseif type(item.destroy) == "function" then
			item:destroy()
		elseif type(item.Disconnect) == "function" then
			item:Disconnect()
		end
	end
end

function Maid.new()
	return setmetatable({ _items = {} }, Maid)
end

function Maid:__newindex(key, value)
	local prev = rawget(self, "_items")[key]
	rawget(self, "_items")[key] = value
	if prev ~= nil and prev ~= value then
		disposeOne(prev)
	end
end

function Maid:__index(key)
	return Maid[key] or rawget(self, "_items")[key]
end

function Maid:Give(item)
	table.insert(self._items, item)
	return item
end

function Maid:GiveTask(item)
	return self:Give(item)
end

function Maid:DoCleaning()
	local items = self._items
	self._items = {}
	for k, v in pairs(items) do
		items[k] = nil
		disposeOne(v)
	end
end

Maid.Destroy = Maid.DoCleaning
Maid.destroy = Maid.DoCleaning
Maid.Cleanup = Maid.DoCleaning

return Maid
