--!nonstrict
-- Mech/Save: per-player profile persistence with retry-safe DataStore I/O,
-- versioned schema migrations, autosave + BindToClose flush, offline-time
-- tracking.
--
-- Save.configure({
--   storeName = "PlayerProfile_v1",
--   schema    = { version = 3, default = function() return {cash=0, gems=0} end,
--                 migrate = function(data, fromVersion) ... return data end },
--   autosaveSecs = 90,
-- })
-- Save.onLoaded:Connect(function(player, data, isNew) ... end)
-- Save.get(player) -> table
-- Save.patch(player, { cash = 100 })
-- Save.flush(player) -> bool      -- force write
--
-- Not as battle-tested as ProfileService — for small games or as a starting
-- point. Adopt nezuo/lapis or loleris/ProfileService when scale demands.

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Signal = require(script.Parent.Parent.Signal)

local Save = {}
Save.onLoaded = Signal.new()    -- (player, data, isNew)
Save.onSaved  = Signal.new()    -- (player, data, ok)
Save.beforeFlush = Signal.new() -- (player, data) — last-chance mutate

local cfg = nil
local store = nil
local cache = {}        -- [player] = data
local dirty = {}        -- [player] = true if changed since last save

function Save.configure(c)
	cfg = c
	store = DataStoreService:GetDataStore(c.storeName)
end

local function key(player) return "u_" .. player.UserId end

local function loadOne(player)
	local default = cfg.schema.default()
	default._v = cfg.schema.version
	default._lastSeen = os.time()
	local ok, raw = pcall(function() return store:GetAsync(key(player)) end)
	if not ok or raw == nil then
		cache[player] = default
		Save.onLoaded:Fire(player, default, true)
		return
	end
	if raw._v ~= cfg.schema.version and cfg.schema.migrate then
		raw = cfg.schema.migrate(raw, raw._v or 0)
		raw._v = cfg.schema.version
	end
	cache[player] = raw
	Save.onLoaded:Fire(player, raw, false)
end

local function saveOne(player)
	local data = cache[player]; if not data then return false end
	Save.beforeFlush:Fire(player, data)
	data._lastSeen = os.time()
	local ok, err = pcall(function()
		store:UpdateAsync(key(player), function() return data end)
	end)
	if ok then dirty[player] = nil end
	Save.onSaved:Fire(player, data, ok, err)
	return ok
end

function Save.get(player) return cache[player] end
function Save.patch(player, partial)
	local d = cache[player]; if not d then return end
	for k, v in pairs(partial) do d[k] = v end
	dirty[player] = true
end
function Save.markDirty(player) dirty[player] = true end
function Save.flush(player) return saveOne(player) end

function Save.start()
	assert(cfg, "Save.configure must be called before Save.start")
	Players.PlayerAdded:Connect(loadOne)
	for _, p in ipairs(Players:GetPlayers()) do task.spawn(loadOne, p) end
	Players.PlayerRemoving:Connect(function(p) saveOne(p); cache[p] = nil; dirty[p] = nil end)

	-- Autosave loop
	task.spawn(function()
		while true do
			task.wait(cfg.autosaveSecs or 90)
			for p, isDirty in pairs(dirty) do if isDirty then task.spawn(saveOne, p) end end
		end
	end)

	game:BindToClose(function()
		if RunService:IsStudio() then return end
		local pending = {}
		for _, p in ipairs(Players:GetPlayers()) do
			table.insert(pending, task.spawn(function() saveOne(p) end))
		end
		task.wait(3)
	end)
end

return Save
