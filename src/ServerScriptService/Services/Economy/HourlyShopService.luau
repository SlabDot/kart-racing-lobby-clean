--@title: HourlyShopService
--[[@description:
	The shop's hourly shelf: two rows of five (paid skins + abilities on top, sprays below), and the
	paid skip-ahead. Clock-derived like StockShopService, with one difference -- a player can pay
	`HourlyShopConfig.RerollCost` Volts to jump their own shelf to the next draw before the hour is up.

	That makes the shelf PER PLAYER, so unlike the other two stock services this one publishes to one
	client at a time rather than broadcasting. The reroll count is the only stored state and it is
	dropped at the cycle boundary, so the shelf a player has paid their way to still expires on the
	clock like everyone else's.

	Robux offers (kart + ability skins) are NOT bought here. Those are dashboard products and the
	client prompts them straight through MonetizationController; this service only ever moves Volts,
	which is also what keeps the rate limit meaningful.

	Remotes:
		HourlyShelf        (RF)   -> { cycle, resetsAt, rerolls, rerollCost, paid = { Offer }, sprays = { Offer } }
		HourlyShelfUpdate  (S->C) same payload, sent to one player on a reset or a reroll
		HourlyBuyRequest   (C->S) row, slot
		HourlyRerollRequest(C->S) --
		HourlyShopResult   (S->C) ok, action, id, reason
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local HourlyShopConfig = require(Config.HourlyShopConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)
local Catalog = require(script.Parent.MonetizationService.Catalog)
local Import = require(script:FindFirstAncestor("Services").Import)

local HourlyShopService = {}

-- Buys per second. Every one writes a profile, and a human presses a card once.
local BUY_RATE = 2

local cycle = -1
local resetsAt = 0
-- userId -> how many times they have paid to skip ahead INSIDE the current cycle. Not on the profile:
-- it is worthless a minute later and reconciling a field that never outlives an hour is storage the
-- save path has to carry forever. A rejoin costs a player their skips, which is the same as the
-- shelf having moved on.
local rerolls: { [number]: number } = {}

local function shelfFor(player: Player)
	local n = rerolls[player.UserId] or 0
	return HourlyShopConfig.shelfFor(HourlyShopConfig.PAID, cycle, n),
		HourlyShopConfig.shelfFor(HourlyShopConfig.SPRAYS, cycle, n)
end

local function payload(player: Player): any
	local paid, sprays = shelfFor(player)
	local done = rerolls[player.UserId] or 0
	return {
		cycle = cycle,
		resetsAt = resetsAt,
		rerolls = done,
		-- The price of the NEXT one, not the ladder: the button shows one number, and sending the whole
		-- table would let the client pick the rung rather than read it.
		rerollCost = HourlyShopConfig.rerollCost(done),
		paid = paid,
		sprays = sprays,
	}
end

local function push(player: Player)
	Network:FireClient("HourlyShelfUpdate", player, payload(player))
end

local function reply(player: Player, ok: boolean, action: string, id: string, reason: string?)
	Network:FireClient("HourlyShopResult", player, ok, action, id, reason or "")
end

-- Rebuild if `now` belongs to a cycle we haven't drawn. Returns seconds to the next boundary so the
-- caller sleeps to it rather than polling.
local function refresh(): number
	local now = os.time()
	local current, endsAt = HourlyShopConfig.cycleAt(now)
	if current ~= cycle then
		cycle = current
		resetsAt = endsAt
		-- Everyone's skips die with the cycle they were bought in. Cleared BEFORE the push, or the
		-- payload would advertise a reroll count against a shelf that no longer honours it.
		table.clear(rerolls)
		for _, player in Players:GetPlayers() do
			push(player)
		end
	end
	return math.max(1, resetsAt - now)
end

local function offerAt(player: Player, row: string, slot: number): HourlyShopConfig.Offer?
	local paid, sprays = shelfFor(player)
	local list = if row == HourlyShopConfig.SPRAYS then sprays else paid
	return list[slot]
end

local function buy(player: Player, row: string, slot: number)
	local offer = offerAt(player, row, slot)
	if not offer then
		return reply(player, false, "buy", "", "not-on-shelf")
	end
	-- A Robux offer has no Volts price, and charging the converted one would sell a 799-Robux skin for
	-- Volts the economy never meant to accept. The client prompts those as products instead.
	if offer.volts <= 0 then
		return reply(player, false, "buy", offer.id, "not-for-volts")
	end
	local allowed, why = Catalog.canBuy(player, offer.kind, offer.id)
	if not allowed then
		return reply(player, false, "buy", offer.id, why)
	end

	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return reply(player, false, "buy", offer.id, "no-profile")
	end
	local volts = tonumber(DataService:Get(player, "Coins")) or 0
	if volts < offer.volts then
		return reply(player, false, "buy", offer.id, "not-enough-volts")
	end
	-- Charged only once the grant lands. Catalog.grant returns false when the player already owned it,
	-- and taking the Volts first would leave them paying for nothing on a race between two presses.
	if not Catalog.grant(player, offer.kind, offer.id, AnalyticsConfig.RewardSource.Purchase) then
		return reply(player, false, "buy", offer.id, "owned")
	end
	DataService:Increment(player, "Coins", -offer.volts)
	Import("Analytics").spentVolts(player, offer.volts, AnalyticsConfig.Transaction.ShopPurchase, offer.id)
	Import("ChatAnnounce").bought(player, offer.kind, offer.id)
	reply(player, true, "buy", offer.id)
	push(player) -- the card it was standing on now reads OWNED
end

local function reroll(player: Player)
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return reply(player, false, "reroll", "", "no-profile")
	end
	-- Priced off the count the SERVER holds, never off anything the client sent: the whole ladder is
	-- worth nothing if a player can ask to pay rung one forever.
	local cost = HourlyShopConfig.rerollCost(rerolls[player.UserId] or 0)
	local volts = tonumber(DataService:Get(player, "Coins")) or 0
	if volts < cost then
		return reply(player, false, "reroll", "", "not-enough-volts")
	end
	DataService:Increment(player, "Coins", -cost)
	Import("Analytics").spentVolts(player, cost, AnalyticsConfig.Transaction.ShopPurchase, "hourly_reroll")
	rerolls[player.UserId] = (rerolls[player.UserId] or 0) + 1
	reply(player, true, "reroll", "")
	push(player)
end

function HourlyShopService:Init()
	Network.getRemoteFunction("HourlyShelf")
	Network.getRemoteEvent("HourlyShelfUpdate")
	Network.getRemoteEvent("HourlyBuyRequest")
	Network.getRemoteEvent("HourlyRerollRequest")
	Network.getRemoteEvent("HourlyShopResult")
end

function HourlyShopService:Start()
	refresh()

	Network.getRemoteFunction("HourlyShelf").OnServerInvoke = function(player)
		return payload(player)
	end

	local buyLimit = RateLimit.New(BUY_RATE)
	Network.OnServerEvent("HourlyBuyRequest"):Connect(function(player, row, slot)
		if type(row) ~= "string" or type(slot) ~= "number" or slot ~= slot then
			return
		end
		if not buyLimit:CheckRate(player) then
			return
		end
		buy(player, row, math.clamp(math.floor(slot), 1, HourlyShopConfig.Slots))
	end)

	local rerollLimit = RateLimit.New(BUY_RATE)
	Network.OnServerEvent("HourlyRerollRequest"):Connect(function(player)
		if rerollLimit:CheckRate(player) then
			reroll(player)
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		rerolls[player.UserId] = nil
	end)

	task.spawn(function()
		while true do
			task.wait(refresh())
		end
	end)
end

return HourlyShopService
