--!strict

--@title: Gifts
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Internal module used by MonetizationService. Owns the gift flow
	for both gamepasses (prompted as a paired GiftProductId so the
	gifter can always be prompted, even if they already own the pass)
	and developer products.

	Fetches each player's regional price level at join via
	GetUsersPriceLevelsAsync and refuses gifts where the sender's
	price level is lower than the recipient's to prevent cross region
	exploits. 
	For more info, see: https://create.roblox.com/docs/production/monetization/regional-pricing

	Tracks one pending gift per player (via a player attribute),
	processes the gift out of the Products receipt hook, and records
	completed gifts into recipient profile history for persistence.

	Do not require this directly; MonetizationService:Init wires it
	up with DataService, Gamepasses, and Products.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

local Gifts = {}

local MAX_SESSION_HISTORY = 100
local MAX_PROFILE_HISTORY = 50

export type GiftRecord = {
	GifterUserId: number,
	GifterName: string,
	RecipientUserId: number,
	RecipientName: string,
	ItemType: string,
	ItemId: number,
	ItemName: string,
	GiftProductId: number?,
	Timestamp: number,
	PurchaseId: number?,
	GiftId: number?,
}

type Callbacks = {
	OnGiftSent: ((Player, GiftRecord) -> ())?,
	OnGiftFailed: ((Player, GiftRecord, string) -> ())?,
	OnGiftReceived: ((Player, GiftRecord) -> ())?,
	OnValidationFailed: ((Player, string, string) -> ())?,
}

local data: any
local gamepasses: any
local products: any
local pending: { [number]: GiftRecord } = {}
local counter = 0
local sessionHistory: { GiftRecord } = {}
local callbacks: Callbacks = {}
local priceLevels: { [number]: number } = {}

local function fetchPriceLevels(userIds: { number })
	local ok, result = pcall(function()
		return MarketplaceService:GetUsersPriceLevelsAsync(userIds)
	end)
	if not ok then
		warn(`[Monetization] GetUsersPriceLevelsAsync failed: {result}`)
		return
	end
	if type(result) ~= "table" then return end
	for _, info in result do
		if type(info) == "table" and type(info.UserId) == "number" and type(info.PriceLevel) == "number" then
			priceLevels[info.UserId] = info.PriceLevel
		end
	end
end

local function canGift(sender: Player, recipient: Player): (boolean, string?)
	local senderLevel = priceLevels[sender.UserId]
	local recipientLevel = priceLevels[recipient.UserId]

	if senderLevel == nil or recipientLevel == nil then
		fetchPriceLevels({ sender.UserId, recipient.UserId })
		senderLevel = priceLevels[sender.UserId]
		recipientLevel = priceLevels[recipient.UserId]
	end

	if senderLevel == nil or recipientLevel == nil then
		return false, "Could not verify regional prices, try again in a moment"
	end

	if senderLevel < recipientLevel then
		return false, "Regional pricing: your price level is lower than the recipient's"
	end

	return true, nil
end

local function getPendingFromProfile(gifter: Player): GiftRecord?
	local profile = data:GetProfile(gifter)
	if not profile then return nil end
	local record = profile.Data.PendingGift
	if type(record) ~= "table" or type(record.GiftId) ~= "number" then return nil end
	return record
end

function Gifts.Init(dataService: any, gamepassesMod: any, productsMod: any)
	data = dataService
	gamepasses = gamepassesMod
	products = productsMod
	pending = {}
	counter = 0
	sessionHistory = {}
	callbacks = {}
	priceLevels = {}

	for _, p in Players:GetPlayers() do
		task.spawn(fetchPriceLevels, { p.UserId })
	end
	Players.PlayerAdded:Connect(function(p)
		task.spawn(fetchPriceLevels, { p.UserId })
	end)
	Players.PlayerRemoving:Connect(function(p)
		priceLevels[p.UserId] = nil
		local giftId = p:GetAttribute("_GiftInFlight")
		if type(giftId) ~= "number" then
			local record = getPendingFromProfile(p)
			giftId = if record then record.GiftId else nil
		end
		if type(giftId) == "number" then
			pending[giftId] = nil
		end
	end)
end

function Gifts.SetCallbacks(c: Callbacks)
	callbacks = c
end

local function newId(): number
	counter += 1
	return counter
end

local function recordGift(record: GiftRecord)
	local seenInSession = false
	if record.PurchaseId then
		for _, existing in sessionHistory do
			if existing.PurchaseId == record.PurchaseId then
				seenInSession = true
				break
			end
		end
	end
	if not seenInSession then
		table.insert(sessionHistory, record)
		while #sessionHistory > MAX_SESSION_HISTORY do
			table.remove(sessionHistory, 1)
		end
	end

	local recipient = Players:GetPlayerByUserId(record.RecipientUserId)
	if not recipient then return end

	local profile = data:GetProfile(recipient)
	if not profile then return end

	if profile.Data.GiftHistory == nil then
		profile.Data.GiftHistory = {}
	end
	local history = profile.Data.GiftHistory
	if record.PurchaseId then
		for _, existing in history do
			if existing.PurchaseId == record.PurchaseId then
				return
			end
		end
	end
	table.insert(history, record)
	while #history > MAX_PROFILE_HISTORY do
		table.remove(history, 1)
	end
	data:Set(recipient, "GiftHistory", history)
end

local function tryFail(gifter: Player, itemName: string, reason: string)
	if callbacks.OnValidationFailed then
		callbacks.OnValidationFailed(gifter, itemName, reason)
	end
end

local function waitForPendingSave(gifter: Player, giftId: number, expected: boolean): boolean
	local profile = data:GetProfile(gifter)
	if not profile or not profile:IsActive() then return false end
	while profile:IsActive() do
		local saved = profile.LastSavedData and profile.LastSavedData.PendingGift
		local savedMatches = type(saved) == "table" and saved.GiftId == giftId
		if (expected and savedMatches) or (not expected and not savedMatches) then
			return true
		end
		profile:Save()
		if profile.OnAfterSave then
			profile.OnAfterSave:Wait()
		else
			task.wait(1)
		end
	end
	return false
end

local function savePendingGift(gifter: Player, record: GiftRecord): boolean
	data:Set(gifter, "PendingGift", record)
	return waitForPendingSave(gifter, record.GiftId :: number, true)
end

local function clearPendingGift(gifter: Player, giftId: number?, waitForSave: boolean?)
	local active = gifter:GetAttribute("_GiftInFlight")
	if giftId == nil or active == giftId then
		gifter:SetAttribute("_GiftInFlight", nil)
		gifter:SetAttribute("_GiftRecipientUserId", nil)
	end
	if giftId ~= nil then
		pending[giftId] = nil
	end
	data:Set(gifter, "PendingGift", nil)
	if waitForSave and giftId ~= nil then
		waitForPendingSave(gifter, giftId, false)
	end
end

local function claimGiftSlot(gifter: Player, giftId: number, recipientUserId: number): boolean
	if gifter:GetAttribute("_GiftInFlight") or getPendingFromProfile(gifter) then
		return false
	end
	gifter:SetAttribute("_GiftInFlight", giftId)
	gifter:SetAttribute("_GiftRecipientUserId", recipientUserId)
	return true
end

local function clearGiftSlot(gifter: Player)
	clearPendingGift(gifter, nil, false)
end

function Gifts.GiftGamepass(gifter: Player, recipient: Player, name: string): number?
	if not recipient then
		tryFail(gifter, name, "Recipient not found")
		return nil
	end
	local allowed, reason = canGift(gifter, recipient)
	if not allowed then
		tryFail(gifter, name, reason :: string)
		return nil
	end
	if gamepasses.HasGamepass(recipient, name) then
		tryFail(gifter, name, `{recipient.Name} already owns this gamepass`)
		return nil
	end
	local id = gamepasses.GetIdByName(name)
	if not id then
		tryFail(gifter, name, "Unknown gamepass")
		return nil
	end
	local giftProductId = gamepasses.GetGiftProductIdByName(name)
	if not giftProductId then
		tryFail(gifter, name, `"{name}" does not support gifting (no GiftProductId set in GamepassList)`)
		return nil
	end

	local giftId = newId()
	local record: GiftRecord = {
		GifterUserId = gifter.UserId,
		GifterName = gifter.Name,
		RecipientUserId = recipient.UserId,
		RecipientName = recipient.Name,
		ItemType = "Gamepass",
		ItemId = id,
		ItemName = name,
		GiftProductId = giftProductId,
		Timestamp = os.time(),
		GiftId = giftId,
	}
	pending[giftId] = record

	if not claimGiftSlot(gifter, giftId, recipient.UserId) then
		pending[giftId] = nil
		tryFail(gifter, name, "A gift is already in flight")
		return nil
	end
	if not savePendingGift(gifter, record) then
		clearPendingGift(gifter, giftId, false)
		tryFail(gifter, name, "Could not save gift state, try again")
		return nil
	end

	MarketplaceService:PromptProductPurchase(gifter, giftProductId)
	return giftId
end

function Gifts.GiftProduct(gifter: Player, recipient: Player, name: string): number?
	if not recipient then
		tryFail(gifter, name, "Recipient not found")
		return nil
	end
	local allowed, reason = canGift(gifter, recipient)
	if not allowed then
		tryFail(gifter, name, reason :: string)
		return nil
	end
	local id = products.GetIdByName(name)
	if not id then
		tryFail(gifter, name, "Unknown product")
		return nil
	end

	local giftId = newId()
	local record: GiftRecord = {
		GifterUserId = gifter.UserId,
		GifterName = gifter.Name,
		RecipientUserId = recipient.UserId,
		RecipientName = recipient.Name,
		ItemType = "Product",
		ItemId = id,
		ItemName = name,
		Timestamp = os.time(),
		GiftId = giftId,
	}
	pending[giftId] = record

	if not claimGiftSlot(gifter, giftId, recipient.UserId) then
		pending[giftId] = nil
		tryFail(gifter, name, "A gift is already in flight")
		return nil
	end
	if not savePendingGift(gifter, record) then
		clearPendingGift(gifter, giftId, false)
		tryFail(gifter, name, "Could not save gift state, try again")
		return nil
	end

	MarketplaceService:PromptProductPurchase(gifter, id)
	return giftId
end

function Gifts.OnGamepassPurchaseFinished(purchaser: Player, gamepassId: number, wasPurchased: boolean): boolean
	local giftId = purchaser:GetAttribute("_GiftInFlight")
	if type(giftId) ~= "number" then return false end

	local record = pending[giftId]
	if not record or record.ItemType ~= "Gamepass" then return false end
	if record.GiftProductId ~= nil then return false end

	if not wasPurchased then
		clearPendingGift(purchaser, giftId, true)
		if callbacks.OnGiftFailed then
			callbacks.OnGiftFailed(purchaser, record, "Purchase cancelled")
		end
		return true
	end

	local recipient = Players:GetPlayerByUserId(record.RecipientUserId)
	if recipient then
		gamepasses.SetOwnedInProfile(recipient, record.ItemName, true)
		gamepasses.AwardIfNotAwarded(recipient, record.ItemName)
		recordGift(record)
		if callbacks.OnGiftReceived then
			callbacks.OnGiftReceived(recipient, record)
		end
	end
	if callbacks.OnGiftSent then
		callbacks.OnGiftSent(purchaser, record)
	end

	pending[giftId] = nil
	return true
end

function Gifts.OnProductPurchaseFinished(purchaser: Player, productId: number, wasPurchased: boolean): boolean
	if wasPurchased then return false end

	local giftId = purchaser:GetAttribute("_GiftInFlight")
	if type(giftId) ~= "number" then return false end

	local record = pending[giftId]
	if not record then return false end

	local expected: number? = if record.ItemType == "Gamepass" then record.GiftProductId else record.ItemId
	if expected == nil or expected ~= productId then return false end

	clearPendingGift(purchaser, giftId, true)
	if callbacks.OnGiftFailed then
		callbacks.OnGiftFailed(purchaser, record, "Purchase cancelled")
	end
	return true
end

function Gifts.ProcessGiftReceipt(receiptInfo: any): (boolean, Player?, boolean?)
	local purchaser = Players:GetPlayerByUserId(receiptInfo.PlayerId)
	if not purchaser then return false, nil, true end

	local giftId = purchaser:GetAttribute("_GiftInFlight")
	local record: GiftRecord? = nil
	if type(giftId) == "number" then
		record = pending[giftId]
	end
	if not record then
		record = getPendingFromProfile(purchaser)
		giftId = if record then record.GiftId else nil
		if type(giftId) == "number" then
			pending[giftId] = record :: GiftRecord
			purchaser:SetAttribute("_GiftInFlight", giftId)
			purchaser:SetAttribute("_GiftRecipientUserId", (record :: GiftRecord).RecipientUserId)
		end
	end
	if not record or type(giftId) ~= "number" then return false, nil, false end

	local expected: number? = if record.ItemType == "Gamepass" then record.GiftProductId else record.ItemId
	if expected == nil or expected ~= receiptInfo.ProductId then return false, nil, false end

	local recipient = Players:GetPlayerByUserId(record.RecipientUserId)
	if not recipient or not data:GetProfile(recipient) then return false, nil, true end

	record.PurchaseId = receiptInfo.PurchaseId
	purchaser:SetAttribute("_GiftInFlight", nil)
	purchaser:SetAttribute("_GiftRecipientUserId", nil)
	pending[giftId] = nil

	if record.ItemType == "Gamepass" then
		gamepasses.SetOwnedInProfile(recipient, record.ItemName, true)
		if not gamepasses.AwardIfNotAwarded(recipient, record.ItemName) then
			return false, nil, true
		end
		recordGift(record)
		if callbacks.OnGiftReceived then
			callbacks.OnGiftReceived(recipient, record)
		end
		if callbacks.OnGiftSent then
			callbacks.OnGiftSent(purchaser, record)
		end
		return true, recipient, false
	end

	recordGift(record)
	if callbacks.OnGiftReceived then
		callbacks.OnGiftReceived(recipient, record)
	end
	if callbacks.OnGiftSent then
		callbacks.OnGiftSent(purchaser, record)
	end
	return false, recipient, false
end

function Gifts.GetSessionHistory(): { GiftRecord }
	return sessionHistory
end

function Gifts.GetPlayerHistory(player: Player): { GiftRecord }
	local profile = data:GetProfile(player)
	if not profile or not profile.Data.GiftHistory then return {} end
	return profile.Data.GiftHistory
end

return Gifts
