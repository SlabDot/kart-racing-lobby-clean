--!strict

--@title: ProductHandlers
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Per developer product receipt handler. Called once per successful
	purchase (PurchaseId is deduplicated via profile.Data.PurchaseIdCache).
	Keyed by the exact product name as it appears on Roblox.

	For gifts, the player argument is the recipient, not the gifter,
	so awarding coins or items here goes to the right player
	automatically.

	If you created a GiftProductId for a gamepass in GamepassList,
	you do not need a handler for it here; gamepass gift receipts
	award the gamepass directly, the handler lookup is skipped.
]]

local ServerScriptService = game:GetService("ServerScriptService")

type ReceiptInfo = {
	PurchaseId: number,
	PlayerId: number,
	ProductId: number,
	PlaceIdWherePurchased: number,
	CurrencySpent: number,
	CurrencyType: Enum.CurrencyType,
	ProductPurchaseChannel: Enum.ProductPurchaseChannel,
}

local DataService = require(ServerScriptService.Services.DataService)

return {
	-- ["100 Coins"] = function(player: Player, receipt: ReceiptInfo)
	-- end,
	
	["100 Coins"] = function(player: Player, receipt: ReceiptInfo)
		DataService:Increment(player, "Coins", 100)
	end,
	
	["Gift: 100 Coins"] = function(player: Player, receipt: ReceiptInfo)
		DataService:Increment(player, "Coins", 100)
	end,
} :: { [string]: (player: Player, receipt: ReceiptInfo) -> () }
