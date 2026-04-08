local MarketplaceService = game:GetService("MarketplaceService")
local IDs = game.ReplicatedStorage:WaitForChild("IDs")
local p   = game.Players.LocalPlayer

local LOG = "[ShopGui]"
print(LOG, "LocalScript loaded. script.Parent=", script.Parent:GetFullName())

-- Helper: safely fetch a Buy button and hook it, logging every step
local function hookBuy(itemName, promptFn, idValueName)
	local scrolling = script.Parent:WaitForChild("Scrolling")
	local item = scrolling:FindFirstChild(itemName)
	if not item then
		warn(LOG, "Missing item frame in Scrolling:", itemName)
		return
	end
	local buy = item:FindFirstChild("Buy")
	if not buy then
		warn(LOG, "Missing 'Buy' button under item:", itemName, "children=", item:GetChildren())
		return
	end
	if not buy:IsA("GuiButton") then
		warn(LOG, "'Buy' under", itemName, "is not a GuiButton (ClassName=", buy.ClassName, ") — MouseButton1Click will never fire")
		return
	end

	local idValue = IDs:FindFirstChild(idValueName)
	if not idValue then
		warn(LOG, "Missing ID in ReplicatedStorage.IDs:", idValueName)
	else
		print(LOG, "Hooked", itemName, "-> ID", idValueName, "=", idValue.Value)
	end

	buy.MouseButton1Click:Connect(function()
		print(LOG, itemName, "Buy clicked. Active=", buy.Active, "Visible=", buy.Visible)
		if not idValue then
			warn(LOG, itemName, "cannot prompt — missing ID value", idValueName)
			return
		end
		print(LOG, itemName, "Prompting purchase with id=", idValue.Value)
		local ok, err = pcall(promptFn, idValue.Value)
		if not ok then
			warn(LOG, itemName, "Prompt pcall error:", err)
		else
			print(LOG, itemName, "Prompt call dispatched")
		end
	end)
end

-- Toggle the shop frame visibility
do
	local leftHud = script.Parent.Parent.Parent:WaitForChild("LeftHudGui")
	local frame = leftHud:WaitForChild("Frame")
	local shopBtn = frame:WaitForChild("Shop")
	print(LOG, "Shop toggle button found at", shopBtn:GetFullName(), "Class=", shopBtn.ClassName)
	shopBtn.MouseButton1Click:Connect(function()
		script.Parent.Visible = not script.Parent.Visible
		print(LOG, "Shop frame toggled Visible=", script.Parent.Visible)
	end)
end

-- Gamepass
hookBuy("VIP", function(id)
	MarketplaceService:PromptGamePassPurchase(p, id)
end, "VIPassID")

-- Developer products
hookBuy("MoneyRain", function(id)
	MarketplaceService:PromptProductPurchase(p, id)
end, "MoneyRain")

hookBuy("67Chair", function(id)
	MarketplaceService:PromptProductPurchase(p, id)
end, "Chair67")

hookBuy("x2Cash", function(id)
	MarketplaceService:PromptGamePassPurchase(p, id)
end, "x2Cash")

hookBuy("x2Luck", function(id)
	MarketplaceService:PromptGamePassPurchase(p, id)
end, "x2Luck")

hookBuy("x2Wins", function(id)
	MarketplaceService:PromptGamePassPurchase(p, id)
end, "x2Wins")


-- Proximity prompt purchase fallbacks (in-world chairs)
do
	local chairRoot = workspace:WaitForChild("Chair"):WaitForChild("ChairEquipModels")

	local chair67 = chairRoot:FindFirstChild("67Chair")
	if chair67 then
		local pp = chair67:FindFirstChild("ProximityPromptAttachment")
		pp = pp and pp:FindFirstChild("ProximityPrompt")
		if pp then
			pp.Triggered:Connect(function()
				print(LOG, "67Chair in-world ProximityPrompt triggered")
				local collection = p:FindFirstChild("playerstats")
				collection = collection and collection:FindFirstChild("ChairCollection")
				local amt = collection and collection:FindFirstChild("67Chair_CollectionAmount")
				if not amt then
					warn(LOG, "67Chair: missing playerstats.ChairCollection.67Chair_CollectionAmount")
					return
				end
				print(LOG, "67Chair amount=", amt.Value)
				if amt.Value < 1 then
					MarketplaceService:PromptProductPurchase(p, IDs.Chair67.Value)
				end
			end)
		else
			warn(LOG, "67Chair missing ProximityPromptAttachment.ProximityPrompt")
		end
	else
		warn(LOG, "Workspace.Chair.ChairEquipModels.67Chair not found")
	end

	local vipChair = chairRoot:FindFirstChild("VIPChair")
	if vipChair then
		local pp = vipChair:FindFirstChild("ProximityPromptAttachment")
		pp = pp and pp:FindFirstChild("ProximityPrompt")
		if pp then
			pp.Triggered:Connect(function()
				print(LOG, "VIPChair in-world ProximityPrompt triggered")
				local ok, owns = pcall(function()
					return MarketplaceService:UserOwnsGamePassAsync(p.UserId, IDs.VIPassID.Value)
				end)
				print(LOG, "VIPChair UserOwnsGamePassAsync ok=", ok, "owns=", owns)
				if ok and not owns then
					MarketplaceService:PromptGamePassPurchase(p, IDs.VIPassID.Value)
				end
			end)
		else
			warn(LOG, "VIPChair missing ProximityPromptAttachment.ProximityPrompt")
		end
	else
		warn(LOG, "Workspace.Chair.ChairEquipModels.VIPChair not found")
	end
end

-- Listen to global purchase outcomes so we can see Roblox's response
MarketplaceService.PromptProductPurchaseFinished:Connect(function(userId, productId, purchased)
	print(LOG, "PromptProductPurchaseFinished userId=", userId, "productId=", productId, "purchased=", purchased)
end)

MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, gamePassId, purchased)
	print(LOG, "PromptGamePassPurchaseFinished player=", player, "gamePassId=", gamePassId, "purchased=", purchased)
end)
