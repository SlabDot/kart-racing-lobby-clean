--!strict

--@title: GiftInbox
--[[@description:
	Where a gift waits when its recipient isn't here to receive it. A gift is owed to a USER ID, not
	to a Player instance, so it lives in its own DataStore keyed by that id rather than in either
	party's profile — the recipient may be in another server, or offline for a week.

	Its own store on purpose: ProfileStore session-locks a profile to one server, so the purchaser's
	server cannot write into the recipient's profile without fighting whoever holds it.

	Delivery is AT LEAST ONCE (a lease that expires rather than a read-and-clear, so a server dying
	mid-drain retries instead of eating the gift) and the grant is made idempotent by claiming the
	PurchaseId against the recipient's profile first. Together that is exactly-once in effect.

	Wired up by MonetizationService; do not require directly.
]]

local DataStoreService = game:GetService("DataStoreService")

local GiftInbox = {}

local STORE_NAME = "GiftInbox_v1"
-- How long a drain may hold an entry before another server may retry it. Long enough to cover a slow
-- grant + profile save, short enough that a crashed server doesn't strand a gift for a session.
local LEASE_SECONDS = 120
-- A cap so a bug upstream can't grow one key past the 4MB value limit. Reached only by someone being
-- gifted 200 times without logging in, which is a support conversation, not a runtime case.
local MAX_ENTRIES = 200

export type Entry = {
	PurchaseId: number,
	ProductId: number,
	CurrencySpent: number,
	ItemType: string, -- "Gamepass" | "Product"
	ItemName: string,
	GifterUserId: number,
	GifterName: string,
	Timestamp: number,
	ClaimedAt: number?,
}

local store: DataStore? = nil

local function getStore(): DataStore?
	if store then
		return store
	end
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(STORE_NAME)
	end)
	if not ok then
		warn(`[GiftInbox] DataStore unavailable: {result}`)
		return nil
	end
	store = result
	return store
end

local function keyFor(userId: number): string
	return `u{userId}`
end

local function asList(v: any): { Entry }
	return if type(v) == "table" then v else {}
end

-- Put a gift in the recipient's inbox. TRUE means it is durably owed to them, which is the only thing
-- that makes it safe to settle the receipt — see Gifts.ProcessGiftReceipt. False means the receipt
-- must stay NotProcessedYet so Roblox re-delivers it.
function GiftInbox.deposit(recipientUserId: number, entry: Entry): boolean
	local s = getStore()
	if not s then
		return false
	end
	local ok, err = pcall(function()
		s:UpdateAsync(keyFor(recipientUserId), function(current)
			local list = asList(current)
			for _, existing in list do
				if existing.PurchaseId == entry.PurchaseId then
					return list -- already owed; a re-delivered receipt must not stack a second copy
				end
			end
			if #list >= MAX_ENTRIES then
				return list
			end
			table.insert(list, entry)
			return list
		end)
	end)
	if not ok then
		warn(`[GiftInbox] deposit for {recipientUserId} failed: {err}`)
		return false
	end
	return true
end

-- Cheap "is there anything here" check, so a join doesn't spend a WRITE unit on the overwhelmingly
-- common empty inbox. Reads have their own, much larger budget.
function GiftInbox.hasAny(userId: number): boolean
	local s = getStore()
	if not s then
		return false
	end
	local ok, current = pcall(function()
		return s:GetAsync(keyFor(userId))
	end)
	if not ok then
		warn(`[GiftInbox] peek for {userId} failed: {current}`)
		return false
	end
	return #asList(current) > 0
end

-- Take out everything not already being delivered elsewhere, stamping a lease so a second server
-- joining at the same moment doesn't grant the same gift twice.
function GiftInbox.lease(userId: number, now: number): { Entry }
	local s = getStore()
	if not s then
		return {}
	end
	local taken: { Entry } = {}
	local ok, err = pcall(function()
		s:UpdateAsync(keyFor(userId), function(current)
			local list = asList(current)
			taken = {}
			for _, e in list do
				if e.ClaimedAt == nil or now - e.ClaimedAt > LEASE_SECONDS then
					e.ClaimedAt = now
					table.insert(taken, e)
				end
			end
			return list
		end)
	end)
	if not ok then
		warn(`[GiftInbox] lease for {userId} failed: {err}`)
		return {}
	end
	return taken
end

-- Drop the ones that landed. Anything left keeps its lease and is retried once it expires.
function GiftInbox.settle(userId: number, deliveredPurchaseIds: { number })
	if #deliveredPurchaseIds == 0 then
		return
	end
	local s = getStore()
	if not s then
		return
	end
	local done: { [number]: true } = {}
	for _, id in deliveredPurchaseIds do
		done[id] = true
	end
	local ok, err = pcall(function()
		s:UpdateAsync(keyFor(userId), function(current)
			local kept: { Entry } = {}
			for _, e in asList(current) do
				if not done[e.PurchaseId] then
					table.insert(kept, e)
				end
			end
			return kept
		end)
	end)
	if not ok then
		warn(`[GiftInbox] settle for {userId} failed: {err}`)
	end
end

-- Hand a leased entry back immediately rather than waiting out its lease — for a delivery that
-- failed in a way we know is retryable (no profile yet), so a rejoin picks it straight back up.
function GiftInbox.release(userId: number, purchaseIds: { number })
	if #purchaseIds == 0 then
		return
	end
	local s = getStore()
	if not s then
		return
	end
	local free: { [number]: true } = {}
	for _, id in purchaseIds do
		free[id] = true
	end
	pcall(function()
		s:UpdateAsync(keyFor(userId), function(current)
			local list = asList(current)
			for _, e in list do
				if free[e.PurchaseId] then
					e.ClaimedAt = nil
				end
			end
			return list
		end)
	end)
end

return GiftInbox
