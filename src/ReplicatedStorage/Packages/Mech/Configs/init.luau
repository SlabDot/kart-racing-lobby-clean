--!nonstrict
-- Mech/Configs: data-table loader with weighted random pick, tier rollup, and
-- by-id lookup. For Champions / Items / Rarities / Mutations-style content.
--
-- local Items = Configs.define("Items", {
--   Bronze = { rarity = "Common", weight = 60, income = 1 },
--   Silver = { rarity = "Rare",   weight = 30, income = 5 },
--   Gold   = { rarity = "Epic",   weight = 10, income = 25 },
-- })
-- Items:get("Bronze")   -- by id
-- Items:roll()          -- weighted random id
-- Items:byRarity("Rare")   -- list of ids
-- Items:all()              -- map id -> def

local Configs = {}
local Table = {}
Table.__index = Table

function Configs.define(name: string, data)
	local self = setmetatable({
		_name = name,
		_data = data,
		_byField = {},
		_totalWeight = 0,
		_ids = {},
	}, Table)
	for id, def in pairs(data) do
		def.id = def.id or id
		table.insert(self._ids, id)
		self._totalWeight += def.weight or 0
	end
	return self
end

function Table:get(id) return self._data[id] end
function Table:all() return self._data end
function Table:ids() return self._ids end

function Table:byField(field, value)
	-- Cached on first ask.
	local cache = self._byField[field]
	if not cache then
		cache = {}
		for id, def in pairs(self._data) do
			local v = def[field]
			if not cache[v] then cache[v] = {} end
			table.insert(cache[v], id)
		end
		self._byField[field] = cache
	end
	return cache[value] or {}
end

function Table:byRarity(r) return self:byField("rarity", r) end

function Table:roll(rng): string?
	rng = rng or Random.new()
	if self._totalWeight == 0 then return self._ids[rng:NextInteger(1, #self._ids)] end
	local target = rng:NextNumber() * self._totalWeight
	local cum = 0
	for id, def in pairs(self._data) do
		cum += def.weight or 0
		if target <= cum then return id end
	end
	return self._ids[#self._ids]
end

return Configs
