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
	roster, so being off-shelf is not an absence here: it is a kart that reads "No Stock!" until
	the rotation brings it back. A free kart is never gated.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local KartShopConfig = require(Config.KartShopConfig)
local StockShopConfig = require(Config.StockShopConfig)
local HourlyShopConfig = require(Config.HourlyShopConfig)
local LobbyGuideConfig = require(Config.LobbyGuideConfig)
-- Lazy, like the GarageRefresh require below: GarageData reaches back into this module's neighbours.
local Data = require(script.Parent:WaitForChild("GarageData"))
local AbilityConfigs = require(Shared.Abilities)
local Controllers = script:FindFirstAncestor("Controllers")
local LimitedStock = require(Controllers:WaitForChild("Shared"):WaitForChild("LimitedStock"))

local S = require(script.Parent:WaitForChild("GarageState"))
-- Already loaded by GarageState above; GarageShowroom takes THIS module lazily so the loop stays open.
local Showroom = require(script.Parent:WaitForChild("GarageShowroom"))

local GarageStock = {}

local shelf: any = nil
local abilityShelf: any = nil
local hourlyShelf: any = nil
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

-- The hourly shelf (HourlyShopService) is the only place a spray is offered for Volts, so this is what
-- decides whether the spray strip's CTA is a price or a trip to the Wheels shelf.
--
-- It answers the OPPOSITE way to the two above when the shelf hasn't landed: no shelf means no offer.
-- Those two grey a button when they say no, so a wrong "no" costs a purchase; this one only picks
-- which destination the button has, and the Wheels shelf is always there. A wrong "yes" is a Volts
-- price nothing is actually offering.
function GarageStock.sprayOffer(skinId: string?): { volts: number }?
	-- The onboarding spray beat sells its spray off-shelf (LobbyGuideService.sprayOffer agrees).
	if skinId == LobbyGuideConfig.GuideSpray and Players.LocalPlayer:GetAttribute(LobbyGuideConfig.ATTR) == "spray" then
		local skin = KartShopConfig.skinById(skinId)
		local price = if skin then tonumber(skin.Price) or 0 else 0
		if price > 0 then
			return { volts = price }
		end
	end
	if not (skinId and hourlyShelf and type(hourlyShelf.sprays) == "table") then
		return nil
	end
	for _, offer in hourlyShelf.sprays do
		if offer.id == skinId then
			return offer
		end
	end
	return nil
end

-- The SKIN half of the same shelf -- the paid row, which carries kart and ability skins together.
-- Same "no shelf means no offer" rule as the sprays above and for the same reason: it picks which
-- destination a button has, never whether one exists.
function GarageStock.skinOffer(kind: string, id: string?): any?
	if not (id and hourlyShelf and type(hourlyShelf.paid) == "table") then
		return nil
	end
	for _, offer in hourlyShelf.paid do
		if offer.id == id and offer.kind == kind then
			return offer
		end
	end
	return nil
end

-- Is the hourly shelf CARRYING this skin right now, parent ownership aside. `offered` below is the
-- stricter question -- can this player buy it -- and it is the wrong one to ask about what the podium
-- SHOWS: a card that sent the player to the garage to look at a skin has to show them the skin, even
-- when the kart or ability under it is not theirs yet. That is the whole point of the trip.
function GarageStock.skinOnShelf(kind: string, id: string?): boolean
	return id ~= nil and id ~= "Default" and GarageStock.skinOffer(kind, id) ~= nil
end

-- WHY a skin cannot be bought right now, or nil when it can. One answer, asked by both the button's
-- label and the press behind it, so the two can never say different things.
--
--   "parent"   you do not own the kart / ability it goes on -- go and get that first
--   "stock"    you do, but the hourly shelf is not carrying it today
--   "soldout"  every copy that will ever exist has been sold; there is nowhere to send them
--
-- `parentKind`/`parentId` come back with "parent" so the caller can send the player at the right tab
-- without working out what a skin belongs to a second time.
export type SkinBlock = { reason: string, parentKind: string?, parentId: string? }

function GarageStock.skinBlocked(kind: string, id: string?): SkinBlock?
	if not id or id == "Default" then
		return nil
	end
	-- Outranks every shelf answer below: a shelf says "not today", this says "never again".
	if LimitedStock.isSoldOut(id) then
		return { reason = "soldout" }
	end
	local parentKind, parentId = HourlyShopConfig.parentOf({ kind = kind, id = id } :: any)
	if HourlyShopConfig.RequireParentOwned and parentKind and parentId then
		-- GarageData.owns takes the CatalogKinds kind, which is exactly what parentOf hands back.
		if not Data.owns(parentKind, parentId) then
			return { reason = "parent", parentKind = parentKind, parentId = parentId }
		end
	end
	-- Checked only once the shelf has LANDED. An empty shelf is a round trip in progress, not a sold
	-- out garage, and greying every skin for the length of it is the same mistake inStock avoids.
	if HourlyShopConfig.RequireOnShelf and hourlyShelf and not GarageStock.skinOffer(kind, id) then
		return { reason = "stock" }
	end
	return nil
end

-- Is this on sale RIGHT NOW, off whichever shelf carries it. Each CTA already asks its own half of
-- this; gathering them here is what lets the rail stop greying out the very thing the button beside it
-- is offering — an unowned card the garage is selling this cycle reads bright, not shadowed.
-- `kind` is the CatalogKinds name, the same one the tiles and GarageData.owns speak.
function GarageStock.offered(kind: string, id: string?): boolean
	if not id or id == "Default" then
		return false
	end
	if kind == "Karts" then
		return GarageStock.inStock(id)
	elseif kind == "Abilities" then
		return GarageStock.abilityInStock(id)
	elseif kind == "Paints" then
		return GarageStock.sprayOffer(id) ~= nil
	end
	-- Every other kind is a SKIN, and the hourly shelf is the only place one is sold -- so it has to be
	-- ON that shelf, not merely unblocked. skinBlocked alone was too generous in both directions: it
	-- passes while the shelf is still in flight (deliberately, so a BUY button isn't greyed for a round
	-- trip), and it says nothing about the PARENT's shelf, which is where this went wrong -- an ability
	-- being in stock this cycle is not an offer on any of its skins.
	return GarageStock.skinOffer(kind, id) ~= nil and GarageStock.skinBlocked(kind, id) == nil
end

-- Lazy: GarageRefresh requires this module for the stock readout, so a top-level require would cycle.
local function repaint()
	local Refresh = script.Parent:FindFirstChild("GarageRefresh")
	if Refresh and S.screen and S.screen.Enabled then
		-- The podium's silhouette is baked in at PLACEMENT (parts flattened, decals stripped), so a kart
		-- the rotation just put on the shelf would stay a shadow until something else happened to re-place
		-- it. Same call the kart-purchase path makes, for the same reason.
		Showroom.refreshLocked(S.index, S.selectedSkin, S.selectedModelSkin)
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
		Network.onClient(updateEvent, function(payload)
			if type(payload) == "table" then
				apply(payload)
				repaint()
			end
		end)

		task.spawn(function()
			local ok, payload = Network.invoke(fetch)
			if type(payload) == "table" then
				apply(payload)
				repaint()
			elseif not ok and payload ~= nil then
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
	-- Per player and re-pushed on every reroll, so this follows the pushes as well as fetching once --
	-- a shelf skipped forward in the shop must move the garage's spray CTA with it.
	follow("HourlyShelfUpdate", "HourlyShelf", "hourly", function(payload)
		hourlyShelf = payload
	end)
	-- Not a shelf: LimitedStock keeps its own subscription (the shop card reads it too) and this only
	-- repaints when a copy sells somewhere. It starts itself, so no fetch belongs here.
	LimitedStock.onChange(repaint)
end

return GarageStock
