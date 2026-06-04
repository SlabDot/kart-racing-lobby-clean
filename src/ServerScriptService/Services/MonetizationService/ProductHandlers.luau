--!strict

--@title: ProductHandlers
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Per developer-product receipt handlers, keyed by exact product name. Called once
	per successful purchase (deduplicated via profile.Data.PurchaseIdCache). For
	gifts the player argument is the recipient, so awards land on the right player.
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
	["100 Coins"] = function(player: Player, receipt: ReceiptInfo)
		DataService:Increment(player, "Coins", 100)
	end,
	
	["Gift: 100 Coins"] = function(player: Player, receipt: ReceiptInfo)
		DataService:Increment(player, "Coins", 100)
	end,
} :: { [string]: (player: Player, receipt: ReceiptInfo) -> () }
