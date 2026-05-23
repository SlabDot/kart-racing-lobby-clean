--@title: MonetizationController
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Client side wrapper around the Monetization remotes. Typed entry
	points for prompting purchases and gifts plus signals for every
	server side event, so UI code never touches RemoteEvents directly.

	API:
		MonetizationController:PromptGamepass(name)
		MonetizationController:PromptProduct(name)
		MonetizationController:GiftGamepass(recipientUserId, name)
		MonetizationController:GiftProduct(recipientUserId, name)

	Signals:
		OnPaymentFinished(success)
		OnPurchaseStatus(status)            -- "Begin" / "End" / "Success"
		OnGiftSent(recipientName, itemName)
		OnGiftFailed(recipientName, itemName, reason)
		OnGiftReceived(gifterName, itemType, itemName)
		OnGiftValidationFailed(itemName, reason)
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")

local Network = require(Shared:WaitForChild("Network"))
local Signal = require(Shared:WaitForChild("Signal"))

local MonetizationController = {}
MonetizationController.OnPaymentFinished = Signal.New()
MonetizationController.OnPurchaseStatus = Signal.New()
MonetizationController.OnGiftSent = Signal.New()
MonetizationController.OnGiftFailed = Signal.New()
MonetizationController.OnGiftReceived = Signal.New()
MonetizationController.OnGiftValidationFailed = Signal.New()

function MonetizationController:Init()
	Network.OnClientEvent("ShopPaymentFinished"):Connect(function(success)
		MonetizationController.OnPaymentFinished:Fire(success)
	end)
	
	Network.OnClientEvent("ProductPurchaseStatus"):Connect(function(status)
		MonetizationController.OnPurchaseStatus:Fire(status)
	end)
	
	Network.OnClientEvent("GiftSent"):Connect(function(data)
		MonetizationController.OnGiftSent:Fire(data.RecipientName, data.ItemName)
	end)
	
	Network.OnClientEvent("GiftFailed"):Connect(function(data)
		MonetizationController.OnGiftFailed:Fire(data.RecipientName, data.ItemName, data.Reason)
	end)
	
	Network.OnClientEvent("GiftReceived"):Connect(function(data)
		MonetizationController.OnGiftReceived:Fire(data.GifterName, data.ItemType, data.ItemName)
	end)
	
	Network.OnClientEvent("GiftValidationFailed"):Connect(function(data)
		MonetizationController.OnGiftValidationFailed:Fire(data.ItemName, data.Reason)
	end)
end

function MonetizationController:Start()
	
end

function MonetizationController:PromptGamepass(gamepassName: string)
	Network:FireServer("RequestGamepass", gamepassName)
end

function MonetizationController:PromptProduct(productName: string)
	Network:FireServer("RequestProduct", productName)
end

function MonetizationController:GiftGamepass(recipientUserId: number, gamepassName: string)
	Network:FireServer("GiftGamepass", recipientUserId, gamepassName)
end

function MonetizationController:GiftProduct(recipientUserId: number, productName: string)
	Network:FireServer("GiftProduct", recipientUserId, productName)
end

return MonetizationController
