--!strict
--@title: ShopConfig
--[[@description:
	The Robux storefront: its tabs, its developer products and its gamepasses, one row each. Shared --
	the client shop renders from it, the server grants from it. Karts / abilities / skins are NOT here;
	they are priced in PriceConfig and listed automatically. See docs/monetization.md.
]]

local ShopConfig = {}

-- What a purchase hands over. Every field is optional and they stack, so a bundle is one row.
-- `fn` is the escape hatch for anything the table can't say; it runs after the rest.
export type Grant = {
	volts: number?,
	items: { [string]: number }?, -- ItemConfig id -> quantity
	karts: { string }?,
	abilities: { string }?,
	paints: { string }?, -- KartShopConfig skin ids
	modelSkins: { string }?, -- KartSkinConfig skin ids
	abilitySkins: { string }?,
	fn: ((Player) -> ())?,
}

-- How a row draws as a shop card.
export type Card = {
	title: string,
	icon: string?,
	tag: string?, -- corner flash: "+10% BONUS", "BEST VALUE"
	rarity: string?, -- tints the card stroke; RarityConfig tier name
}

export type Product = Card & {
	product: string, -- EXACT developer-product name on the dashboard
	hidden: boolean?, -- still honoured on a receipt, just not listed (retired / off-menu products)
	grant: Grant,
}

export type Gamepass = Card & {
	name: string, -- the key used everywhere else (HasGamepass, awards, gifting)
	id: number, -- Roblox gamepass asset id; 0 until it exists on the dashboard
	giftProductId: number?, -- dev product at the same price; its receipt awards the pass to a friend
	grant: Grant?, -- one-off award the first time ownership is seen (perks read HasGamepass instead)
}

-- The shop's category rail, left to right. `source` picks where the tab's cards come from:
--   packs      -- ShopConfig.Products
--   gamepasses -- ShopConfig.Gamepasses
--   catalog    -- the CatalogKinds kinds named in `kinds`, sold for Robux
--   crates     -- ItemShopConfig listings that are loot boxes, sold for Volts
--   items      -- every other ItemShopConfig listing
-- The authored rail ships a fixed number of buttons; extra tabs are ignored and spare buttons hide.
ShopConfig.Tabs = {
	{ id = "Crates", title = "Crates", source = "crates" },
	{ id = "Volts", title = "Volts", source = "packs" },
	{ id = "Passes", title = "Passes", source = "gamepasses" },
	{ id = "Karts", title = "Karts", source = "catalog", kinds = { "Karts" } },
	{ id = "Abilities", title = "Powers", source = "catalog", kinds = { "Abilities" } },
	{ id = "Skins", title = "Skins", source = "catalog", kinds = { "Paints", "ModelSkins", "AbilitySkins" } },
	{ id = "Items", title = "Items", source = "items" },
}

ShopConfig.Products = {
	{
		product = "500 Volts",
		title = "500 Volts",
		icon = "⚡",
		rarity = "Common",
		grant = { volts = 500 },
	},
	{
		product = "2750 Volts",
		title = "2750 Volts",
		icon = "⚡",
		tag = "+10% BONUS",
		rarity = "Rare",
		grant = { volts = 2750 },
	},
	{
		product = "12000 Volts",
		title = "12000 Volts",
		icon = "💛",
		tag = "+20% BONUS",
		rarity = "Epic",
		grant = { volts = 12000 },
	},
	-- Predates the packs above and may still exist on the dashboard. Kept so a receipt for it is
	-- still honoured (an unhandled receipt is retried forever), hidden so it isn't offered again.
	{
		product = "100 Coins",
		title = "100 Volts",
		icon = "⚡",
		hidden = true,
		grant = { volts = 100 },
	},
} :: { Product }

ShopConfig.Gamepasses = {
	{
		name = "VIP",
		id = 1804496042,
		giftProductId = 3579708406,
		title = "VIP",
		icon = "👑",
		tag = "+250 VOLTS",
		rarity = "Legendary",
		grant = { volts = 250, modelSkins = { "Kart5_VIP" } },
	},
} :: { Gamepass }

-- The name a gift of `product` is sold under. Gifting prompts a SECOND product at the same price so
-- the receipt can name a recipient, and both halves must agree on the string.
function ShopConfig.giftName(product: string): string
	return "Gift: " .. product
end

return ShopConfig
