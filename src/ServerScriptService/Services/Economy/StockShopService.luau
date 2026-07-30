--@title: StockShopService
--[[@description:
	The rotating ability shelf behind the StockShop panel: what is on sale this cycle, and how many are
	LEFT. The shelf itself is clock-derived (StockShopConfig.shelfAt), so no cursor is stored -- the
	service publishes what the current instant implies and sleeps to the next boundary, which means a
	restart resumes mid-cycle instead of starting a fresh shelf.

	What it does own is SPENT stock: a unit sold is a unit gone until the shelf resets. That count is
	per server and in memory -- a shelf of 8 is 8 here, not 8 across the game. Global scarcity needs a
	MemoryStore and a very different failure story (docs/scale.md).

	Volts buys are stock-enforced end to end: reserve, AbilityService.BuyWithVolts, release on refusal.
	ROBUX buys go out through the normal catalogue prompt and are counted when the grant lands, because
	once Roblox has taken the money the grant cannot be refused -- stock gates the BUTTON, and the last
	unit can still be oversold by a payment already in flight. Same rule the duplicate-refund path in
	ProductHandlers works to.

	Remotes:
		StockShelf       (RF)     -> { cycle, resetsAt, offers = { { slot, abilityId, volts, robux, rarity, stock, left } } }
		StockShelfUpdate (S->C)   same payload, broadcast on a reset or a sale
		StockBuyRequest  (C->S)   slot
		StockBuyResult   (S->C)   ok, abilityId, reason
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local StockShopConfig = require(Config.StockShopConfig)
local CatalogKinds = require(Config.CatalogKinds)
local AbilityConfigs = require(Shared.Abilities)
local Import = require(script:FindFirstAncestor("Services").Import)

local StockShopService = {}

-- Buys per second. Every one of these writes to a profile, and a human presses a card once.
local BUY_RATE = 2

local pool: { string } = {}
local cycle = -1
local resetsAt = 0
local offers: { StockShopConfig.Offer } = {}
local left: { [number]: number } = {} -- slot -> units remaining this cycle

local function payload(): any
	local rows = {}
	for _, offer in offers do
		table.insert(rows, {
			slot = offer.slot,
			abilityId = offer.abilityId,
			volts = offer.volts,
			robux = offer.robux,
			rarity = offer.rarity,
			stock = offer.stock,
			left = left[offer.slot] or 0,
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
		left = {}
		for _, offer in offers do
			left[offer.slot] = offer.stock
		end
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

local function reply(player: Player, ok: boolean, abilityId: string, reason: string?)
	Network:FireClient("StockBuyResult", player, ok, abilityId, reason or "")
end

local function buyWithVolts(player: Player, slot: number)
	local offer = offerAt(slot)
	if not offer then
		return reply(player, false, "", "not-on-shelf")
	end
	local remaining = left[slot] or 0
	if remaining <= 0 then
		return reply(player, false, offer.abilityId, "sold-out")
	end
	-- Reserved BEFORE the purchase, not after: the buy yields (profile writes), and two presses landing
	-- either side of that yield would both read the same remaining count and both go through.
	left[slot] = remaining - 1
	local reservedIn = cycle
	local ok, reason = Import("AbilityService").BuyWithVolts(player, offer.abilityId)
	if not ok then
		-- Only back into the shelf the reservation was taken from: a reset during the yield has already
		-- rolled fresh counts, and handing one back there would invent a unit.
		if cycle == reservedIn then
			left[slot] = (left[slot] or 0) + 1
		end
		return reply(player, false, offer.abilityId, reason)
	end
	reply(player, true, offer.abilityId)
	broadcast()
end

-- A Robux purchase of a shelved ability spends a unit too, or the shelf would only ever run out of
-- Volts stock. The product name is the shelf's own -- CatalogKinds owns that spelling, so a rename
-- can't silently stop matching here.
local function countProductPurchase(productName: string)
	for _, offer in offers do
		if CatalogKinds.productName("Abilities", offer.abilityId) == productName then
			local remaining = left[offer.slot] or 0
			if remaining > 0 then
				left[offer.slot] = remaining - 1
				broadcast()
			end
			return
		end
	end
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

	Import("MonetizationService").OnProductPurchased:Connect(function(_player, productName)
		if type(productName) == "string" then
			countProductPurchase(productName)
		end
	end)

	task.spawn(function()
		while true do
			task.wait(refresh())
		end
	end)
end

return StockShopService
