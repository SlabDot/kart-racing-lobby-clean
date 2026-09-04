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
-- A TEMPORARY ability, handed over as a tradeable token rather than as ownership (Config/TokenConfig).
-- `minutes` must be one of TokenConfig.Durations (15 / 30 / 60). Name an `ability` to promise a
-- specific one, or a `rarity` to roll one of that tier the player does not already own -- which is
-- what a ladder step wants, since the prize has to still mean something at level 15 and at level 90.
export type Rental = { minutes: number, rarity: string?, ability: string? }

export type Grant = {
	volts: number?,
	items: { [string]: number }?, -- ItemConfig id -> quantity
	rentals: { Rental }?,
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
	-- The dashboard product id, when it is known. A PIN, not a requirement: the price lookup and the
	-- receipt handler prefer it, so a product renamed on the dashboard keeps paying out. The purchase
	-- prompt still resolves by name.
	id: number?,
	hidden: boolean?, -- still honoured on a receipt, just not listed (retired / off-menu products)
	-- Which surface sells this row, when it is NOT the Volts shelf. A shelved row still reaches the
	-- storefront (that is where its price comes from); it is simply not a Volt pack, so the pack cards
	-- skip it. NOT `hidden`: hidden rows are left out of the payload entirely and would price at "…"
	-- forever wherever they are actually sold.
	shelf: string?,
	grant: Grant,
}

export type Gamepass = Card & {
	name: string, -- the key used everywhere else (HasGamepass, awards, gifting)
	id: number, -- Roblox gamepass asset id; 0 until it exists on the dashboard
	-- The pass this one SUPERSEDES. Owning it answers HasGamepass for the older name too, so a pass
	-- taken off sale keeps working for the people who bought it while new buyers get the replacement
	-- and every perk written against the old name keeps reading true.
	replaces: string?,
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
-- Bottom). A pack only reaches the shelf once its product exists on the dashboard -- by `id` where
-- one is pinned, by `product` name otherwise -- so a typo is an invisible card, not a broken one.
ShopConfig.Products = {
	-- `product` is our KEY for the row (handlers, gifting, the client's buy request) and `id` is the
	-- dashboard product. The dashboard name is free-form and need not match `product`, which is why a
	-- pinned `id` is what gets prompted and priced; `title` is only what the card says.
	--
	-- The titles are a SIZE LADDER (Small..Ultra) rather than the amount they pay: the card draws the
	-- figure in its own Amount slot, so a title repeating it said the same number twice and left the
	-- five cards with no names to tell each other apart by.
	{
		product = "VoltPack1",
		id = 3612562066,
		title = "Small Volt Pack",
		icon = "⚡",
		rarity = "Common",
		grant = { volts = 80 },
	},
	{
		product = "VoltPack2",
		id = 3625481139,
		title = "Medium Volt Pack",
		icon = "⚡",
		rarity = "Common",
		grant = { volts = 250 },
	},
	{
		product = "VoltPack3",
		id = 3625482465,
		title = "Large Volt Pack",
		icon = "⚡",
		rarity = "Rare",
		grant = { volts = 525 },
	},
	{
		product = "VoltPack4",
		id = 3625483727,
		title = "Mega Volt Pack",
		icon = "⚡",
		rarity = "Epic",
		grant = { volts = 1200 },
	},
	{
		product = "VoltPack5",
		id = 3625484738,
		title = "Ultra Volt Pack",
		icon = "💛",
		tag = "BEST VALUE",
		rarity = "Legendary",
		grant = { volts = 2500 },
	},
	-- The Exclusive Skin Wheel is sold for ROBUX, one product per bulk tier -- the Basic Skin Wheel is
	-- the Volts crate and this is the one you pay for, which is what keeps the two shelves from being
	-- the same purchase at two prices. `shelf` keeps them off the Volts cards; the wheel card is where
	-- they are drawn, priced from the dashboard like every other product. Until a product of the EXACT
	-- name exists there the card reads as unavailable rather than prompting nothing.
	{
		product = "One Exclusive Wheel",
		id = 3697201746,
		title = "Exclusive Skin Wheel",
		icon = "🎁",
		rarity = "Epic",
		shelf = "wheels",
		grant = { items = { crate_gold = 1 } },
	},
	{
		product = "Three Exclusive Wheels",
		id = 3697206516,
		title = "Exclusive Skin Wheel ×3",
		icon = "🎁",
		rarity = "Epic",
		shelf = "wheels",
		grant = { items = { crate_gold = 3 } },
	},
	{
		product = "Eight Exclusive Wheels",
		id = 3697214128,
		title = "Exclusive Skin Wheel ×8",
		icon = "🎁",
		tag = "BEST VALUE",
		rarity = "Legendary",
		shelf = "wheels",
		grant = { items = { crate_gold = 8 } },
	},
	-- The stock shop's Restock button: a fresh ability shelf for the buyer alone, until the cycle turns
	-- over. `shelf` keeps it off the Volt-pack cards while still reaching the storefront, which is what
	-- the button reads to know the product exists -- no price is drawn on our side, so the Robux dialog
	-- is where the cost is read.
	{
		product = "Ability Restock",
		id = 3709115839, -- dashboard name: "Restock"
		title = "Ability Restock",
		icon = "🔄",
		rarity = "Epic",
		shelf = "stock",
		grant = {
			-- The one grant that isn't an item. Required lazily inside the call because this config is
			-- shared and the service is not: a grant only ever runs on the server, off a receipt.
			fn = function(player: Player)
				local Services = game:GetService("ServerScriptService"):WaitForChild("Services")
				require(Services.Import)("StockShopService").Restock(player)
			end,
		},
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
	-- The two shop BUNDLES. Passes rather than products because everything in them is permanent, and
	-- because a pass is the one purchase Roblox will re-award by itself if a grant is ever missed.
	-- VIP Bundle SUPERSEDES the older VIP pass: that row stays (a pass cannot be un-sold to the people
	-- who already bought it) and `replaces` is what makes owning the bundle answer for it.
	{
		name = "SlimeBundle",
		id = 1940707516,
		giftProductId = 3703048100,
		title = "Slime Bundle",
		icon = "🟢",
		rarity = "Epic",
		grant = { abilities = { "SlimeThrow" }, modelSkins = { "Kart5_Slime" }, paints = { "Slime" } },
	},
	{
		name = "VIPBundle",
		id = 1941307417,
		giftProductId = 3703048446,
		title = "VIP Bundle",
		icon = "👑",
		rarity = "Legendary",
		replaces = "VIP",
		-- The card's third line, the [VIP] nametag, is a ROLE and not a grant: it is something the
		-- pass keeps being rather than something handed over once. See docs/roles-and-tags.md.
		grant = { modelSkins = { "Kart5_VIP" }, paints = { "VIP" } },
	},
} :: { Gamepass }

-- The pinned dashboard id for a row, where it has one. `product` is our key, but the dashboard NAME
-- is free-form and is not required to match it, so prompting by name alone finds nothing.
function ShopConfig.productId(product: string): number?
	for _, row in ShopConfig.Products do
		if row.product == product then
			return row.id
		end
	end
	return nil
end

-- The name a gift of `product` is sold under. Gifting prompts a SECOND product at the same price so
-- the receipt can name a recipient, and both halves must agree on the string.
function ShopConfig.giftName(product: string): string
	return "Gift: " .. product
end

-- WHICH PASS HANDS THIS OVER, if any. `kind` is a CatalogKinds kind and `id` its item.
--
-- Read out of the grants rather than written down a second time on each item. Bundle content is the
-- one thing with no buy button anywhere -- it is kept off the crates and off the rotating shelves on
-- purpose -- so a locked VIP spray or Slime kart would otherwise be a card with a price of nothing and
-- no way to act on it. This is what lets every surface say where it DOES come from, and it cannot
-- drift: change what a bundle grants and the pointer follows.
local GRANT_FIELD = {
	Karts = "karts",
	Abilities = "abilities",
	Paints = "paints",
	ModelSkins = "modelSkins",
	AbilitySkins = "abilitySkins",
}

function ShopConfig.passGranting(kind: string, id: string): Gamepass?
	local field = GRANT_FIELD[kind]
	if not field then
		return nil
	end
	for _, pass in ShopConfig.Gamepasses do
		for _, granted in ((pass.grant :: any) or {})[field] or {} do
			if granted == id then
				return pass
			end
		end
	end
	return nil
end

return ShopConfig
