-- Minimal connection/instance tracker. Add anything cleanable; :Destroy() releases all.

local Maid = {}
Maid.__index = Maid

export type Cleanable = RBXScriptConnection | Instance | { Destroy: (any) -> () } | () -> ()

function Maid.new()
	return setmetatable({ _items = {} }, Maid)
end

function Maid:Give(item: Cleanable): Cleanable
	table.insert(self._items, item)
	return item
end

function Maid:Destroy()
	for i = #self._items, 1, -1 do
		local item = self._items[i]
		self._items[i] = nil
		if typeof(item) == "RBXScriptConnection" then
			item:Disconnect()
		elseif typeof(item) == "function" then
			item()
		elseif typeof(item) == "Instance" then
			item:Destroy()
		elseif type(item) == "table" and type(item.Destroy) == "function" then
			item:Destroy()
		end
	end
end

Maid.Clean = Maid.Destroy

return Maid
