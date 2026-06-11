--!strict
--@title: ShopConfig
--[[@description:
	Robux shop catalog, shared by the server (ProductHandlers awards Volts packs
	from this table) and the client ShopController (renders the same entries).

	VoltPacks: `product` must EXACTLY match a developer product's name on the
	Roblox dashboard — MonetizationService maps products by name at startup
	(Products.Init fetches the live catalog), so creating the dashboard products
	with these names is the only setup step. `amount` is the Volts granted.

	Gamepasses: names must exist in MonetizationService/GamepassList (which maps
	name -> gamepass id); join-time SyncAll + GamepassAwards already handle the
	granting side.
]]

return {
	-- productId is optional and only used by the client to show the Robux price
	-- (server-side purchase routing matches by NAME); fill in the dashboard ids
	-- when the products are created.
	VoltPacks = {
		{ product = "500 Volts", amount = 500, icon = "⚡", productId = nil :: number? },
		{ product = "2750 Volts", amount = 2750, icon = "⚡⚡", tag = "+10% BONUS", productId = nil :: number? },
		{ product = "12000 Volts", amount = 12000, icon = "💛", tag = "+20% BONUS", productId = nil :: number? },
	},

	Gamepasses = {
		{ name = "VIP", icon = "👑", blurb = "VIP badge + 250 Volts drop" },
	},
}
