--!strict

--@title: ProductHandlers
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Per developer-product receipt handlers, keyed by exact product name. Called once per successful
	purchase (deduplicated via profile.Data.PurchaseIdCache). For gifts the player argument is the
	recipient, so awards land on the right player.

	Nothing is written here by hand: the rows are built from ShopConfig.Products (bundles, Volts
	packs) and from Catalog (every priced kart, ability, paint and skin). Each also registers its
	"Gift: <name>" twin.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

type ReceiptInfo = {
	PurchaseId: number,
	PlayerId: number,
	ProductId: number,
	PlaceIdWherePurchased: number,
	CurrencySpent: number,
	CurrencyType: Enum.CurrencyType,
	ProductPurchaseChannel: Enum.ProductPurchaseChannel,
}

local Config = ReplicatedStorage.Config
local ShopConfig = require(Config.ShopConfig)
local PriceConfig = require(Config.PriceConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local Catalog = require(script.Parent.Catalog)
local Grants = require(script.Parent.Grants)
local Notify = require(script.Parent.Notify)

type Handler = (player: Player, receipt: ReceiptInfo) -> ()

-- Keyed by product name, and additionally by product id for the rows CatalogKinds pins one to --
-- those carry a free-form dashboard name that no convention can reproduce.
local handlers: { [string | number]: Handler } = {}

-- Both halves of a product: the buy and its gift twin award identically, the gift flow just routes
-- the recipient through as `player`.
local function register(name: string, handler: Handler)
	handlers[name] = handler
	handlers[ShopConfig.giftName(name)] = handler
end

for _, entry in ShopConfig.Products do
	local handler: Handler = function(player, receipt)
		local report = Grants.apply(player, entry.grant, entry.product)
		-- Not on a GIFT, where `player` is the recipient while the receipt still names the payer: the
		-- gift flow tells them who it was from, and "Purchase Complete" is the wrong sentence for a
		-- present someone else paid for.
		if receipt.PlayerId == player.UserId then
			Notify.granted(player, Grants.rewardsOf(report))
		end
	end
	register(entry.product, handler)
	if entry.id then
		handlers[entry.id] = handler -- pinned: a rename on the dashboard must not orphan the receipt
	end
end

-- An already-owned catalogue item lands as a SPARE, and pays back what was spent only where no spare
-- can be minted. A developer product is consumable -- Roblox will happily sell the same kart twice --
-- and the prompt gate deliberately allows a duplicate bought for yourself (Catalog.canBuy `spareOk`).
-- Either way the buyer ends up holding something: taking Robux for nothing is the one outcome barred.
for _, entry in Catalog.entries() do
	local handler: Handler
	handler = function(player, receipt)
		local mine = receipt.PlayerId == player.UserId
		-- Claim BEFORE the grant, and only for someone who does not already hold one: the ledger is
		-- keyed on the buyer, so re-running a receipt cannot spend a second copy, but an owner buying
		-- their own skin again would spend one and then be refunded for it.
		local limited = Catalog.isLimited(entry.kind, entry.id) and not Catalog.owns(player, entry.kind, entry.id)
		if limited and not Import("LimitedStockService").claim(player.UserId, entry.id) then
			-- The prompt was open when the last copy went. Paid back rather than oversold: the count is
			-- the whole point of the item, and 251 of a 250 is a broken promise to everyone holding one.
			local refund = math.max(0, math.floor((receipt.CurrencySpent or 0) * PriceConfig.Conversion.VoltsPerRobux))
			if refund > 0 then
				Import("DataService"):Increment(player, "Coins", refund)
				Import("Analytics").earnedVolts(player, refund, AnalyticsConfig.Transaction.DuplicateRefund, entry.product)
			end
			if mine then
				Notify.refunded(player, entry.kind, entry.id, refund)
			end
			warn(`[Monetization] {entry.kind}/{entry.id} sold out before {player.Name}'s receipt; refunded {refund} Volts`)
			return
		end
		if Catalog.grant(player, entry.kind, entry.id) then
			-- A gift routes the RECIPIENT through as `player` while the receipt still names the payer, so
			-- the gift callback is what announces that one: it is the only one knowing both names.
			if mine then
				Notify.granted(player, { { kind = entry.kind, id = entry.id } })
			end
			return
		end
		-- A second copy is a SPARE in the backpack -- the same tradeable token a Volts duplicate mints
		-- (docs/trading.md) -- so the buyer gets an object rather than their money back. The refund below
		-- is what is left for the cases that can mint nothing: a spray, or a full inventory.
		if Grants.spare(player, entry.kind, entry.id, AnalyticsConfig.RewardSource.Purchase) then
			if mine then
				Notify.granted(player, { { kind = entry.kind, id = entry.id, duplicate = true } })
			end
			return
		end
		local refund = math.max(0, math.floor((receipt.CurrencySpent or 0) * PriceConfig.Conversion.VoltsPerRobux))
		if refund > 0 then
			Import("DataService"):Increment(player, "Coins", refund)
			Import("Analytics").earnedVolts(player, refund, AnalyticsConfig.Transaction.DuplicateRefund, entry.product)
		end
		if mine then
			-- The buyer paid Robux and owns nothing new. Said out loud, on the screen: the warning below
			-- goes to a console they cannot see, which left the purchase looking like it did nothing.
			Notify.refunded(player, entry.kind, entry.id, refund)
		end
		warn(`[Monetization] {player.Name} already owned {entry.kind}/{entry.id}; no spare could be minted; refunded {refund} Volts`)
	end
	register(entry.product, handler)
	if entry.productId then
		handlers[entry.productId] = handler
	end
end

-- The streak buy-back is not a grant: it writes the profile's own streak back, one product per rung
-- of the ladder it shares with the Volts price. Pinned by id only -- these carry dashboard names no
-- convention reproduces, and the service answers the buyer on its own remote.
for _, productId in PriceConfig.StreakRecoverProducts do
	handlers[productId] = function(player, receipt)
		Import("StreakRecoverService").grantPaid(player, receipt)
	end
end

return handlers
