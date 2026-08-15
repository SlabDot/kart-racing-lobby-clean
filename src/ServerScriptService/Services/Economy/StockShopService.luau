--@title: StockShopService
--[[@description:
	The rotating ability shelf behind the StockShop panel: what is on sale this cycle. The shelf is
	clock-derived (StockShopConfig.shelfAt), so no cursor is stored and nothing is per-server -- the
	service publishes what the current instant implies and sleeps to the next boundary, which means a
	restart resumes mid-cycle instead of starting a fresh shelf, and every server is on the same one.

	Scarcity is the CLOCK, not a unit count: nothing runs out, so there is no per-server remainder to
	disagree about and no reason to hop servers looking for a fresh one. A shelved ability is buyable
	until the reset takes it away.

	Remotes:
		StockShelf       (RF)     -> { cycle, resetsAt, offers = { { slot, abilityId, volts, robux, rarity } } }
		StockShelfUpdate (S->C)   same payload, broadcast on a reset
		StockBuyRequest  (C->S)   slot
		StockBuyResult   (S->C)   ok, abilityId, reason
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local StockShopConfig = require(Config.StockShopConfig)
local AbilityConfigs = require(Shared.Abilities)
local Import = require(script:FindFirstAncestor("Services").Import)

local StockShopService = {}

-- Buys per second. Every one of these writes to a profile, and a human presses a card once.
local BUY_RATE = 2

local pool: { string } = {}
local cycle = -1
local resetsAt = 0
local offers: { StockShopConfig.Offer } = {}

local function payload(): any
	local rows = {}
	for _, offer in offers do
		table.insert(rows, {
			slot = offer.slot,
			abilityId = offer.abilityId,
			volts = offer.volts,
			robux = offer.robux,
			rarity = offer.rarity,
		})
	end
	return { cycle = cycle, resetsAt = resetsAt, offers = rows }
end

local function broadcast()
	Network:FireAllClients("StockShelfUpdate", payload())
end

-- Rebuilds the shelf if `now` belongs to a cycle we haven't drawn yet. Returns the seconds until the
-- next reset either way, so the caller can sleep to the boundary rather than poll.
local function refresh(): number
	local now = os.time()
	local current, endsAt = StockShopConfig.cycleAt(now)
	if current ~= cycle then
		cycle = current
		resetsAt = endsAt
		offers = StockShopConfig.shelfAt(cycle, pool)
		broadcast()
	end
	return math.max(1, resetsAt - now)
end

local function offerAt(slot: number): StockShopConfig.Offer?
	for _, offer in offers do
		if offer.slot == slot then
			return offer
		end
	end
	return nil
end

local function isShelved(abilityId: string): boolean
	for _, offer in offers do
		if offer.abilityId == abilityId then
			return true
		end
	end
	return false
end

local function isSellable(abilityId: string): boolean
	for _, id in pool do
		if id == abilityId then
			return true
		end
	end
	return false
end

-- Whether `abilityId` can be bought with Volts right now, for the OTHER surfaces that sell the same
-- abilities (the garage's ability tab). Only an ability the shelf can carry is gated: a starter, an
-- excluded one or an empty pool answers true. Same shape as KartStockService.canBuy.
function StockShopService.canBuy(abilityId: string): boolean
	return not isSellable(abilityId) or isShelved(abilityId)
end

local function reply(player: Player, ok: boolean, abilityId: string, reason: string?)
	Network:FireClient("StockBuyResult", player, ok, abilityId, reason or "")
end

local function buyWithVolts(player: Player, slot: number)
	local offer = offerAt(slot)
	if not offer then
		return reply(player, false, "", "not-on-shelf")
	end
	local ok, reason = Import("AbilityService").BuyWithVolts(player, offer.abilityId)
	if not ok then
		return reply(player, false, offer.abilityId, reason)
	end
	reply(player, true, offer.abilityId)
end

function StockShopService:Init()
	Network.getRemoteFunction("StockShelf")
	Network.getRemoteEvent("StockShelfUpdate")
	Network.getRemoteEvent("StockBuyRequest")
	Network.getRemoteEvent("StockBuyResult")
end

function StockShopService:Start()
	pool = StockShopConfig.poolFrom(AbilityConfigs.playerIds())
	if #pool == 0 then
		warn("[StockShopService] no purchasable abilities to shelve; the stock shop stays empty")
		return
	end
	refresh()

	Network.getRemoteFunction("StockShelf").OnServerInvoke = function()
		return payload()
	end

	local buyLimit = RateLimit.New(BUY_RATE)
	Network.OnServerEvent("StockBuyRequest"):Connect(function(player, slot)
		if type(slot) ~= "number" or slot ~= slot then return end
		if not buyLimit:CheckRate(player) then return end
		buyWithVolts(player, math.floor(slot))
	end)

	task.spawn(function()
		while true do
			task.wait(refresh())
		end
	end)
end

return StockShopService
