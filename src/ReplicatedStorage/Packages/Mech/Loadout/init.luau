--!nonstrict
-- Mech/Loadout: per-player equip slots with stat aggregation. Define slots
-- (exclusive or multi-item with `max`), register items with `slot` and a
-- `stats` table, then build a Loadout object per player. totals() returns
-- the additive sum of all equipped items' stats; bindToStats() pushes those
-- as additive sources on a Mech/Stats instance.
--
-- Loadout.defineSlot("Weapon",  { exclusive = true })
-- Loadout.defineSlot("Armor",   { exclusive = true })
-- Loadout.defineSlot("Trinket", { exclusive = false, max = 3 })
--
-- Loadout.registerItem("Sword",  { slot = "Weapon",  stats = { Damage = 10 } })
-- Loadout.registerItem("Plate",  { slot = "Armor",   stats = { Defense = 20 } })
-- Loadout.registerItem("Amulet", { slot = "Trinket", stats = { Luck = 5 } })
--
-- local ld = Loadout["for"](player)   -- (or Loadout.get(player); `for` is reserved)
-- ld:equip("Sword")
-- ld:unequip("Sword")
-- ld:equipped("Weapon") -> { "Sword" }
-- ld:totals() -> { Damage = 10, Defense = 20, Luck = 5 }
-- ld.Changed:Connect(function(slot, equippedList) end)
-- ld:bindToStats(statsObj)   -- pushes totals onto a Mech/Stats object
-- ld:Destroy()

local Signal = require(script.Parent.Parent.Signal)
local Maid   = require(script.Parent.Parent.Maid)

local Loadout = {}
local Handle = {}
Handle.__index = Handle

local slots = {}  -- [slotName] = { exclusive, max }
local items = {}  -- [itemId]   = { slot, stats }
local handles = {}  -- [player]  = Handle

local STATS_SOURCE = "Loadout"

function Loadout.defineSlot(name: string, opts)
	opts = opts or {}
	slots[name] = {
		exclusive = opts.exclusive ~= false,
		max       = opts.max or (opts.exclusive == false and math.huge or 1),
	}
end

function Loadout.registerItem(id: string, def)
	assert(def and def.slot, "[Loadout] item.slot required for " .. id)
	items[id] = {
		slot  = def.slot,
		stats = def.stats or {},
	}
end

function Loadout.itemDef(id) return items[id] end
function Loadout.slotDef(name) return slots[name] end

local function newHandle(player)
	return setmetatable({
		_player   = player,
		_equipped = {},   -- [slot] = { [itemId] = true }
		_stats    = nil,  -- bound Mech/Stats instance
		_maid     = Maid.new(),
		Changed   = Signal.new(),
	}, Handle)
end

-- `for` is a reserved word, so the field must be assigned with bracket
-- notation. Callers use `Loadout["for"](player)` or the alias `Loadout.get`.
Loadout["for"] = function(player: Player)
	local h = handles[player]
	if not h then h = newHandle(player); handles[player] = h end
	return h
end
Loadout.get = Loadout["for"]

function Loadout.release(player: Player)
	local h = handles[player]
	if h then h:Destroy() end
end

function Handle:_listFor(slot)
	local out = {}
	local bag = self._equipped[slot]
	if bag then for id in pairs(bag) do table.insert(out, id) end end
	return out
end

function Handle:equipped(slot)
	return self:_listFor(slot)
end

function Handle:isEquipped(itemId: string)
	local def = items[itemId]; if not def then return false end
	local bag = self._equipped[def.slot]
	return bag ~= nil and bag[itemId] == true
end

function Handle:equip(itemId: string): boolean
	local def = items[itemId]; if not def then return false end
	local slot = slots[def.slot]; if not slot then return false end
	local bag = self._equipped[def.slot]
	if not bag then bag = {}; self._equipped[def.slot] = bag end
	if bag[itemId] then return false end

	if slot.exclusive then
		table.clear(bag)
	else
		local count = 0
		for _ in pairs(bag) do count += 1 end
		if count >= slot.max then return false end
	end
	bag[itemId] = true

	self:_pushStats()
	self.Changed:Fire(def.slot, self:_listFor(def.slot))
	return true
end

function Handle:unequip(itemId: string): boolean
	local def = items[itemId]; if not def then return false end
	local bag = self._equipped[def.slot]
	if not bag or not bag[itemId] then return false end
	bag[itemId] = nil
	self:_pushStats()
	self.Changed:Fire(def.slot, self:_listFor(def.slot))
	return true
end

function Handle:totals()
	local out = {}
	for _, bag in pairs(self._equipped) do
		for id in pairs(bag) do
			local def = items[id]
			if def then
				for stat, val in pairs(def.stats) do
					out[stat] = (out[stat] or 0) + val
				end
			end
		end
	end
	return out
end

function Handle:_pushStats()
	if not self._stats then return end
	self._stats:clear(STATS_SOURCE)
	for stat, val in pairs(self:totals()) do
		self._stats:setAdd(STATS_SOURCE, stat, val)
	end
end

function Handle:bindToStats(statsObj)
	self._stats = statsObj
	self:_pushStats()
end

function Handle:snapshot()
	local out = {}
	for slot, bag in pairs(self._equipped) do
		local list = {}
		for id in pairs(bag) do table.insert(list, id) end
		out[slot] = list
	end
	return out
end

function Handle:restore(snap)
	self._equipped = {}
	if snap then
		for slot, list in pairs(snap) do
			local bag = {}
			for _, id in ipairs(list) do bag[id] = true end
			self._equipped[slot] = bag
		end
	end
	self:_pushStats()
	for slot in pairs(self._equipped) do
		self.Changed:Fire(slot, self:_listFor(slot))
	end
end

function Handle:Destroy()
	if self._stats then self._stats:clear(STATS_SOURCE) end
	self._maid:Destroy()
	handles[self._player] = nil
end

return Loadout
