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

-- An already-owned catalogue item pays back what was spent instead. A developer product is
-- consumable -- Roblox will happily sell the same kart twice -- and the prompt gate only covers the
-- buyer's own client, not a gift to someone who already has it. Paying nothing back would be taking
-- Robux for nothing.
for _, entry in Catalog.entries() do
	local handler: Handler
	handler = function(player, receipt)
		local mine = receipt.PlayerId == player.UserId
		if Catalog.grant(player, entry.kind, entry.id) then
			-- A gift routes the RECIPIENT through as `player` while the receipt still names the payer, so
			-- that case is announced by the gift callback instead -- it is the only one that knows both
			-- names, and "you bought it" is the wrong sentence for a present.
			if mine then
				Import("ChatAnnounce").bought(player, entry.kind, entry.id)
				Notify.granted(player, { { kind = entry.kind, id = entry.id } })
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
		warn(`[Monetization] {player.Name} already owned {entry.kind}/{entry.id}; refunded {refund} Volts`)
	end
	register(entry.product, handler)
	if entry.productId then
		handlers[entry.productId] = handler
	end
end

return handlers
