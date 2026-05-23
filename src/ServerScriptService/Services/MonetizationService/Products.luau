--!strict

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
local giftHook: ((any) -> (boolean, Player?, boolean?))? = nil

function Products.Init(dataService: any, productHandlers: { [string]: (Player, any) -> () })
	data = dataService
	handlers = productHandlers
	idByName = {}
	nameById = {}
	processing = {}
	giftHook = nil

	local ok, pages = pcall(MarketplaceService.GetDeveloperProductsAsync, MarketplaceService)
	if not ok or pages == nil then
		warn(`[Monetization] Could not fetch developer products: {pages}`)
		return
	end

	while true do
		for _, product in pages:GetCurrentPage() do
			idByName[product.Name] = product.ProductId
			nameById[product.ProductId] = product.Name
		end
		if pages.IsFinished then break end
		local advanced, err = pcall(function()
			pages:AdvanceToNextPageAsync()
		end)
		if not advanced then
			warn(`[Monetization] Could not fetch all developer product pages: {err}`)
			idByName = {}
			nameById = {}
			return
		end
	end
end

function Products.GetIdByName(name: string): number?
	return idByName[name]
end

function Products.GetNameById(id: number): string?
	return nameById[id]
end

function Products.GetAllNames(): { string }
	local l = {}
	for name in idByName do
		table.insert(l, name)
	end
	return l
end

function Products.Prompt(player: Player, name: string): (boolean, string?)
	local id = idByName[name]
	if not id then return false, `Unknown product "{name}"` end
	MarketplaceService:PromptProductPurchase(player, id)
	return true, nil
end

function Products.SetGiftHook(hook: (any) -> (boolean, Player?, boolean?))
	giftHook = hook
end

local function hasPurchaseId(profile: any, purchaseId: number): boolean
	local cache = profile.Data.PurchaseIdCache
	if not cache then return false end
	return table.find(cache, purchaseId) ~= nil
end

local function addToCache(player: Player, purchaseId: number)
	local profile = data:GetProfile(player)
	if not profile then return end
	if hasPurchaseId(profile, purchaseId) then return end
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


local function waitForAllSaves(profiles: { any }, purchaseId: number): Enum.ProductPurchaseDecision
	for _, profile in profiles do
		local decision = waitForSave(profile, purchaseId)
		if decision ~= Enum.ProductPurchaseDecision.PurchaseGranted then
			return decision
		end
	end
	return Enum.ProductPurchaseDecision.PurchaseGranted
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

	local profile = waitForProfile(player)
	if profile == nil or not profile:IsActive() then
		processing[purchaseId] = nil
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local handled, recipient, retryGift = false, nil :: Player?, false
	if giftHook then
		handled, recipient, retryGift = giftHook(receiptInfo)
		if retryGift then
			processing[purchaseId] = nil
			return Enum.ProductPurchaseDecision.NotProcessedYet
		end
	end

	local target = recipient or player
	local targetProfile = if target == player then profile else waitForProfile(target)
	if targetProfile == nil or not targetProfile:IsActive() then
		processing[purchaseId] = nil
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local saveProfiles = if target == player then { profile } else { profile, targetProfile }

	if handled then
		if recipient then
			data:Set(player, "PendingGift", nil)
		end
		addToCache(player, purchaseId)
		if target ~= player then
			addToCache(target, purchaseId)
		end
		local decision = waitForAllSaves(saveProfiles, purchaseId)
		processing[purchaseId] = nil
		return decision
	end

	local name = nameById[receiptInfo.ProductId]
	if not name then
		warn(`[Monetization] Receipt for unknown productId {receiptInfo.ProductId}`)
		processing[purchaseId] = nil
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local handler = handlers[name]
	if not handler then
		warn(`[Monetization] No ProductHandler registered for "{name}"`)
		processing[purchaseId] = nil
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local alreadyProcessed = hasPurchaseId(profile, purchaseId) or (targetProfile ~= profile and hasPurchaseId(targetProfile, purchaseId))
	if not alreadyProcessed then
		local ok, err = pcall(handler, target, receiptInfo)
		if not ok then
			warn(`[Monetization] ProductHandler for "{name}" errored: {err}`)
			processing[purchaseId] = nil
			return Enum.ProductPurchaseDecision.NotProcessedYet
		end
	end
	if recipient then
		data:Set(player, "PendingGift", nil)
	end
	addToCache(player, purchaseId)
	if target ~= player then
		addToCache(target, purchaseId)
	end

	local decision = waitForAllSaves(saveProfiles, purchaseId)
	processing[purchaseId] = nil
	return decision
end

return Products
