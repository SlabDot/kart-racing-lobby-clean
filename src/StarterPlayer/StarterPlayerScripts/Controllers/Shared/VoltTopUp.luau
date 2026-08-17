--!strict
--@title: VoltTopUp
--[[@description:
	What a price the player cannot pay now DOES: the smallest Volt pack that covers the shortfall is
	prompted where they stand, instead of dropping them on the packs shelf to work out which one that
	is. Short 100 gets the 250; short 1000 gets the 1200.

	Only packs the live storefront actually prices are offered -- a row whose dashboard product does
	not exist prompts nothing, so it is no answer to a refusal either. Same rule the packs shelf
	draws by.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers:WaitForChild("DataController"))

local VoltTopUp = {}

export type Pack = { product: string, volts: number }

-- Lazy to break a cycle: MonetizationController requires RewardNotice, which requires this.
local function monetization(): any
	return require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController")) :: any
end

-- The packs on sale, smallest first. `shelf` rows are products sold on some other surface (the
-- Exclusive Wheel's bulk tiers) and hidden rows never reach the storefront at all, so what is left is
-- the Volts ladder.
local function packs(): { Pack }
	local store = monetization().storefront()
	local sold: { [string]: boolean } = {}
	if type(store) == "table" and type(store.products) == "table" then
		for _, row in store.products do
			if not row.shelf then
				sold[row.product] = true
			end
		end
	end
	local out: { Pack } = {}
	for _, row in ShopConfig.Products do
		local volts = row.grant and row.grant.volts
		if volts and volts > 0 and sold[row.product] then
			table.insert(out, { product = row.product, volts = volts })
		end
	end
	table.sort(out, function(a, b)
		return a.volts < b.volts
	end)
	return out
end

function VoltTopUp.balance(): number
	return tonumber(DataController:Get("Coins")) or 0
end

-- What is still missing for a `cost` purchase. 0 means it is affordable, which is a press that should
-- never have reached here.
function VoltTopUp.shortfall(cost: number?): number
	return math.max(0, (tonumber(cost) or 0) - VoltTopUp.balance())
end

-- The pack to offer for a shortfall: the smallest that clears it in one purchase. Nothing clears a
-- shortfall bigger than the top pack, so that one is offered instead and the next press asks again
-- with what is left over.
function VoltTopUp.packFor(shortfall: number): Pack?
	local list = packs()
	for _, pack in list do
		if pack.volts >= shortfall then
			return pack
		end
	end
	return list[#list]
end

-- The whole move: work out the shortfall, pick the pack, prompt it. Returns the pack prompted, or nil
-- when there is nothing to prompt -- no price to size against, nothing actually short, or no pack on
-- sale. The caller's refusal toast is the whole answer in that case.
function VoltTopUp.prompt(cost: number?): Pack?
	local short = VoltTopUp.shortfall(cost)
	if short <= 0 then
		return nil
	end
	local Monetization = monetization()
	-- Roblox's own dialog is on screen, or has just closed over this press. A prompt fired into that is
	-- one the player never sees themselves ask for.
	if Monetization.promptSettle() > 0 then
		return nil
	end
	local pack = VoltTopUp.packFor(short)
	if not pack then
		return nil
	end
	Monetization:PromptProduct(pack.product)
	return pack
end

return VoltTopUp
