--!strict

--@title: GamepassList
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Registry of gamepasses by name (the name is the key used everywhere, not
	the raw asset id). Per entry: Id (Roblox gamepass asset id, required) and
	GiftProductId (optional dev-product id, same price as the pass; gifting
	prompts that product and its receipt awards the pass to the recipient).
]]

export type Entry = {
	Id: number,
	GiftProductId: number?,
}

return {
	["VIP"] = { Id = 1804496042, GiftProductId = 3579708406 }
} :: { [string]: Entry }
