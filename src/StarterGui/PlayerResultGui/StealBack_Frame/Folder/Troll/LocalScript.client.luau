local localPlayer = game.Players.LocalPlayer
script.Parent.MouseButton1Click:Connect(function()
	game.MarketplaceService:PromptProductPurchase(localPlayer,3549690254)
end)
