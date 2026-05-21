--!nonstrict
-- Mech/Inventory: server-authoritative item bag. Stacking, capacity, equip.
-- Networking is your job — pair with Mech/Save for persistence and Store for
-- replication. Pure logic, no Roblox state.
--
-- Inventory.declare("Pickaxe", { stack = 1, slots = "tool" })
-- Inventory.declare("Gem",     { stack = 99, slots = "material" })
-- local inv = Inventory.new({ capacity = 30 })
-- inv:add("Gem", 5) -> ok, leftover
-- inv:remove("Gem", 3) -> ok
-- inv:has("Pickaxe") -> bool
-- inv:count("Gem")   -> number
-- inv:Changed:Connect(function(itemId, newCount, oldCount) end)

local Signal = require(script.Parent.Parent.Signal)

local Inventory = {}
local Bag = {}
Bag.__index = Bag

local declared = {}

function Inventory.declare(itemId: string, def)
	declared[itemId] = {
		stack = def.stack or 1,
		slot  = def.slot or "any",
	}
end

function Inventory.new(opts)
	opts = opts or {}
	return setmetatable({
		_items = {},        -- [itemId] = count
		_capacity = opts.capacity or math.huge,
		Changed = Signal.new(),
	}, Bag)
end

function Bag:slotsUsed()
	local used = 0
	for id, c in pairs(self._items) do
		local stack = declared[id] and declared[id].stack or 1
		used += math.ceil(c / stack)
	end
	return used
end

function Bag:count(id) return self._items[id] or 0 end
function Bag:has(id, n) return self:count(id) >= (n or 1) end

function Bag:add(id, n)
	n = n or 1
	local stack = declared[id] and declared[id].stack or 1
	local current = self._items[id] or 0
	-- Calculate how many we can fit without overflowing capacity slots.
	local needNewSlots = math.ceil((current + n) / stack) - math.ceil(current / stack)
	local available = self._capacity - self:slotsUsed()
	local canFit = n
	if needNewSlots > available then
		canFit = math.max(0, available * stack - (current % stack))
	end
	if canFit == 0 then return false, n end
	self._items[id] = current + canFit
	self.Changed:Fire(id, self._items[id], current)
	return true, n - canFit
end

function Bag:remove(id, n)
	n = n or 1
	local current = self._items[id] or 0
	if current < n then return false end
	local nu = current - n
	self._items[id] = nu > 0 and nu or nil
	self.Changed:Fire(id, nu, current)
	return true
end

function Bag:snapshot()
	local out = {}
	for k, v in pairs(self._items) do out[k] = v end
	return out
end

function Bag:restore(snapshot)
	for k, v in pairs(snapshot) do self._items[k] = v end
end

return Inventory
