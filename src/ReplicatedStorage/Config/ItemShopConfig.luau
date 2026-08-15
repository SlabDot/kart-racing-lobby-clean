--!strict
--@title: ItemShopConfig
--[[@description:
	What the lobby item shop sells (itemId + Volt cost), in display order, and the sell-back
	rate. Buying grants the item via InventoryService; selling removes it and pays
	floor(ItemConfig value * SellRate). Mirrors AbilityShopConfig's data-driven shape.
]]

local ItemShopConfig = {}

-- Fraction of an item's ItemConfig.value returned when sold.
ItemShopConfig.SellRate = 0.5

-- `bulk` is the TOTAL for that quantity, not a per-unit rate. A discount tier has to be one authored
-- number: 139 for three does not divide evenly, and a per-unit rate rounded back out is how the button
-- ends up showing a different price than the debit takes.
ItemShopConfig.Listings = {
	{ itemId = "crate_basic", cost = 49, bulk = { [3] = 139, [5] = 229 } },
	-- crate_gold is deliberately ABSENT: the Exclusive Skin Wheel is sold for Robux (ShopConfig.Products,
	-- shelf "wheels"). A Volt price here would put the same crate on two currencies, and this table is
	-- what ShopService checks -- listing it is what makes it sellable at all.
	{ itemId = "volt_cache", cost = 60 },
} :: { { itemId: string, cost: number, bulk: { [number]: number }? } }

-- What a Robux-only item is MEANT to cost. Nothing here charges anyone -- the Roblox dashboard product
-- owns the real price (ShopConfig.Products, shelf "wheels"), and this is the copy the game can do
-- arithmetic against: valuing a duplicate rolled out of a wheel needs a number at grant time, and a
-- product fetch is async, fallible, and currently answers 1 R$ because the products are placeholders.
-- KEEP IN STEP with the dashboard.
ItemShopConfig.RobuxCost = {
	crate_gold = 149,
} :: { [string]: number }

local function listingOf(itemId: string)
	for _, listing in ItemShopConfig.Listings do
		if listing.itemId == itemId then
			return listing
		end
	end
	return nil
end

-- The price of ONE. Everything that values an item rather than charging for it reads this.
function ItemShopConfig.costOf(itemId: string): number?
	local listing = listingOf(itemId)
	return if listing then listing.cost else nil
end

-- What `qty` costs IN TOTAL, and the only number a buy may charge. The client shows this and the
-- server debits it, so a bulk tier can never be advertised at one price and taken at another.
function ItemShopConfig.totalCostOf(itemId: string, qty: number?): number?
	local listing = listingOf(itemId)
	if not listing then
		return nil
	end
	local n = math.max(1, math.floor(tonumber(qty) or 1))
	local bulk = listing.bulk
	return (bulk and bulk[n]) or listing.cost * n
end

function ItemShopConfig.robuxCostOf(itemId: string): number?
	return ItemShopConfig.RobuxCost[itemId]
end

return ItemShopConfig
