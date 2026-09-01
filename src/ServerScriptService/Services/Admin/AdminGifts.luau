--!strict
--@title: AdminGifts
--[[@description:
	Hand a player anything: Volts, inventory items (the Skin Wheels are two of these), any catalogue
	kind (karts, abilities, paints, kart skins, ability skins), or a gamepass (VIP, the bundles).
	Serves both the admin panel's Gift tab and the /give chat command.

	Every catalogue kind routes through the same Catalog verbs a purchase uses, so a gift lands
	identically to a bought one -- ownership, analytics and replication included.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local CatalogKinds = require(ReplicatedStorage.Config.CatalogKinds)
local ItemConfig = require(ReplicatedStorage.Config.ItemConfig)
local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)
local AbilitySkinConfig = require(ReplicatedStorage.Config.AbilitySkinConfig)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local AdminGifts = {}

local SOURCE = AnalyticsConfig.RewardSource.Admin
local VOLTS_CAP = 1e9
local QTY_CAP = 9999

-- The two granted-but-never-owned kinds come first; the rest are the catalogue's own order, with the
-- gamepasses (VIP, the bundles) last -- those are not catalogue entries at all, see below.
AdminGifts.List = { "Volts", "Items" }
for _, kind in CatalogKinds.List do
	table.insert(AdminGifts.List, kind)
end
table.insert(AdminGifts.List, "Passes")

-- A pass is not something the game owns: Roblox does. What an admin can hand over is the SERVER's
-- half -- the profile's owned flag (which every perk reads through Gamepasses.HasGamepass) and the
-- one-time award that pays out the pass's grant. The player still won't hold the pass on the Roblox
-- side, so the two bundles and VIP behave as bought here and nowhere else, which is exactly what a
-- test grant should do.
local function passRow(name: string): ShopConfig.Gamepass?
	for _, row in ShopConfig.Gamepasses do
		if row.name == name then
			return row
		end
	end
	return nil
end

local function givePass(target: Player, name: string): (boolean, string)
	local row = passRow(name)
	if not row then
		return false, `unknown pass {name}`
	end
	local Gamepasses = Import("Gamepasses")
	if Gamepasses.HasGamepass(target, name) then
		return false, `{row.title} already owned`
	end
	Gamepasses.SetOwnedInProfile(target, name, true)
	-- Clear first: a pass taken back leaves `awarded` set, and AwardIfNotAwarded would then mark the
	-- grant as paid without paying it.
	Gamepasses.SetAwardedInProfile(target, name, false)
	Gamepasses.AwardIfNotAwarded(target, name)
	return true, row.title
end

local function takePass(target: Player, name: string): (boolean, string)
	local row = passRow(name)
	if not row then
		return false, `unknown pass {name}`
	end
	local Gamepasses = Import("Gamepasses")
	Gamepasses.SetOwnedInProfile(target, name, false)
	Gamepasses.SetAwardedInProfile(target, name, false)
	-- The contents come off too, or "take" leaves the skins and abilities the pass paid for. Volts are
	-- deliberately not clawed back: they have been spendable since the grant landed.
	local Catalog = Import("Catalog")
	for _, kind in CatalogKinds.List do
		for _, id in ((row.grant or {}) :: any)[CatalogKinds.Kinds[kind].grantField] or {} do
			Catalog.revoke(target, kind, id)
		end
	end
	-- A REAL owner re-syncs on their next join (Gamepasses.SyncAll asks Roblox), so this is a test
	-- reset, not a revoke.
	return true, `{row.title} cleared`
end

-- Every id a kind can hand over. Volts has none (the amount is the payload). Deliberately the ADMIN
-- list, not the sellable one: the admin-only abilities and the personal karts are exactly the things
-- an admin opens this panel to hand over, and nothing else reads it.
function AdminGifts.ids(kind: string): { string }
	if kind == "Volts" then
		return {}
	end
	if kind == "Items" then
		local out = {}
		for id in ItemConfig.Items do
			table.insert(out, id)
		end
		table.sort(out)
		return out
	end
	if kind == "Passes" then
		local out = {}
		for _, row in ShopConfig.Gamepasses do
			table.insert(out, row.name)
		end
		return out
	end
	return CatalogKinds.adminIds(kind)
end

-- Minted Volts are still Volts: without this the one source that can print any amount was the one
-- source the ledger never saw. AdminGrant is excluded from the earn/spend dailies (AnalyticsConfig).
local function logVolts(target: Player, amount: number)
	local Analytics = Import("Analytics")
	local txn = AnalyticsConfig.Transaction.AdminGrant
	if amount > 0 then
		Analytics.earnedVolts(target, amount, txn)
	elseif amount < 0 then
		Analytics.spentVolts(target, -amount, txn)
	end
end

-- One gift to one player. The reason is shown to the admin, so it distinguishes "already owned" from
-- an outright refusal (a personal kart skin they aren't on the allowlist for, a parked ability).
function AdminGifts.give(target: Player, kind: string, id: string?, qty: number?): (boolean, string)
	local DataService = Import("DataService")
	if not DataService:GetProfile(target) then
		return false, "no profile loaded"
	end

	if kind == "Volts" then
		local amount = math.clamp(math.floor(qty or 0), -VOLTS_CAP, VOLTS_CAP)
		if amount == 0 then
			return false, "amount is 0"
		end
		DataService:Increment(target, "Coins", amount)
		logVolts(target, amount)
		return true, string.format("%+d Volts", amount)
	end

	if type(id) ~= "string" or #id == 0 then
		return false, "no id"
	end

	if kind == "Passes" then
		return givePass(target, id)
	end

	if kind == "Items" then
		if not ItemConfig.get(id) then
			return false, `unknown item {id}`
		end
		local want = math.clamp(math.floor(qty or 1), 1, QTY_CAP)
		local landed = Import("InventoryService"):AddItem(target, id, want, SOURCE)
		if landed <= 0 then
			return false, `{id} stack full`
		end
		return true, `{id} x{landed}`
	end

	local Catalog = Import("Catalog")
	local verbs = Catalog.Kinds[kind]
	if not verbs then
		return false, `unknown kind {kind}`
	end
	if verbs.owns(target, id) then
		return false, `{id} already owned`
	end
	if not Catalog.grant(target, kind, id, SOURCE) then
		return false, `{id} refused`
	end
	return true, id
end

-- The mirror of `give`. Volts take a negative amount, items come off the stack, and every catalogue
-- kind routes through Catalog.revoke -- which is where the repair lives (a rack slot backfilled, an
-- equipped kart re-seated, a worn skin taken off), so a take-back lands as cleanly as a purchase does.
function AdminGifts.take(target: Player, kind: string, id: string?, qty: number?): (boolean, string)
	local DataService = Import("DataService")
	if not DataService:GetProfile(target) then
		return false, "no profile loaded"
	end

	if kind == "Volts" then
		local amount = math.clamp(math.abs(math.floor(qty or 0)), 0, VOLTS_CAP)
		if amount == 0 then
			return false, "amount is 0"
		end
		-- Clamped at the wallet: an admin trimming a balance shouldn't be able to leave it negative,
		-- which every "can you afford it" test in the economy reads as a debt you can never clear.
		local have = tonumber(DataService:Get(target, "Coins")) or 0
		local taken = math.min(amount, have)
		if taken <= 0 then
			return false, "wallet already empty"
		end
		DataService:Increment(target, "Coins", -taken)
		logVolts(target, -taken)
		return true, string.format("-%d Volts", taken)
	end

	if type(id) ~= "string" or #id == 0 then
		return false, "no id"
	end

	if kind == "Passes" then
		return takePass(target, id)
	end

	if kind == "Items" then
		local want = math.clamp(math.floor(qty or 1), 1, QTY_CAP)
		if not Import("InventoryService"):RemoveItem(target, id, want) then
			return false, `{id} x{want} not held`
		end
		return true, `{id} -{want}`
	end

	local Catalog = Import("Catalog")
	if not Catalog.Kinds[kind] then
		return false, `unknown kind {kind}`
	end
	if not Catalog.revoke(target, kind, id) then
		return false, `{id} not owned`
	end
	return true, id
end

-- Grant the whole catalogue. Written from the CONFIGS (like /unlock) so it picks up anything added
-- since, and it is idempotent. AdminOnly ability skins stay out -- those are gated by hand, and an
-- admin who wants one can still gift it by id.
function AdminGifts.unlockAll(target: Player): (number, number)
	local Catalog = Import("Catalog")
	local granted, total = 0, 0
	for _, kind in CatalogKinds.List do
		for _, id in CatalogKinds.Kinds[kind].ids() do
			local skin = if kind == "AbilitySkins" then AbilitySkinConfig.findSkin(id) else nil
			if skin and skin.AdminOnly then
				continue
			end
			total += 1
			if Catalog.grant(target, kind, id, SOURCE) then
				granted += 1
			end
		end
	end
	return granted, total
end

-- The mirror of unlockAll: strip the whole catalogue back. Walks the ADMIN id lists so anything gifted
-- from this panel comes off again -- an unlockAll/lockAll pair that disagreed about which ids exist is
-- how a take-all leaves the one admin item it can't see still owned.
function AdminGifts.lockAll(target: Player): (number, number)
	local Catalog = Import("Catalog")
	local removed, total = 0, 0
	for _, kind in CatalogKinds.List do
		for _, id in CatalogKinds.adminIds(kind) do
			total += 1
			if Catalog.revoke(target, kind, id) then
				removed += 1
			end
		end
	end
	return removed, total
end

local function nameOf(uids: { number }): string
	if #uids == 1 then
		local p = Players:GetPlayerByUserId(uids[1])
		return if p then p.DisplayName else tostring(uids[1])
	end
	return string.format("%d player(s)", #uids)
end

-- Panel entry: one gift payload against an already-resolved target set. Returns the
-- (summary, landed) pair AdminActions relays back to the admin's status line.
-- Volts are the one kind left silent: the currency pill animates the change on its own, and the Gift
-- line would read "gave you x1000 1000 Volts" -- the count and the name are the same number.
local function announceGift(target: Player, kind: string, id: string?, qty: number?, by: string?)
	if not (by and id) or kind == "Volts" then
		return
	end
	Import("Notify").gifted(target, { { kind = kind, id = id, qty = qty } }, by)
end

-- `by` is the giver's DISPLAY name, and it is what the toast on the far end is built around: without
-- it a gift arrives out of nowhere, which reads as a bug rather than as news. The chat command has
-- always sent one; the panel's Gift screen did not, so a wheel handed over from the panel landed with
-- nothing on screen to say so.
function AdminGifts.request(payload: any, uids: { number }, by: string?): (string, boolean?)
	local kind = payload.kind
	if type(kind) ~= "string" then
		return "gift needs a kind", false
	end
	if #uids == 0 then
		return "🎁 no target", false
	end
	local id = if type(payload.id) == "string" then payload.id else nil
	local qty = if type(payload.qty) == "number" then payload.qty else nil
	local take = payload.take == true

	local hits, reason = 0, ""
	for _, uid in uids do
		local p = Players:GetPlayerByUserId(uid)
		if not p then
			continue
		end
		if kind == "All" and not take then
			local granted, total = AdminGifts.unlockAll(p)
			hits += 1
			reason = string.format("%d/%d new", granted, total)
		elseif kind == "All" then
			local removed, total = AdminGifts.lockAll(p)
			hits += 1
			reason = string.format("%d/%d taken", removed, total)
		else
			-- Statement, not an if-EXPRESSION: that yields exactly one value, so `why` was always nil and
			-- every one of these paths reported an empty reason.
			local ok, why
			if take then
				ok, why = AdminGifts.take(p, kind, id, qty)
			else
				ok, why = AdminGifts.give(p, kind, id, qty)
			end
			if ok then
				hits += 1
				reason = why
				announceGift(p, kind, id, qty, by)
			elseif reason == "" or hits == 0 then
				reason = why
			end
		end
	end

	-- The verb is in the arrow: a gift goes TO someone, a take comes FROM them. Same status line either
	-- way, so an admin who armed TAKE and forgot can still tell which one just ran.
	local icon = if take then "↩️" else "🎁"
	if hits == 0 then
		return `{icon} {reason}`, false
	end
	return if take then `{icon} {reason} ← {nameOf(uids)}` else `{icon} {reason} → {nameOf(uids)}`, true
end

return AdminGifts
