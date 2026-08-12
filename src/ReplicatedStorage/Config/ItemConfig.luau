--!strict
--@title: ItemConfig
--[[@description: Item catalog (shared) for inventory/shop/crates. Each item: kind
	(crate|consumable|cosmetic|material), rarity, and Volt `value` (sell price). Add a row to
	register an item; the inventory/shop UIs render from this data. Profile stores only
	itemId -> quantity (Color3 etc. live here in config, never in the profile). ]]

export type Item = {
	name: string,
	icon: string, -- emoji: the fallback every item has
	-- Real art, where an item has some. An emoji is what an item wears when nobody drew it one; a row
	-- with an `image` renders as a picture instead, and the emoji stays as the fallback for any surface
	-- that can only draw text. Must be an Image asset id, never a Decal (a Decal renders blank).
	image: string?,
	rarity: string,
	kind: string,
	value: number, -- Volts gained when sold
	maxStack: number,
	desc: string,
}

local ItemConfig = {}

ItemConfig.Rarities = {
	Common = { order = 1, color = Color3.fromRGB(150, 160, 175) },
	Rare = { order = 2, color = Color3.fromRGB(80, 150, 240) },
	Epic = { order = 3, color = Color3.fromRGB(170, 90, 240) },
	Legendary = { order = 4, color = Color3.fromRGB(240, 180, 60) },
	Mythic = { order = 5, color = Color3.fromRGB(240, 80, 120) },
}

ItemConfig.Items = {
	volt_cache = { name = "Volt Cache", icon = "💰", rarity = "Common", kind = "consumable", value = 50, maxStack = 999, desc = "Pops into 50 Volts when used." },
	scrap = { name = "Scrap", icon = "⚙️", rarity = "Common", kind = "material", value = 10, maxStack = 999, desc = "Common crafting material." },

	-- The two wheels wear the SAME art the shop shelf sells them with (the cards' CanvasGroup.Icon), so
	-- the thing you bought and the thing in your bag are recognisably one object.
	crate_basic = { name = "Basic Skin Wheel", icon = "📦", image = "rbxassetid://132449477716346", rarity = "Rare", kind = "crate", value = 0, maxStack = 999, desc = "Spin for a random kart spray." },
	crate_gold = { name = "Exclusive Skin Wheel", icon = "🎁", image = "rbxassetid://78795702960791", rarity = "Legendary", kind = "crate", value = 0, maxStack = 999, desc = "Spin for a random ability skin." },

	sticker_flame = { name = "Flame Sticker", icon = "🔥", rarity = "Rare", kind = "cosmetic", value = 120, maxStack = 1, desc = "A fiery kart sticker." },
	sticker_bolt = { name = "Bolt Sticker", icon = "⚡", rarity = "Rare", kind = "cosmetic", value = 120, maxStack = 1, desc = "A lightning kart sticker." },
	trail_rainbow = { name = "Rainbow Trail", icon = "🌈", rarity = "Legendary", kind = "cosmetic", value = 600, maxStack = 1, desc = "Leave a rainbow behind you." },
	crown = { name = "Golden Crown", icon = "👑", rarity = "Mythic", kind = "cosmetic", value = 1500, maxStack = 1, desc = "Flex on the lobby." },
} :: { [string]: Item }

function ItemConfig.get(itemId: string): Item?
	return ItemConfig.Items[itemId]
end

-- Stackable stock only. A maxStack-1 cosmetic can't land on someone who already owns it, so gifting
-- one is a coin flip between arriving and vanishing -- the sender would have to be told which, for a
-- reward they can't see. Read by the server (the authority) and by the panel that hides the button.
ItemConfig.GiftableKinds = { crate = true, consumable = true, material = true }

function ItemConfig.giftable(itemId: string): boolean
	local item = ItemConfig.get(itemId)
	return item ~= nil and ItemConfig.GiftableKinds[item.kind] == true
end

function ItemConfig.rarityColor(rarity: string): Color3
	local r = ItemConfig.Rarities[rarity]
	return if r then r.color else ItemConfig.Rarities.Common.color
end

return ItemConfig
