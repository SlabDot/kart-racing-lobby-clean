--!nonstrict
--@title: GarageStock
--[[@description:
	The garage's view of the two rotating shelves -- karts (KartStockService) and abilities
	(StockShopService) -- i.e. what Volts may buy this cycle. Read by GarageRefresh to paint the stock
	readout, and by GarageActions to refuse a press the server would only bounce. The reset time is
	deliberately NOT shown here.

	BOTH shelves, because the garage sells both and the ability half is the same shelf the StockShop
	panel is showing: one surface saying NO STOCK while the other sells it is the bug this exists to
	prevent.

	Nothing runs out -- a shelved item is buyable for the whole cycle. The garage shows the WHOLE
	roster, so being off-shelf is not an absence here: it is a kart that reads "NOT IN STOCK!" until
	the rotation brings it back. A free kart is never gated.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local KartShopConfig = require(Config.KartShopConfig)
local StockShopConfig = require(Config.StockShopConfig)
local AbilityConfigs = require(Shared.Abilities)

local S = require(script.Parent:WaitForChild("GarageState"))

local GarageStock = {}

local shelf: any = nil
local abilityShelf: any = nil
local started = false

-- Empty until the shelf lands, and an empty shelf must not read as "everything sold out" — a garage
-- opened during that round trip would grey every BUY button it has.
local function shelved(payload: any, field: string, id: string): boolean
	if not (payload and type(payload.offers) == "table" and #payload.offers > 0) then
		return true
	end
	for _, offer in payload.offers do
		if offer[field] == id then
			return true
		end
	end
	return false
end

-- A starter, or a shelf that hasn't arrived yet, is never gated -- so both answer true rather than
-- greying every BUY button in the garage for the length of a round trip.
function GarageStock.inStock(kartId: string?): boolean
	if not kartId or KartShopConfig.isFreeKart(kartId) then
		return true
	end
	return shelved(shelf, "kartId", kartId)
end

-- The same pool the server draws the ability shelf from, so "never shelved" here and "never gated"
-- there are one answer: an ability outside it (a starter, an excluded id) is always buyable.
local sellableAbilities: { [string]: boolean }? = nil

local function isSellableAbility(abilityId: string): boolean
	if not sellableAbilities then
		local set = {}
		for _, id in StockShopConfig.poolFrom(AbilityConfigs.playerIds()) do
			set[id] = true
		end
		sellableAbilities = set
	end
	return (sellableAbilities :: any)[abilityId] == true
end

-- The ability half of the same question, off the SAME shelf the StockShop panel paints -- the garage
-- used to answer "in stock" for every ability and sell one the shop was greying out.
function GarageStock.abilityInStock(abilityId: string?): boolean
	if not abilityId or not isSellableAbility(abilityId) then
		return true
	end
	return shelved(abilityShelf, "abilityId", abilityId)
end

-- Lazy: GarageRefresh requires this module for the stock readout, so a top-level require would cycle.
local function repaint()
	local Refresh = script.Parent:FindFirstChild("GarageRefresh")
	if Refresh and S.screen and S.screen.Enabled then
		require(Refresh).refresh()
	end
end

function GarageStock.start()
	if started then
		return
	end
	started = true

	-- EVERY line that touches Network goes on its own thread. Both the connect and the invoke resolve
	-- their remote through a bare WaitForChild (Network creates remotes server-side, the client waits),
	-- and this is called from GarageHud.build on the garage's Init thread — so a place whose
	-- KartStockService hasn't run yet, or doesn't run at all, would stop the build dead at this line
	-- and leave every control bound after it (the CTA, the mode tabs, the stock widgets) dead.
	-- Stock is optional decoration on the garage; it must never be able to hold the garage up.
	local function follow(updateEvent: string, fetch: string, what: string, apply: (any) -> ())
		task.spawn(function()
			Network.OnClientEvent(updateEvent):Connect(function(payload)
				if type(payload) == "table" then
					apply(payload)
					repaint()
				end
			end)
		end)

		task.spawn(function()
			local ok, payload = pcall(function()
				return Network:InvokeServer(fetch)
			end)
			if ok and type(payload) == "table" then
				apply(payload)
				repaint()
			else
				warn(`[GarageStock] could not fetch the {what} shelf: {payload}`)
			end
		end)
	end

	follow("KartShelfUpdate", "KartShelf", "kart", function(payload)
		shelf = payload
	end)
	follow("StockShelfUpdate", "StockShelf", "ability", function(payload)
		abilityShelf = payload
	end)
end

return GarageStock
