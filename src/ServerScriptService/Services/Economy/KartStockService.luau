--@title: KartStockService
--[[@description:
	Which karts the garage is selling this cycle. The shelf is clock-derived (KartStockConfig.shelfAt),
	so no cursor is stored -- the service publishes what the current instant implies and sleeps to the
	next boundary, which means a restart resumes mid-cycle instead of starting a fresh shelf, and every
	server is selling the same karts.

	Scarcity is the CLOCK, not a unit count: a shelved kart never runs out, so there is nothing
	per-server for a server hop to reset. It does NOT own the purchase -- KartShopService validates and
	grants, and asks canBuy() first.

	Remotes:
		KartShelf       (RF)   -> { cycle, resetsAt, offers = { { slot, kartId, volts, robux, rarity } } }
		KartShelfUpdate (S->C) same payload, broadcast on a reset
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local Signal = require(Shared.Signal)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)
local KartStockConfig = require(Config.KartStockConfig)

local KartStockService = {}

local pool: { string } = {}
local cycle = -1
local resetsAt = 0
local offers: { KartStockConfig.Offer } = {}

-- Karts the shelf must carry whatever the clock rolled, keyed by whoever is holding them there (an
-- admin's Set, an event). Runtime only: it is a lever, not a schedule, and it lasts as long as the
-- server does. Same shape as StockShopService's, so the two shelves behave alike.
local pinned: { [string]: string } = {}

local function pinnedIds(): { string }
	local out: { string } = {}
	for _, id in pinned do
		if not table.find(out, id) then
			table.insert(out, id)
		end
	end
	return out
end

-- The shelf as everyone sees it. A pinned kart REPLACES THE LAST slot rather than taking the first:
-- the clock's picks keep the slots they drew, and only the tail is the admin's. Front-loading it moved
-- everything the shelf was already showing, so a pin changed three cards instead of one.
--
-- Same shape as the Force event putting a forced ability in the LAST loadout slot: what was already
-- there stays where it was, and the thing being imposed is the one that gives way.
local function shelved(): { KartStockConfig.Offer }
	local ids = pinnedIds()
	if #ids == 0 then
		return offers
	end
	local out: { KartStockConfig.Offer } = {}
	local isPinned: { [string]: boolean } = {}
	for _, id in ids do
		isPinned[id] = true
	end
	-- However many slots the pins do not need. More pins than slots is all pins.
	local room = math.max(0, KartStockConfig.Slots - #ids)
	for _, offer in offers do
		if #out >= room then
			break
		end
		-- A pinned kart the clock ALSO rolled would otherwise appear twice, once in each half.
		if not isPinned[offer.kartId] then
			table.insert(out, {
				slot = #out + 1,
				kartId = offer.kartId,
				volts = offer.volts,
				robux = offer.robux,
				rarity = offer.rarity,
			})
		end
	end
	for _, id in ids do
		if #out >= KartStockConfig.Slots then
			break
		end
		table.insert(out, {
			slot = #out + 1,
			kartId = id,
			volts = KartStockConfig.voltsOf(id),
			robux = KartStockConfig.robuxOf(id),
			rarity = KartStockConfig.rarityOf(id),
		})
	end
	return out
end

local function payload(): any
	local rows = {}
	for _, offer in shelved() do
		table.insert(rows, {
			slot = offer.slot,
			kartId = offer.kartId,
			volts = offer.volts,
			robux = offer.robux,
			rarity = offer.rarity,
		})
	end
	return { cycle = cycle, resetsAt = resetsAt, offers = rows }
end

-- Fires with the same payload the clients get, for server-side consumers of the shelf (the lobby
-- stand swaps its display karts off this rather than polling the clock itself).
KartStockService.Changed = Signal.New()

local function broadcast()
	local data = payload()
	Network:FireAllClients("KartShelfUpdate", data)
	KartStockService.Changed:Fire(data)
end

-- The shelf as it stands, for anything that starts after the first refresh and would otherwise wait
-- a whole cycle for its first Changed.
function KartStockService.current(): any
	return payload()
end

-- Rebuilds the shelf if `now` belongs to a cycle we haven't drawn yet. Returns the seconds until the
-- next reset either way, so the caller can sleep to the boundary rather than poll.
local function refresh(): number
	local now = os.time()
	local current, endsAt = KartStockConfig.cycleAt(now)
	if current ~= cycle then
		cycle = current
		resetsAt = endsAt
		offers = KartStockConfig.shelfAt(cycle, pool)
		broadcast()
	end
	return math.max(1, resetsAt - now)
end

local function isShelved(kartId: string): boolean
	for _, offer in shelved() do
		if offer.kartId == kartId then
			return true
		end
	end
	return false
end

-- A kart the shelf is allowed to carry: purchasable and not filtered out. Anything else is either a
-- starter or deliberately excluded, and neither is ever gated.
local function isSellable(kartId: string): boolean
	for _, id in pool do
		if id == kartId then
			return true
		end
	end
	return false
end

-- Whether `kartId` can be bought right now. Only a kart the shelf CAN carry is gated: a starter, an
-- excluded kart or an empty pool answers true and always has.
function KartStockService.canBuy(kartId: string): boolean
	return not isSellable(kartId) or isShelved(kartId)
end

-- Hold `kartId` on the shelf until `key` calls it off with nil. Keyed so two holders cannot clear
-- each other; broadcasting is what makes the garage and the lobby stands repaint.
function KartStockService.setPin(key: string, kartId: string?)
	if pinned[key] == kartId then
		return
	end
	if kartId then
		pinned[key] = kartId
	else
		-- Removed, not blanked: pinnedIds walks the table, and an empty string would shelve nothing
		-- under a real-looking slot.
		pinned[key] = nil
	end
	broadcast()
end

function KartStockService.pinnedFor(key: string): string?
	return pinned[key]
end

function KartStockService:Init()
	Network.getRemoteFunction("KartShelf")
	Network.getRemoteEvent("KartShelfUpdate")
end

function KartStockService:Start()
	pool = KartStockConfig.poolFrom(KartConfigs.allKartIds())
	if #pool == 0 then
		warn("[KartStockService] no purchasable karts to shelve; every kart stays permanently in stock")
		return
	end
	refresh()

	Network.getRemoteFunction("KartShelf").OnServerInvoke = function()
		return payload()
	end

	task.spawn(function()
		while true do
			task.wait(refresh())
		end
	end)
end

return KartStockService
