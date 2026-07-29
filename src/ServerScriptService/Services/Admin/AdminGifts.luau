--!strict
--@title: AdminGifts
--[[@description:
	Hand a player anything: Volts, inventory items, or any catalogue kind (karts, abilities, paints,
	kart skins, ability skins). Serves both the admin panel's Gift tab and the /give chat command.

	Every catalogue kind routes through the same Catalog verbs a purchase uses, so a gift lands
	identically to a bought one -- ownership, analytics and replication included.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local CatalogKinds = require(ReplicatedStorage.Config.CatalogKinds)
local ItemConfig = require(ReplicatedStorage.Config.ItemConfig)
local AbilitySkinConfig = require(ReplicatedStorage.Config.AbilitySkinConfig)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local AdminGifts = {}

local SOURCE = AnalyticsConfig.RewardSource.Admin
local VOLTS_CAP = 1e9
local QTY_CAP = 9999

-- The two granted-but-never-owned kinds come first; the rest are the catalogue's own order.
AdminGifts.List = { "Volts", "Items" }
for _, kind in CatalogKinds.List do
	table.insert(AdminGifts.List, kind)
end

-- Every id a kind can hand over. Volts has none (the amount is the payload).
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
	local spec = CatalogKinds.Kinds[kind]
	return if spec then spec.ids() else {}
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
		return true, string.format("%+d Volts", amount)
	end

	if type(id) ~= "string" or #id == 0 then
		return false, "no id"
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

local function nameOf(uids: { number }): string
	if #uids == 1 then
		local p = Players:GetPlayerByUserId(uids[1])
		return if p then p.DisplayName else tostring(uids[1])
	end
	return string.format("%d player(s)", #uids)
end

-- Panel entry: one gift payload against an already-resolved target set. Returns the
-- (summary, landed) pair AdminActions relays back to the admin's status line.
function AdminGifts.request(payload: any, uids: { number }): (string, boolean?)
	local kind = payload.kind
	if type(kind) ~= "string" then
		return "gift needs a kind", false
	end
	if #uids == 0 then
		return "🎁 no target", false
	end
	local id = if type(payload.id) == "string" then payload.id else nil
	local qty = if type(payload.qty) == "number" then payload.qty else nil

	local hits, reason = 0, ""
	for _, uid in uids do
		local p = Players:GetPlayerByUserId(uid)
		if not p then
			continue
		end
		if kind == "All" then
			local granted, total = AdminGifts.unlockAll(p)
			hits += 1
			reason = string.format("%d/%d new", granted, total)
		else
			local ok, why = AdminGifts.give(p, kind, id, qty)
			if ok then
				hits += 1
				reason = why
			elseif reason == "" or hits == 0 then
				reason = why
			end
		end
	end

	if hits == 0 then
		return `🎁 {reason}`, false
	end
	return `🎁 {reason} → {nameOf(uids)}`, true
end

return AdminGifts
