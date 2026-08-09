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

-- Five packs, in the order the authored cards read them (Shop.Main.Volts, three on Top then two on
-- Bottom). A pack only reaches the shelf once a developer product of the SAME name exists on the
-- dashboard: Storefront lists by name, so a typo here is an invisible card rather than a broken one.
ShopConfig.Products = {
	{
		product = "80 Volts",
		title = "Volts Pack",
		icon = "⚡",
		rarity = "Common",
		grant = { volts = 80 },
	},
	{
		product = "250 Volts",
		title = "Volts Pack",
		icon = "⚡",
		rarity = "Common",
		grant = { volts = 250 },
	},
	{
		product = "525 Volts",
		title = "Volts Pack",
		icon = "⚡",
		rarity = "Rare",
		grant = { volts = 525 },
	},
	{
		product = "1200 Volts",
		title = "Volts Pack",
		icon = "⚡",
		rarity = "Epic",
		grant = { volts = 1200 },
	},
	{
		product = "2500 Volts",
		title = "Volts Pack",
		icon = "💛",
		tag = "BEST VALUE",
		rarity = "Legendary",
		grant = { volts = 2500 },
	},
	-- Retired ladders. A dashboard product cannot be deleted, only taken off sale, and an unhandled
	-- receipt is retried forever -- so every product ever sold keeps a row here to be honoured on
	-- arrival. `hidden` only takes it off the shelf.
	{
		product = "500 Volts",
		title = "500 Volts",
		icon = "⚡",
		hidden = true,
		grant = { volts = 500 },
	},
	{
		product = "2750 Volts",
		title = "2750 Volts",
		icon = "⚡",
		hidden = true,
		grant = { volts = 2750 },
	},
	{
		product = "12000 Volts",
		title = "12000 Volts",
		icon = "💛",
		hidden = true,
		grant = { volts = 12000 },
	},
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
