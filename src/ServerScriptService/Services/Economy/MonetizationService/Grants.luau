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
local TokenConfig = require(Config.TokenConfig)
local PriceConfig = require(Config.PriceConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local Catalog = require(script.Parent.Catalog)

local Grants = {}

export type Missed = { kind: string, id: string, qty: number?, kart: string?, duplicate: boolean? }

export type Report = {
	volts: number,
	-- What actually landed, in grant order. An entry marked `duplicate` landed as a TOKEN -- a spare
	-- copy in the inventory (Config/TokenConfig) -- because the player already owned the thing itself.
	given: { Missed },
	missed: { Missed }, -- what didn't: `kind` is a CatalogKinds kind, or "Items"
}

-- `sku` is what the economy log calls the purchase (the product / gamepass / crate name), so a Volts
-- inflow can be traced back to the row that paid it.
--
-- `perKartPaints` makes a spray in this grant unlock for ONE of the player's karts instead of all of
-- them -- what a crate pays out. Buying a spray outright still covers the whole garage, which is the
-- difference between the two: the shop sells the paint, the wheel gives you it on a kart. The kart is
-- rolled per spray (KartShopService.rollSprayKart) and reported back, so the reveal can name it.
-- What a DUPLICATE becomes: a spare copy in the inventory, a tradeable token rather than a second
-- unlock the player already has. Every path that can hand over something already owned asks this --
-- a crate roll, a bundle, a Robux buy off the stock shelf -- so the answer is the same one everywhere.
--
-- SPRAYS ARE THE EXCEPTION: a spray unlocks ON a kart rather than being a thing you hold, so a spare
-- one is a backpack row that means nothing. False here is the caller's cue to pay it back instead.
function Grants.spare(player: Player, kind: string, id: string, source: string?): boolean
	if kind == "Paints" then
		return false
	end
	return Import("InventoryService"):AddToken(player, kind, id, source)
end

function Grants.apply(
	player: Player,
	grant: ShopConfig.Grant,
	sku: string,
	transaction: string?,
	perKartPaints: boolean?
): Report
	local DataService = Import("DataService")
	local Analytics = Import("Analytics")
	local txn = transaction or AnalyticsConfig.Transaction.ProductPurchase
	local source = AnalyticsConfig.SourceOfTransaction[txn] or AnalyticsConfig.RewardSource.Purchase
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

	-- A rental is reported as an ITEM, because that is what it is: the token in the backpack. Saying
	-- "Abilities / UFO" instead would have every notice and every reward tile announce an unlock the
	-- player did not get.
	if grant.rentals then
		local Inventory = Import("InventoryService")
		local TempAbility = Import("TempAbilityService")
		for _, rental in grant.rentals do
			local abilityId = rental.ability or TempAbility.rollRental(player, rental.rarity)
			local seconds = math.floor(rental.minutes * 60)
			local itemId = abilityId and TokenConfig.tempIdFor(abilityId, seconds)
			local landed = abilityId ~= nil
				and Inventory:AddTempAbility(player, abilityId, seconds, source)
			table.insert(if landed then report.given else report.missed, {
				kind = "Items",
				id = itemId or `rental:{rental.rarity or "any"}`,
				qty = 1,
			})
		end
	end

	for _, kind in CatalogKinds.List do
		local ids = (grant :: any)[CatalogKinds.Kinds[kind].grantField]
		if ids then
			for _, id in ids do
				-- Rolled per spray, not once for the grant: two paints in one drop should be able to land
				-- on two different karts. Blind to what is already painted (KartShopService.rollSprayKart)
				-- -- the wheel is priced with duplicates in it. nil for a player who somehow owns no kart,
				-- which falls back to the outright unlock rather than dropping the reward on the floor.
				local kart = if perKartPaints and kind == "Paints"
					then Import("KartShopService").rollSprayKart(player)
					else nil
				local granted = Catalog.grant(player, kind, id, source, kart)
				-- Already owned mints a TOKEN (Grants.spare). USE on it stays refused -- it is there to be
				-- gifted or sold, which is what makes a duplicate worth having. A spray has no spare, so it
				-- stays a MISS and the caller pays it out in Volts instead.
				local duplicate = not granted and Grants.spare(player, kind, id, source)
				-- `id` stays BARE and the kart rides alongside it. Folding them into "Kart3:Crimson" would
				-- reach voltsValueOf as an id no price table has ever heard of, and the duplicate refund
				-- would silently fall to the wheel-share floor instead of half the paint's real price.
				table.insert(if granted or duplicate then report.given else report.missed, {
					kind = kind,
					id = id,
					kart = kart,
					duplicate = if duplicate then true else nil,
				})
			end
		end
	end

	if grant.fn then
		grant.fn(player)
	end
	return report
end

-- The report as REWARDS -- the (kind, id, qty) vocabulary every surface that describes a payout already
-- speaks (a crate's drop table, a bundle's contents, the reveal). What LANDED only: a caller telling
-- the player what they got must not name the thing that didn't fit.
function Grants.rewardsOf(report: Report): { CatalogKinds.Reward }
	local out: { CatalogKinds.Reward } = {}
	if report.volts > 0 then
		table.insert(out, { kind = "Volts", id = "Volts", qty = report.volts })
	end
	for _, entry in report.given do
		table.insert(out, {
			kind = entry.kind,
			id = entry.id,
			qty = entry.qty,
			kart = entry.kart,
			duplicate = entry.duplicate,
		})
	end
	return out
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
