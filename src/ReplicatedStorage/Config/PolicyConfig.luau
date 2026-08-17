--!strict
--@title: PolicyConfig
--[[@description:
	Roblox account policy, as this game has to obey it: whether a player may be OFFERED paid random
	items. For us that means the Wheels -- crates, bought with Robux or with Volts.

	PolicyService is server-only and asynchronous, so PolicyGate asks it once per player and stamps
	the answer on the player as an attribute. This module owns the attribute name, the "is this thing
	a paid random item" test and the refusal wording, so the server gates and the shop UI can never
	disagree about either. Shared: read it from a service or a controller.

	A crate is identified by its ItemConfig KIND, never by id -- a new crate is compliant the day it
	is added, without anyone remembering this file exists.
]]

local ItemConfig = require(script.Parent.ItemConfig)
local ShopConfig = require(script.Parent.ShopConfig)

local PolicyConfig = {}

-- Set by PolicyGate; replicates with the player, so a controller can read it without a remote.
PolicyConfig.ATTR = "PaidRandomRestricted"

-- One wording for every surface that has to say no. Deliberately says nothing about age or region:
-- the player did not choose this and does not need it explained back at them.
-- The words live in NoticeConfig with every other line the game says; this only re-exports them so a
-- server caller does not have to know which config owns the wording.
PolicyConfig.REFUSAL_LINE = require(script.Parent.NoticeConfig).Text.PolicyBlocked

function PolicyConfig.restricted(player: Player): boolean
	return player:GetAttribute(PolicyConfig.ATTR) == true
end

function PolicyConfig.isRandomItem(itemId: string): boolean
	local item = ItemConfig.get(itemId)
	return item ~= nil and item.kind == "crate"
end

-- A grant is random when anything it hands over is. Grants nest one level (a product hands items),
-- which is the whole shape -- a crate's own drop table is rolled at OPEN time, not at purchase, and
-- opening one you already own is not a purchase.
function PolicyConfig.isRandomGrant(grant: any): boolean
	if type(grant) ~= "table" or type(grant.items) ~= "table" then
		return false
	end
	for itemId, count in grant.items do
		if type(itemId) == "string" and (tonumber(count) or 0) > 0 and PolicyConfig.isRandomItem(itemId) then
			return true
		end
	end
	return false
end

function PolicyConfig.isRandomProduct(productName: string): boolean
	for _, row in ShopConfig.Products do
		if row.product == productName then
			return PolicyConfig.isRandomGrant(row.grant)
		end
	end
	return false
end

function PolicyConfig.isRandomGamepass(name: string): boolean
	for _, row in ShopConfig.Gamepasses do
		if row.name == name then
			return PolicyConfig.isRandomGrant(row.grant)
		end
	end
	return false
end

return PolicyConfig
