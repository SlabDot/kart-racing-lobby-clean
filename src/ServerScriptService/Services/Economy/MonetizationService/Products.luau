--!strict

--@title: Products
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Developer-product catalog + MarketplaceService.ProcessReceipt flow for
	MonetizationService. Deduplicates receipts via profile.Data.PurchaseIdCache and
	routes them through ProductHandlers (or the gift hook for pending gifts). Wired
	up by MonetizationService:Init; do not require directly.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

local Products = {}

-- Purchase ids are kept as a MAP (id -> unix time), not a capped list. The old FIFO array evicted
-- the oldest 100 ids, and an evicted id is an id Roblox can re-deliver and we will grant twice.
-- Age is the only safe eviction key: Roblox stops retrying a receipt long before this window.
local PURCHASE_ID_TTL = 60 * 60 * 24 * 30
-- Backstop against a profile growing without bound if TTL is ever raised; only ever trims entries
-- that are already the oldest, and only above a count no real player reaches.
local MAX_CACHE = 500

local data: any
local handlers: { [string]: (Player, any) -> () }
local idByName: { [string]: number } = {}
local nameById: { [number]: string } = {}
-- The catalog page already carries each product's price, so the storefront never has to pay for a
-- GetProductInfo per product -- which, across a whole priced roster, is dozens of web calls.
local priceByName: { [string]: number } = {}
local processing: { [number]: boolean } = {}
local giftHook: ((any) -> (boolean, Player?, boolean?))? = nil

function Products.Init(dataService: any, productHandlers: { [string]: (Player, any) -> () })
	data = dataService
	handlers = productHandlers
	idByName = {}
	nameById = {}
	priceByName = {}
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
			priceByName[product.Name] = tonumber(product.PriceInRobux) or 0
		end
		if pages.IsFinished then break end
		local advanced, err = pcall(function()
			pages:AdvanceToNextPageAsync()
		end)
		if not advanced then
			warn(`[Monetization] Could not fetch all developer product pages: {err}`)
			idByName = {}
			nameById = {}
			priceByName = {}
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

-- nil = no such product on the dashboard, which is what "not for sale" means to the storefront.
function Products.GetPriceByName(name: string): number?
	return priceByName[name]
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

-- Legacy profiles hold an ARRAY of ids; the live shape is a map keyed by tostring(id). An array
-- still has a length, a map of string keys does not -- that is what tells them apart.
local function asMap(cache: any): { [string]: number }
	local map: { [string]: number } = {}
	if type(cache) ~= "table" then
		return map
	end
	if #cache > 0 then
		for _, id in cache do
			if type(id) == "number" then
				map[tostring(id)] = 0 -- unknown age: aged out on the next sweep, and already long granted
			end
		end
		return map
	end
	for key, stamp in cache do
		if type(key) == "string" and type(stamp) == "number" then
			map[key] = stamp
		end
	end
	return map
end

local function sweep(map: { [string]: number }, now: number)
	for key, stamp in map do
		if now - stamp > PURCHASE_ID_TTL then
			map[key] = nil
		end
	end
	local count = 0
	for _ in map do
		count += 1
	end
	while count > MAX_CACHE do
		local oldestKey, oldestStamp = nil :: string?, math.huge
		for key, stamp in map do
			if stamp < oldestStamp then
				oldestKey, oldestStamp = key, stamp
			end
		end
		if not oldestKey then
			break
		end
		map[oldestKey] = nil
		count -= 1
	end
end

-- Check and claim in ONE profile update, so two deliveries of the same receipt can never both see
-- it as unclaimed. Returns (claimed, alreadyGranted): the two failure modes must stay apart --
-- "someone already granted this" means report success, "there is no profile to claim against"
-- means ask Roblox to retry. Collapsing them into one false would eat the purchase.
local function claimPurchase(player: Player, purchaseId: number): (boolean, boolean)
	local profile = data:GetProfile(player)
	if not profile then
		return false, false
	end
	local key = tostring(purchaseId)
	local claimed, already = false, false
	data:Update(player, "PurchaseIdCache", function(cache)
		local map = asMap(cache)
		if map[key] ~= nil then
			already = true
			return map
		end
		sweep(map, os.time())
		map[key] = os.time()
		claimed = true
		return map
	end)
	return claimed, already
end

-- Give the id back so Roblox's retry can grant it: a claim we never honoured is worse than a
-- duplicate, because the player paid and got nothing.
local function releasePurchase(player: Player, purchaseId: number)
	local key = tostring(purchaseId)
	data:Update(player, "PurchaseIdCache", function(cache)
		local map = asMap(cache)
		map[key] = nil
		return map
	end)
end

local function markPurchase(player: Player, purchaseId: number)
	local key = tostring(purchaseId)
	data:Update(player, "PurchaseIdCache", function(cache)
		local map = asMap(cache)
		if map[key] == nil then
			sweep(map, os.time())
			map[key] = os.time()
		end
		return map
	end)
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
	local key = tostring(purchaseId)
	while profile:IsActive() do
		local saved = profile.LastSavedData and profile.LastSavedData.PurchaseIdCache
		if saved and (asMap(saved)[key] ~= nil) then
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

	-- Claim BEFORE anything grants. A re-delivery (or a second server) finds the id already taken
	-- and reports success without paying out twice.
	local claimed, alreadyGranted = claimPurchase(player, purchaseId)
	if not claimed then
		processing[purchaseId] = nil
		return if alreadyGranted
			then Enum.ProductPurchaseDecision.PurchaseGranted
			else Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local handled, recipient, retryGift = false, nil :: Player?, false
	if giftHook then
		handled, recipient, retryGift = giftHook(receiptInfo)
		if retryGift then
			releasePurchase(player, purchaseId)
			processing[purchaseId] = nil
			return Enum.ProductPurchaseDecision.NotProcessedYet
		end
	end

	local target = recipient or player
	local targetProfile = if target == player then profile else waitForProfile(target)
	if targetProfile == nil or not targetProfile:IsActive() then
		releasePurchase(player, purchaseId)
		processing[purchaseId] = nil
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local saveProfiles = if target == player then { profile } else { profile, targetProfile }

	if handled then
		if recipient then
			data:Set(player, "PendingGift", nil)
		end
		if target ~= player then
			markPurchase(target, purchaseId)
		end
		local decision = waitForAllSaves(saveProfiles, purchaseId)
		processing[purchaseId] = nil
		return decision
	end

	local name = nameById[receiptInfo.ProductId]
	if not name then
		warn(`[Monetization] Receipt for unknown productId {receiptInfo.ProductId}`)
		releasePurchase(player, purchaseId)
		processing[purchaseId] = nil
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local handler = handlers[name]
	if not handler then
		warn(`[Monetization] No ProductHandler registered for "{name}"`)
		releasePurchase(player, purchaseId)
		processing[purchaseId] = nil
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	-- No "already processed?" re-check: the claim above is the only gate, and it can only be held
	-- by this call.
	local ok, err = pcall(handler, target, receiptInfo)
	if not ok then
		warn(`[Monetization] ProductHandler for "{name}" errored: {err}`)
		releasePurchase(player, purchaseId)
		processing[purchaseId] = nil
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	if recipient then
		data:Set(player, "PendingGift", nil)
	end
	if target ~= player then
		markPurchase(target, purchaseId)
	end

	local decision = waitForAllSaves(saveProfiles, purchaseId)
	processing[purchaseId] = nil
	return decision
end

-- Deferred delivery (GiftInbox). A gift whose recipient wasn't here at receipt time is granted later,
-- on their next join, and these are the three pieces of ProcessReceipt that path has to reuse so it
-- behaves identically: the same claim that makes a grant happen at most once, the release that undoes
-- it when the grant didn't land, and the handler the receipt would have run.

-- (claimed, alreadyGranted) -- see claimPurchase. Claim BEFORE granting; release if the grant fails.
function Products.ClaimPurchase(player: Player, purchaseId: number): (boolean, boolean)
	return claimPurchase(player, purchaseId)
end

function Products.ReleasePurchase(player: Player, purchaseId: number)
	releasePurchase(player, purchaseId)
end

-- Run the product's receipt handler against `player`. `receipt` only has to carry the fields a
-- handler reads (CurrencySpent, for the already-owned payback).
function Products.DeliverTo(player: Player, productId: number, receipt: any): boolean
	local name = nameById[productId]
	if not name then
		warn(`[Monetization] deferred delivery for unknown productId {productId}`)
		return false
	end
	local handler = handlers[name]
	if not handler then
		warn(`[Monetization] deferred delivery has no handler for "{name}"`)
		return false
	end
	local ok, err = pcall(handler, player, receipt)
	if not ok then
		warn(`[Monetization] deferred handler for "{name}" errored: {err}`)
		return false
	end
	return true
end

return Products
