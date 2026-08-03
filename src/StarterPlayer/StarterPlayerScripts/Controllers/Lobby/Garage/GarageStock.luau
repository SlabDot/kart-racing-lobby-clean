--!nonstrict
--@title: GarageStock
--[[@description:
	The garage's view of the rotating kart shelf (KartStockService): which karts are buyable this
	cycle. Read by GarageRefresh to paint the stock readout, and by GarageActions to refuse a press
	the server would only bounce. The reset time is deliberately NOT shown here.

	Nothing runs out -- a shelved kart is buyable for the whole cycle. The garage shows the WHOLE
	roster, so being off-shelf is not an absence here: it is a kart that reads "NOT IN STOCK!" until
	the rotation brings it back. A free kart is never gated.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local KartShopConfig = require(Config.KartShopConfig)

local S = require(script.Parent:WaitForChild("GarageState"))

local GarageStock = {}

local shelf: any = nil
local started = false

-- Empty until the shelf lands, and an empty shelf must not read as "everything sold out" — a garage
-- opened during that round trip would grey every BUY button it has.
local function offerFor(kartId: string): any
	if not (shelf and shelf.offers) then
		return nil
	end
	for _, offer in shelf.offers do
		if offer.kartId == kartId then
			return offer
		end
	end
	return nil
end

-- A starter, or a shelf that hasn't arrived yet, is never gated -- so both answer true rather than
-- greying every BUY button in the garage for the length of a round trip.
function GarageStock.inStock(kartId: string?): boolean
	if not kartId or KartShopConfig.isFreeKart(kartId) then
		return true
	end
	if not (shelf and shelf.offers and #shelf.offers > 0) then
		return true
	end
	return offerFor(kartId) ~= nil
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
	task.spawn(function()
		Network.OnClientEvent("KartShelfUpdate"):Connect(function(payload)
			if type(payload) == "table" then
				shelf = payload
				repaint()
			end
		end)
	end)

	task.spawn(function()
		local ok, payload = pcall(function()
			return Network:InvokeServer("KartShelf")
		end)
		if ok and type(payload) == "table" then
			shelf = payload
			repaint()
		else
			warn(`[GarageStock] could not fetch the kart shelf: {payload}`)
		end
	end)
end

return GarageStock
