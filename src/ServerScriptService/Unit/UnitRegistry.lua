--[[
	UnitRegistry — the single source of truth for "what unit has uid N".

	Was a private table inside ShopService that every service reached into
	via `ShopService.UnitsByUid()`. Extracted here so the dependency arrow
	is "everyone → UnitRegistry" instead of "everyone → ShopService for
	unrelated reasons".

	A unit table has the shape ShopService.Create returns:
	  { uid, championId, star, model, location, items, owner }

	Public:
	  Get(uid)         — unit table or nil
	  All()            — the raw map (read-mostly; mutate via Add/Remove)
	  Add(uid, unit)   — register
	  Remove(uid)      — unregister
	  Clear()          — wipe (server restart / match-end teardown)
--]]

local UnitRegistry = {}

local units = {}    -- [uid] = unit table

function UnitRegistry.Get(uid)
	return units[uid]
end

function UnitRegistry.All()
	return units
end

function UnitRegistry.Add(uid, unit)
	units[uid] = unit
end

function UnitRegistry.Remove(uid)
	units[uid] = nil
end

function UnitRegistry.Clear()
	for uid in pairs(units) do units[uid] = nil end
end

return UnitRegistry
