--@title: Products
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Internal module used by MonetizationService. Fetches the developer
	product catalog at init, owns the MarketplaceService.ProcessReceipt
	flow, deduplicates receipts via profile.Data.PurchaseIdCache, and
	routes successful receipts through the registered ProductHandlers
	(or the gift hook, if the receipt belongs to a pending gift).

	Do not require this directly; MonetizationService:Init wires it
	up with DataService, ProductHandlers, and the gift hook.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

local Products = {}

local MAX_CACHE = 100

local data: any
local handlers: { [string]: (Player, any) -> () }
local idByName: { [string]: number } = {}
local nameById: { [number]: string } = {}
local processing: { [number]: boolean } = {}
local giftHook: ((any) -> (boolean, Player?))? = nil

function Products.Init(dataService: any, productHandlers: { [string]: (Player, any) -> () })
	data = dataService
	handlers = productHandlers
	
	local ok, pages = pcall(MarketplaceService.GetDeveloperProductsAsync, MarketplaceService)
	if not ok or pages == nil then
		warn(`[{script.Name}]: Could not fetch developer products: {pages}`)
		return
	end

	while true do
		for _, product in pages:GetCurrentPage() do
			idByName[product.Name] = product.ProductId
			nameById[product.ProductId] = product.Name
		end
		
		if pages.IsFinished then
			break
		end
		
		pages:AdvanceToNextPageAsync()
	end
end

function Products.GetIdByName(name: string): number?
	return idByName[name]
end

function Products.GetNameById(id: number): string?
	return nameById[id]
end

function Products.GetAllNames(): { string }
	local names = {}
	for name in idByName do
		table.insert(names, name)
	end
	
	return names
end

function Products.Prompt(player: Player, name: string): (boolean, string?)
	local id = idByName[name]
	if not id then 
		return false, `Unknown product "{name}"` 
	end
	
	MarketplaceService:PromptProductPurchase(player, id)
	return true, nil
end

function Products.SetGiftHook(hook: (any) -> (boolean, Player?))
	giftHook = hook
end

local function hasPurchaseId(profile: any, purchaseId: number): boolean
	local cache = profile.Data.PurchaseIdCache
	if not cache then 
		return false
	end
	
	return table.find(cache, purchaseId) ~= nil
end

local function addToCache(player: Player, purchaseId: number)
	local profile = data:GetProfile(player)
	if not profile then 
		return
	end
	
	if profile.Data.PurchaseIdCache == nil then
		profile.Data.PurchaseIdCache = {}
	end
	
	local cache = profile.Data.PurchaseIdCache
	while #cache >= MAX_CACHE do
		table.remove(cache, 1)
	end
	
	table.insert(cache, purchaseId)
	data:Set(player, "PurchaseIdCache", cache)
end

local function waitForProfile(player: Player): any
	local profile = data:GetProfile(player)
	while profile == nil and player.Parent == Players do
		task.wait(1)
		profile = data:GetProfile(player)
	end
	
	return profile
end

local function waitForSave(profile: any, purchaseId: number): Enum.ProductPurchaseDecision
	while profile:IsActive() do
		local saved = profile.LastSavedData and profile.LastSavedData.PurchaseIdCache
		if saved and table.find(saved, purchaseId) then
			return Enum.ProductPurchaseDecision.PurchaseGranted
		end
		
		profile:Save()
		if profile.OnAfterSave then
			profile.OnAfterSave:Wait()
		else
			task.wait(1)
		end
	end
	
	return Enum.ProductPurchaseDecision.NotProcessedYet
end

function Products.ProcessReceipt(receiptInfo: any): Enum.ProductPurchaseDecision
	local purchaseId = receiptInfo.PurchaseId
	if processing[purchaseId] then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	
	processing[purchaseId] = true

	local player = Players:GetPlayerByUserId(receiptInfo.PlayerId)
	if not player then
		processing[purchaseId] = nil
		
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local handled, recipient = false, nil :: Player?
	if giftHook then
		handled, recipient = giftHook(receiptInfo)
	end

	local profile = waitForProfile(player)
	if profile == nil or not profile:IsActive() then
		processing[purchaseId] = nil
		
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	if handled then
		if not hasPurchaseId(profile, purchaseId) then
			addToCache(player, purchaseId)
		end
		
		local decision = waitForSave(profile, purchaseId)
		processing[purchaseId] = nil
		
		return decision
	end

	local name = nameById[receiptInfo.ProductId]
	if not name then
		warn(`[{script.Name}]: Receipt for unknown productId {receiptInfo.ProductId}`)
		processing[purchaseId] = nil
		
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local handler = handlers[name]
	if not handler then
		warn(`[{script.Name}]: No ProductHandler registered for "{name}"`)
		processing[purchaseId] = nil
		
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	if not hasPurchaseId(profile, purchaseId) then
		local target = recipient or player
		local ok, err = pcall(handler, target, receiptInfo)
		if not ok then
			warn(`[{script.Name}]: ProductHandler for "{name}" errored: {err}`)
			processing[purchaseId] = nil
			
			return Enum.ProductPurchaseDecision.NotProcessedYet
		end
		
		addToCache(player, purchaseId)
	end

	local decision = waitForSave(profile, purchaseId)
	processing[purchaseId] = nil
	
	return decision
end

return Products
