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

ItemShopConfig.Listings = {
	{ itemId = "crate_basic", cost = 250 },
	-- crate_gold is deliberately ABSENT: the Exclusive Wheel is sold for Robux (ShopConfig.Products,
	-- shelf "wheels"). A Volt price here would put the same crate on two currencies, and this table is
	-- what ShopService checks -- listing it is what makes it sellable at all.
	{ itemId = "volt_cache", cost = 60 },
} :: { { itemId: string, cost: number } }

function ItemShopConfig.costOf(itemId: string): number?
	for _, listing in ItemShopConfig.Listings do
		if listing.itemId == itemId then
			return listing.cost
		end
	end
	return nil
end

return ItemShopConfig
