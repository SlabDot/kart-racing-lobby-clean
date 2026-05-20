-- Developer products, gamepasses, and the GiveLuckyBlockTool bindable used by
-- DailyReward. Sources income from BrainrotConfig (no duplicated tables).

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ServerScriptService = game:GetService("ServerScriptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local BrainrotConfig = require(ReplicatedStorage.Shared.Config.BrainrotConfig)
local Assets = require(game.ServerScriptService.Lib.Assets)
local StealBrainrot = require(script.Parent.StealBrainrot)

local ProductHandler = {}

local REBIRTH_PRODUCT_ID = 3586460361       -- 65R  · +1 Rebirth
local LUCKY_BLOCK_PRODUCT_ID = 3586461723   -- 299R · Meme Lucky Block
local STARTER_PACK_PRODUCT_ID = 3586461904  -- 59R  · Starter Pack
local MYTHIC_PACK_PRODUCT_ID = 3586461845   -- 99R  · Mythic Pack
local VIP_GAMEPASS_ID = 1823148445

local CASH_PRODUCTS = {
	[3586460664] = 50000,         -- 99R  · "50,000 Cash"     → 50k
	[3586460916] = 100000000,     -- 299R · "1,000,000 Cash"  → 100M
	[3586461074] = 100000000,     -- 599R · "10,000,000 Cash" → 100M (premium tier bonus)
}

local SECRET_PRODUCTS = {
	[3586461460] = "La Vacca Saturno Saturnita",  -- 459R
	[3586461291] = "Esok Sekolah",                -- 499R
}

-- Steal Brainrot tier products: key = product ID, value = tier (1-5).
-- Tier → max stealable rarity is defined in StealBrainrot.luau.
local STEAL_TIER_PRODUCTS = {
	[3595394514] = 1,  -- 19R  · Steal Tier 1 (Common only)
	[3595394559] = 2,  -- 59R  · Steal Tier 2 (up to Epic)
	[3595394612] = 3,  -- 99R  · Steal Tier 3 (up to Mythic)
	[3595394678] = 4,  -- 299R · Steal Tier 4 (up to Celestial)
	[3595395445] = 5,  -- 399R · Steal Tier 5 (up to Primordial)
}

local purchaseHistory = {}

local function buildToolFromTemplate(template, toolName)
	local tool = Instance.new("Tool")
	tool.Name = toolName

	local model = template:Clone()
	if model:IsA("Model") then model:ScaleTo(model:GetScale() * 0.3)
	elseif model:IsA("BasePart") then model.Size = model.Size * 0.3 end

	local oldUI = model:FindFirstChild("StatsUI", true)
	if oldUI then oldUI:Destroy() end

	local isRawPart = model:IsA("BasePart")
	local handle = isRawPart and model or (model:FindFirstChild("Handle") or model:FindFirstChild("Mesh") or model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart"))
	if handle then
		handle.Name = "Handle"
		handle.CanCollide = false
		handle.Anchored = false
		for _, v in ipairs(handle:GetChildren()) do
			if v:IsA("WeldConstraint") then v:Destroy() end
		end
	end
	if isRawPart then
		model.Parent = tool
	else
		for _, child in ipairs(model:GetChildren()) do child.Parent = tool end
		model:Destroy()
	end

	local anim = Assets.GetCarryAnimation()
	if anim then anim:Clone().Parent = tool end

	return tool
end

local function giveTool(player, folderName, itemName, customIncome)
	local backpack = player:FindFirstChild("Backpack")
	if not backpack then return false end

	local folder = Assets.GetBrainrotFolder(folderName)
	local pristine = folder and folder:FindFirstChild(itemName)
	if not pristine then
		warn(string.format("[ProductHandler] missing template: %s/%s", folderName, itemName))
		return false
	end

	local rarity = folderName  -- folderName matches the rarity for non-mutated folders
	local income = customIncome or BrainrotConfig.GetIncome(itemName, rarity)

	local tool = buildToolFromTemplate(pristine, itemName)
	tool.ToolTip = "Shop Purchase!"
	tool:SetAttribute("SourceFolder", folderName)
	tool:SetAttribute("BaseIncome", income)
	tool.Parent = backpack
	return true
end

local function giveLuckyBlock(player, rarity)
	local luckyFolder = Assets.GetBrainrotFolder("LuckyBlocks")
	local template = luckyFolder and (
		luckyFolder:FindFirstChild(rarity)
		or luckyFolder:FindFirstChild(rarity .. " Lucky Block")
		or luckyFolder:FindFirstChild(rarity .. "LuckyBlock")
	)
	if not template then
		warn("[ProductHandler] missing lucky template: " .. rarity)
		template = luckyFolder and luckyFolder:FindFirstChild("Common")
	end
	if not template then return false end

	local tool = buildToolFromTemplate(template, rarity .. " Lucky Block")
	tool.ToolTip = "Purchased Item"
	tool:SetAttribute("IsLuckyBlock", true)
	tool:SetAttribute("LuckyBlockRarity", rarity)
	tool.Parent = player:FindFirstChild("Backpack")
	print(string.format("[ProductHandler] Gave %s Lucky Block to %s", rarity, player.Name))
	return true
end

local function processReceipt(receipt)
	if purchaseHistory[receipt.PurchaseId] then
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end

	local player = Players:GetPlayerByUserId(receipt.PlayerId)
	if not player then return Enum.ProductPurchaseDecision.NotProcessedYet end

	local leaderstats = player:FindFirstChild("leaderstats")
	local upgrades = player:FindFirstChild("Upgrades")
	if not (leaderstats and upgrades) then return Enum.ProductPurchaseDecision.NotProcessedYet end

	local granted = false

	if receipt.ProductId == REBIRTH_PRODUCT_ID then
		local rebirths = leaderstats:FindFirstChild("Rebirths")
		local cash = leaderstats:FindFirstChild("Cash")
		local strength = upgrades:FindFirstChild("StrengthLevel")
		if rebirths and cash and strength then
			rebirths.Value += 1
			cash.Value = 0
			strength.Value = 1
			granted = true
		end
	end

	if CASH_PRODUCTS[receipt.ProductId] then
		local cash = leaderstats:FindFirstChild("Cash")
		if cash then cash.Value += CASH_PRODUCTS[receipt.ProductId]; granted = true end
	end

	if SECRET_PRODUCTS[receipt.ProductId] then
		if giveTool(player, "Secret", SECRET_PRODUCTS[receipt.ProductId], BrainrotConfig.FallbackIncome.Secret) then
			granted = true
		end
	end

	if receipt.ProductId == LUCKY_BLOCK_PRODUCT_ID then
		if giveLuckyBlock(player, "Meme") then granted = true end
	end

	if receipt.ProductId == STARTER_PACK_PRODUCT_ID then
		giveTool(player, "Epic", "Odin Din Din Dun")
		giveTool(player, "Legendary", "Rhino Toasterino")
		giveTool(player, "Epic", "Tralalero Tralala")
		granted = true
	end

	if receipt.ProductId == MYTHIC_PACK_PRODUCT_ID then
		giveTool(player, "Mythic", "Brr Bicus Dicus")
		giveTool(player, "Celestial", "Torrtuginni Dragonfrutini")
		giveTool(player, "Exotic", "Blueberrinni Octopusini")
		granted = true
	end

	if STEAL_TIER_PRODUCTS[receipt.ProductId] then
		if StealBrainrot.Execute(player, STEAL_TIER_PRODUCTS[receipt.ProductId]) then
			granted = true
		end
	end

	if granted then
		purchaseHistory[receipt.PurchaseId] = true
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end
	return Enum.ProductPurchaseDecision.NotProcessedYet
end

function ProductHandler.Init()
	local bindable = ServerScriptService:FindFirstChild("GiveLuckyBlockTool")
	if not bindable then
		bindable = Instance.new("BindableFunction")
		bindable.Name = "GiveLuckyBlockTool"
		bindable.Parent = ServerScriptService
	end
	bindable.OnInvoke = function(player, rarity)
		return giveLuckyBlock(player, rarity or "Meme")
	end
end

function ProductHandler.Start()
	MarketplaceService.ProcessReceipt = processReceipt

	MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, gamePassId, wasPurchased)
		if gamePassId == VIP_GAMEPASS_ID and wasPurchased then
			player:SetAttribute("IsVIP", true)
		end
	end)

	Players.PlayerAdded:Connect(function(player)
		pcall(function()
			if MarketplaceService:UserOwnsGamePassAsync(player.UserId, VIP_GAMEPASS_ID) then
				player:SetAttribute("IsVIP", true)
			end
		end)
	end)
	for _, p in ipairs(Players:GetPlayers()) do
		task.spawn(function()
			pcall(function()
				if MarketplaceService:UserOwnsGamePassAsync(p.UserId, VIP_GAMEPASS_ID) then
					p:SetAttribute("IsVIP", true)
				end
			end)
		end)
	end
end

return ProductHandler
