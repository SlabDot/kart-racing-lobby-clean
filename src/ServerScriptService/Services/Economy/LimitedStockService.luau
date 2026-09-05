--!strict

--@title: LimitedStockService
--[[@description:
	How many copies of a LIMITED item are left, game-wide. One DataStore key per item id, holding the
	sold count and the buyers who make up that count, so a claim is idempotent per player and a server
	hop cannot reset anything.

	The one piece of scarcity in this game that is not the clock: every shelf (KartStockConfig,
	StockShopConfig, HourlyShopConfig) rotates on time and nothing ever runs out. An item is limited by
	carrying a `Limited` count in its own config -- today only KartSkinConfig -- and this service is
	what makes that number true.
]]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local KartSkinConfig = require(Config.KartSkinConfig)

local LimitedStockService = {}

-- Renaming this orphans every sale ever made. See docs/monetization.md.
local STORE_NAME = "LimitedStock_v1"

-- How often an untouched count is re-read, for the copies OTHER servers sold. A number that only
-- moves 250 times in the item's life does not need polling any harder than this.
local REFRESH_PERIOD = 60

local store: DataStore? = nil
local sold: { [string]: number } = {}
-- Nothing has been read yet. A failed read must not read as "sold out" -- refusing every buyer over a
-- DataStore blip is worse than the handful of copies an over-sell costs -- so an unknown count
-- answers with the full supply and the claim below is what actually enforces the cap.
local known: { [string]: boolean } = {}

local function limitedIds(): { string }
	return KartSkinConfig.limitedIds()
end

local function limitOf(id: string): number?
	return KartSkinConfig.limitOf(id)
end

-- What the client is told: id -> copies left. Only limited items appear, so a client with an empty
-- table has nothing to gate.
local function payload(): { [string]: number }
	local out: { [string]: number } = {}
	for _, id in limitedIds() do
		out[id] = LimitedStockService.remaining(id)
	end
	return out
end

local function broadcast()
	local out = payload()
	for _, player in Players:GetPlayers() do
		Network:FireClient("LimitedStockUpdate", player, out)
	end
end

local function read(id: string): boolean
	if not store then
		return false
	end
	local ok, record = pcall(function()
		return (store :: DataStore):GetAsync(id)
	end)
	if not ok then
		warn(`[LimitedStock] could not read {id}: {record}`)
		return false
	end
	sold[id] = if type(record) == "table" then tonumber(record.sold) or 0 else 0
	known[id] = true
	return true
end

-- Copies left. Never negative, and never below zero even if a record somehow oversold.
function LimitedStockService.remaining(id: string): number
	local limit = limitOf(id)
	if not limit then
		return math.huge
	end
	if not known[id] then
		return limit
	end
	return math.max(0, limit - (sold[id] or 0))
end

function LimitedStockService.isSoldOut(id: string): boolean
	return LimitedStockService.remaining(id) <= 0
end

-- Take one copy for `userId`. Returns whether a copy is now theirs, and how many are left.
--
-- `true` from a buyer who already holds one: the ledger is the authority on who the copies went to,
-- so re-running a receipt cannot spend a second one. A store that cannot be reached returns true as
-- well, for the same reason the read does -- the alternative is taking Robux and handing over
-- nothing.
function LimitedStockService.claim(userId: number, id: string): (boolean, number)
	local limit = limitOf(id)
	if not limit then
		return true, math.huge
	end
	if not store then
		return true, LimitedStockService.remaining(id)
	end
	local key = tostring(userId)
	local granted = false
	local ok, err = pcall(function()
		(store :: DataStore):UpdateAsync(id, function(record)
			local current = if type(record) == "table" then record else { sold = 0, buyers = {} }
			current.sold = tonumber(current.sold) or 0
			current.buyers = if type(current.buyers) == "table" then current.buyers else {}
			if current.buyers[key] then
				granted = true
				return nil -- already theirs; leave the record untouched
			end
			if current.sold >= limit then
				return nil
			end
			current.sold += 1
			current.buyers[key] = true
			granted = true
			return current
		end)
	end)
	if not ok then
		warn(`[LimitedStock] could not claim {id} for {userId}: {err}`)
		return true, LimitedStockService.remaining(id)
	end
	read(id)
	broadcast()
	return granted, LimitedStockService.remaining(id)
end

function LimitedStockService:Init()
	Network.getRemoteFunction("LimitedStock")
	Network.getRemoteEvent("LimitedStockUpdate")
end

function LimitedStockService:Start()
	local ids = limitedIds()
	if #ids == 0 then
		return
	end
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(STORE_NAME)
	end)
	if ok then
		store = result
	else
		warn(`[LimitedStock] no DataStore; every limited item reads as fully in stock: {result}`)
	end

	Network.getRemoteFunction("LimitedStock").OnServerInvoke = function()
		return payload()
	end

	task.spawn(function()
		while true do
			local moved = false
			for _, id in ids do
				local before = sold[id]
				if read(id) and sold[id] ~= before then
					moved = true
				end
			end
			if moved then
				broadcast()
			end
			task.wait(REFRESH_PERIOD)
		end
	end)
end

return LimitedStockService
