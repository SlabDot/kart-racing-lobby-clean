--!strict

--@title: Grants
--[[@description:
	Runs a Grant -- the `{ volts = …, items = …, karts = … }` table a product row, a gamepass row or a
	crate drop hands over. One executor for all three, so a new bundle or a new drop is a data row
	rather than another handler function.

	Reports back what could NOT be given (an item at its stack cap, an unlock already owned) so the
	caller can pay it back; a grant that silently no-ops is a player who paid and got nothing.

	Wired up by MonetizationService; do not require directly.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local ShopConfig = require(Config.ShopConfig)
local CatalogKinds = require(Config.CatalogKinds)
local ItemConfig = require(Config.ItemConfig)
local PriceConfig = require(Config.PriceConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local Catalog = require(script.Parent.Catalog)

local Grants = {}

export type Missed = { kind: string, id: string, qty: number? }

export type Report = {
	volts: number,
	given: { Missed }, -- what actually landed, in grant order
	missed: { Missed }, -- what didn't: `kind` is a CatalogKinds kind, or "Items"
}

-- `sku` is what the economy log calls the purchase (the product / gamepass / crate name), so a Volts
-- inflow can be traced back to the row that paid it.
function Grants.apply(player: Player, grant: ShopConfig.Grant, sku: string, transaction: string?): Report
	local DataService = Import("DataService")
	local Analytics = Import("Analytics")
	local source = AnalyticsConfig.RewardSource.Purchase
	local txn = transaction or AnalyticsConfig.Transaction.ProductPurchase
	local report: Report = { volts = 0, given = {}, missed = {} }

	if grant.volts and grant.volts > 0 then
		DataService:Increment(player, "Coins", grant.volts)
		Analytics.earnedVolts(player, grant.volts, txn, sku)
		report.volts = grant.volts
	end

	if grant.items then
		local Inventory = Import("InventoryService")
		for itemId, qty in grant.items do
			-- AddItem clamps at the stack cap and answers with what it actually took.
			local added = Inventory:AddItem(player, itemId, qty, source)
			table.insert(if added > 0 then report.given else report.missed, {
				kind = "Items",
				id = itemId,
				qty = if added > 0 then added else qty,
			})
		end
	end

	for _, kind in CatalogKinds.List do
		local ids = (grant :: any)[CatalogKinds.Kinds[kind].grantField]
		if ids then
			for _, id in ids do
				local granted = Catalog.grant(player, kind, id, source)
				table.insert(if granted then report.given else report.missed, { kind = kind, id = id })
			end
		end
	end

	if grant.fn then
		grant.fn(player)
	end
	return report
end

-- What a missed entry is worth in Volts, so a caller can pay it back at whatever rate it chooses.
-- An unlock is worth its shop price; an item is worth its ItemConfig value.
function Grants.voltsValueOf(entry: Missed): number
	if entry.kind == "Items" then
		local item = ItemConfig.get(entry.id)
		return (if item then item.value else 0) * (entry.qty or 1)
	end
	return PriceConfig.voltsOr(entry.kind :: any, entry.id)
end

return Grants
