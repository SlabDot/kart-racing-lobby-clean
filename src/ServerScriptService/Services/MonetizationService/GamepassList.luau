--!strict

--@title: GamepassList
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Registry of gamepasses by name. The name is
	what you pass to MonetizationController:PromptGamepass("VIP") /
	MonetizationService:HasGamepass(player, "VIP") / the GamepassAwards
	keys, not the raw asset id.

	Fields per entry:
		Id             Roblox gamepass asset id (required)
		GiftProductId  A developer product id used for gifting (optional). 
					   Create a matching dev product on Roblox 
					   with the same price as the gamepass; 
					   when a player gifts this pass to someone,
					   they are prompted to buy that product instead, 
					   and the receipt awards the gamepass to 
					   the recipient. Without this, gifting 
					   this pass isn't possible.
]]

export type Entry = {
	Id: number,
	GiftProductId: number?,
}

return {
	-- VIP = { Id = 1234567890, GiftProductId = 9876543210 },
	-- x2Coins = { Id = 1234567891 },
	
	["VIP"] = { Id = 1804496042, GiftProductId = 3579708406 }
} :: { [string]: Entry }
