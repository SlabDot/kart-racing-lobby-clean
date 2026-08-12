--!strict

--@title: Gifts
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Gift flow for MonetizationService (gamepasses via a paired GiftProductId so the
	gifter is always promptable, plus developer products). Refuses gifts where the
	sender's regional price level is below the recipient's (cross-region exploit).
	Wired up by MonetizationService:Init; do not require directly.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local PolicyConfig = require(ReplicatedStorage.Config.PolicyConfig)
local GiftInbox = require(script.Parent.GiftInbox)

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
	-- Both ends, and for different reasons: the GIFTER is the one Roblox charges, so a restricted
	-- account cannot buy a crate by aiming it at someone else, and a restricted RECIPIENT must not be
	-- handed one they could not have bought. Gamepasses skip this -- none of ours hand over a crate,
	-- and isRandomGamepass would answer for it if one ever did.
	if PolicyConfig.isRandomProduct(name) then
		if PolicyConfig.restricted(gifter) then
			tryFail(gifter, name, PolicyConfig.REFUSAL_BODY)
			return nil
		end
		if PolicyConfig.restricted(recipient) then
			tryFail(gifter, name, `{recipient.DisplayName} can't receive this one`)
			return nil
		end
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

	record.PurchaseId = receiptInfo.PurchaseId

	-- The recipient walked before the receipt landed. The Robux is ALREADY spent (Roblox charges at
	-- purchase and re-calls ProcessReceipt until it is granted), so leaving this NotProcessedYet meant
	-- the gifter had paid for nothing — and, because the pending record is what blocks a second gift,
	-- stayed locked out of gifting across rejoins. Owe it to the user id instead: once the inbox write
	-- lands the gift is durable, so the receipt can settle and the gifter is free.
	local recipient = Players:GetPlayerByUserId(record.RecipientUserId)
	if not recipient or not data:GetProfile(recipient) then
		local deposited = GiftInbox.deposit(record.RecipientUserId, {
			PurchaseId = receiptInfo.PurchaseId,
			ProductId = receiptInfo.ProductId,
			CurrencySpent = receiptInfo.CurrencySpent or 0,
			ItemType = record.ItemType,
			ItemName = record.ItemName,
			GifterUserId = record.GifterUserId,
			GifterName = record.GifterName,
			Timestamp = os.time(),
		})
		if not deposited then
			return false, nil, true -- nothing owes it yet; retry is the correct answer here and only here
		end
		clearPendingGift(purchaser, giftId, true)
		recordGift(record)
		if callbacks.OnGiftSent then
			callbacks.OnGiftSent(purchaser, record)
		end
		return true, nil, false
	end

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

-- The other half of the inbox: hand over anything owed to this player, on join, in any server.
-- YIELDS (DataStore + profile writes) -- call it spawned.
--
-- Delivery is at-least-once by design: the lease expires rather than the entry being cleared on read,
-- so a server dying mid-drain retries instead of eating the gift. What makes that safe is claiming
-- the PurchaseId against this profile first -- exactly what ProcessReceipt does -- so a replayed
-- delivery grants nothing the second time.
function Gifts.DeliverPending(player: Player)
	local userId = player.UserId
	if not GiftInbox.hasAny(userId) then
		return
	end
	local leased = GiftInbox.lease(userId, os.time())
	if #leased == 0 then
		return
	end

	local delivered: { number } = {}
	local retry: { number } = {}
	for _, entry in leased do
		if not data:GetProfile(player) then
			table.insert(retry, entry.PurchaseId) -- they left mid-drain; the rest keeps until next time
			continue
		end
		local claimed, alreadyGranted = products.ClaimPurchase(player, entry.PurchaseId)
		if alreadyGranted then
			table.insert(delivered, entry.PurchaseId) -- a previous drain landed it; just tidy the inbox
			continue
		end
		if not claimed then
			table.insert(retry, entry.PurchaseId)
			continue
		end

		local ok: boolean
		if entry.ItemType == "Gamepass" then
			gamepasses.SetOwnedInProfile(player, entry.ItemName, true)
			ok = gamepasses.AwardIfNotAwarded(player, entry.ItemName)
		else
			ok = products.DeliverTo(player, entry.ProductId, {
				PurchaseId = entry.PurchaseId,
				PlayerId = userId,
				ProductId = entry.ProductId,
				CurrencySpent = entry.CurrencySpent,
			})
		end

		if not ok then
			products.ReleasePurchase(player, entry.PurchaseId)
			table.insert(retry, entry.PurchaseId)
			continue
		end

		table.insert(delivered, entry.PurchaseId)
		local record: GiftRecord = {
			GifterUserId = entry.GifterUserId,
			GifterName = entry.GifterName,
			RecipientUserId = userId,
			RecipientName = player.Name,
			ItemType = entry.ItemType,
			ItemId = entry.ProductId,
			ItemName = entry.ItemName,
			Timestamp = entry.Timestamp,
			PurchaseId = entry.PurchaseId,
		}
		recordGift(record)
		if callbacks.OnGiftReceived then
			callbacks.OnGiftReceived(player, record)
		end
	end

	GiftInbox.settle(userId, delivered)
	GiftInbox.release(userId, retry)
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
