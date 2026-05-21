--!nonstrict
-- Store: server-authoritative replicated key/value with path observation.
--
-- Server:
--   local Store = require(...).create("PlayerProfile", { schema = {...} })
--   Store:set(player, "cash", 100)
--   Store:patch(player, { cash = 200, gems = 5 })
--   Store:observe("cash", function(player, new, old) ... end)
--
-- Client:
--   local Store = require(...).subscribe("PlayerProfile")
--   Store:get("cash")
--   Store:observe("cash", function(new, old) ... end)  -- replays current value
--
-- Backed by a single RemoteEvent per store: snapshot on first subscribe, then
-- diffs. Use Replion if you need nested patching beyond top-level keys; this
-- module is intentionally flat-keyed.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Signal = require(script.Parent.Signal)
local Maid   = require(script.Parent.Maid)

local Store = {}
local IS_SERVER = RunService:IsServer()

local STORES_FOLDER_NAME = "_StoreRemotes"

local function storesFolder(): Folder
	local f = ReplicatedStorage:FindFirstChild(STORES_FOLDER_NAME)
	if f then return f end
	if IS_SERVER then
		f = Instance.new("Folder")
		f.Name = STORES_FOLDER_NAME
		f.Parent = ReplicatedStorage
		return f
	end
	return ReplicatedStorage:WaitForChild(STORES_FOLDER_NAME, 10)
end

-- ============================================================================
-- SERVER
-- ============================================================================
local ServerStore = {}
ServerStore.__index = ServerStore

function ServerStore.new(name, opts)
	opts = opts or {}
	local remote = Instance.new("RemoteEvent")
	remote.Name = name
	remote.Parent = storesFolder()

	local self = setmetatable({
		_name = name,
		_remote = remote,
		_data = {},                 -- [player] = { key = value }
		_observers = {},            -- [key] = { fn, fn, ... }
		_keyChanged = Signal.new(), -- (player, key, new, old)
		_maid = Maid.new(),
	}, ServerStore)

	self._maid:Give(remote)
	self._maid:Give(Players.PlayerAdded:Connect(function(p) self._data[p] = {} end))
	self._maid:Give(Players.PlayerRemoving:Connect(function(p) self._data[p] = nil end))
	for _, p in ipairs(Players:GetPlayers()) do self._data[p] = self._data[p] or {} end

	-- Client requests a fresh snapshot
	self._maid:Give(remote.OnServerEvent:Connect(function(player, msg)
		if msg == "subscribe" then
			remote:FireClient(player, "snapshot", self._data[player] or {})
		end
	end))

	return self
end

function ServerStore:get(player: Player, key: string)
	local d = self._data[player]
	return d and d[key]
end

function ServerStore:set(player: Player, key: string, value: any)
	local d = self._data[player] or {}
	local old = d[key]
	if old == value then return end
	d[key] = value
	self._data[player] = d
	self._remote:FireClient(player, "patch", { [key] = value })
	self._keyChanged:Fire(player, key, value, old)
	local obs = self._observers[key]
	if obs then
		for _, fn in ipairs(obs) do task.spawn(fn, player, value, old) end
	end
end

function ServerStore:patch(player: Player, partial: { [string]: any })
	for k, v in pairs(partial) do self:set(player, k, v) end
end

function ServerStore:observe(key: string, fn)
	local list = self._observers[key]
	if not list then list = {}; self._observers[key] = list end
	table.insert(list, fn)
	return function()
		for i, f in ipairs(list) do if f == fn then table.remove(list, i); break end end
	end
end

function ServerStore:Destroy() self._maid:Destroy() end

-- ============================================================================
-- CLIENT
-- ============================================================================
local ClientStore = {}
ClientStore.__index = ClientStore

local function newClientStore(name)
	local remote = storesFolder():WaitForChild(name, 10)
		or error(string.format("[Store] no store named %q", name))
	local self = setmetatable({
		_name = name,
		_remote = remote,
		_data = {},
		_observers = {},
		_ready = false,
		_readySig = Signal.new(),
	}, ClientStore)

	remote.OnClientEvent:Connect(function(kind, payload)
		if kind == "snapshot" then
			self._data = payload
			self._ready = true
			self._readySig:Fire()
			for key, obs in pairs(self._observers) do
				for _, fn in ipairs(obs) do task.spawn(fn, self._data[key], nil) end
			end
		elseif kind == "patch" then
			for k, v in pairs(payload) do
				local old = self._data[k]
				self._data[k] = v
				local obs = self._observers[k]
				if obs then
					for _, fn in ipairs(obs) do task.spawn(fn, v, old) end
				end
			end
		end
	end)
	remote:FireServer("subscribe")
	return self
end

function ClientStore:get(key) return self._data[key] end

function ClientStore:waitReady()
	if self._ready then return end
	self._readySig:Wait()
end

function ClientStore:observe(key, fn)
	local list = self._observers[key]
	if not list then list = {}; self._observers[key] = list end
	table.insert(list, fn)
	if self._ready then task.spawn(fn, self._data[key], nil) end
	return function()
		for i, f in ipairs(list) do if f == fn then table.remove(list, i); break end end
	end
end

-- ============================================================================
-- BARREL
-- ============================================================================
local clientCache = {}

function Store.create(name, opts)
	assert(IS_SERVER, "Store.create: server only — call Store.subscribe on client")
	return ServerStore.new(name, opts)
end

function Store.subscribe(name)
	assert(not IS_SERVER, "Store.subscribe: client only")
	if clientCache[name] then return clientCache[name] end
	local s = newClientStore(name)
	clientCache[name] = s
	return s
end

return Store
