--!strict

--@title: Storefront
--[[@description:
	What the client is allowed to see (the Storefront RemoteFunction) and how it asks to buy a
	catalogue item (RequestCatalogPurchase). Only what MarketplaceService actually returned is
	listed, so a row whose product hasn't been made yet is invisible rather than a button that
	prompts nothing.

	Prices are the dashboard's and stay that way: the catalog is re-read on a timer and, when a price
	actually moved, the rebuilt payload is pushed over StorefrontUpdated. A reprice reaches live
	servers without a shutdown. Wired up by MonetizationService; do not require directly.

	Every Robux number leaves here scaled to the ASKING PLAYER's region (PriceLevels), because that is
	what the purchase prompt will charge. The payload is therefore built once and handed out per
	player -- never FireAllClients, which is how the whole game came to quote one region's prices.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local Signal = require(Shared.Signal)
local ShopConfig = require(Config.ShopConfig)
local PriceConfig = require(Config.PriceConfig)
local CatalogKinds = require(Config.CatalogKinds)
local AnalyticsConfig = require(Config.AnalyticsConfig)
local Log = require(Shared.Log)
local Catalog = require(script.Parent.Catalog)
local PriceLevels = require(script.Parent.PriceLevels)

local Storefront = {}

-- Per second. Opening a tab is one request; a prompt is a deliberate press.
local PROMPT_RATE = 2

-- How often the dashboard is re-read. One paged call plus one lookup per gamepass, nowhere near
-- MarketplaceService's throttle, and slow enough that a live server isn't polling the web for a
-- number that changes a few times a year.
local REFRESH_PERIOD = 300

local products: any
local gamepasses: any
local payload: any = nil
local building = false
local built = Signal.New()

-- One scaled copy per distinct price level rather than per player: a full server is a handful of
-- regions, not fifty payloads. Dropped whenever the base payload is rebuilt.
local scaledByLevel: { [number]: any } = {}

local function cardOf(row: any, robux: number): any
	return {
		title = row.title,
		icon = row.icon,
		tag = row.tag,
		rarity = row.rarity,
		robux = robux,
		-- Carried through so the client can tell a Volt pack from a row that belongs to some other
		-- surface; without it the pack cards would draw every product in the payload.
		shelf = row.shelf,
	}
end

local function buildPayload(): any
	local out = {
		catalog = {} :: { [string]: { [string]: number } },
		products = {} :: { any },
		passes = {} :: { any },
		probe = nil :: number?,
		-- The streak buy-back is priced per RUNG rather than per item, so it rides its own list.
		-- 0 where the rung's product hasn't been made: the modal hides its Robux button on one.
		streak = {} :: { number },
	}
	for i, productId in PriceConfig.StreakRecoverProducts do
		out.streak[i] = products.GetPriceById(productId) or 0
	end
	for _, kind in Catalog.ORDER do
		out.catalog[kind] = {}
	end

	-- A catalogue item is on sale exactly when its product exists -- by pinned id where CatalogKinds
	-- gives one, by name otherwise. The price shown is the dashboard's, not PriceConfig's: the two
	-- should agree, but the one the player is charged wins.
	for _, entry in Catalog.entries() do
		local price = if entry.productId
			then products.GetPriceById(entry.productId)
			else products.GetPriceByName(entry.product)
		if price then
			out.catalog[entry.kind][entry.id] = price
		end
	end

	for _, row in ShopConfig.Products do
		local productId = if row.id then row.id else products.GetIdByName(row.product)
		local price = if row.hidden
			then nil
			elseif row.id then products.GetPriceById(row.id)
			else products.GetPriceByName(row.product)
		if price then
			local card = cardOf(row, price)
			card.product = row.product
			table.insert(out.products, card)
		end
		-- Any real product id will do: the client asks MarketplaceService what IT would be charged for
		-- this one and reads the subscriber discount off the answer (see MonetizationController). A
		-- discount is per-account, so the server cannot know it -- every number here is the same for
		-- everyone in the region.
		if not out.probe and typeof(productId) == "number" then
			out.probe = productId
		end
	end

	-- Priced means sellable, passes included: GetPriceById publishes 0 for a pass that is off sale (or
	-- was never put on it), and a 0 on a card reads as FREE. A superseded pass drops off the shelf on
	-- its own the moment it is taken off sale on the dashboard.
	for _, row in ShopConfig.Gamepasses do
		local price = if gamepasses.GetIdByName(row.name) then gamepasses.GetPriceById(row.id) else 0
		if price > 0 then
			local card = cardOf(row, price)
			card.name = row.name
			table.insert(out.passes, card)
		end
	end

	return out
end

-- One build for the whole server. Start prewarms it, so in practice every request finds it already
-- there; the wait is for the join that beats the prewarm home.
local function getPayload(): any
	if not payload and not building then
		building = true
		local ok, result = pcall(buildPayload)
		building = false
		if ok then
			payload = result
		else
			warn(`[Storefront] failed to build: {result}`)
			payload = { catalog = {}, products = {}, passes = {}, streak = {} }
		end
		built:Fire()
	end
	if not payload then
		built:Wait()
	end
	return payload
end

local function scaleCards(rows: { any }, level: number): { any }
	local out = table.create(#rows)
	for i, card in rows do
		local copy = table.clone(card)
		copy.robux = PriceLevels.scale(card.robux, level)
		out[i] = copy
	end
	return out
end

-- What one player is allowed to see: the same payload with every Robux number moved to their region.
local function payloadFor(player: Player): any
	local base = getPayload()
	local level = PriceLevels.levelOf(player)
	local cached = scaledByLevel[level]
	if cached then
		return cached
	end
	local out = {
		catalog = {} :: { [string]: { [string]: number } },
		products = scaleCards(base.products, level),
		passes = scaleCards(base.passes, level),
		probe = base.probe,
		streak = {} :: { number },
	}
	for i, price in base.streak do
		out.streak[i] = PriceLevels.scale(price, level)
	end
	for kind, byId in base.catalog do
		local scaled = {}
		for id, price in byId do
			scaled[id] = PriceLevels.scale(price, level)
		end
		out.catalog[kind] = scaled
	end
	scaledByLevel[level] = out
	return out
end

local function publishTo(player: Player)
	local ok, result = pcall(payloadFor, player)
	if ok then
		Network:FireClient("StorefrontUpdated", player, result)
	else
		warn(`[Storefront] could not publish to {player.Name}: {result}`)
	end
end

function Storefront.Init(productsModule: any, gamepassesModule: any)
	products = productsModule
	gamepasses = gamepassesModule
	payload = nil
	Network.getRemoteEvent("RequestCatalogPurchase")
	Network.getRemoteEvent("StorefrontUpdated")
	Network.getRemoteFunction("Storefront")
end

-- Re-read the dashboard and republish only on a real move. Rebuilding unconditionally would push an
-- identical payload to every client every period; the client repaints its shop on receipt.
local function refreshLoop()
	while true do
		task.wait(REFRESH_PERIOD)
		local ok, moved = pcall(function()
			return products.Refresh() or gamepasses.RefreshPrices()
		end)
		if ok and moved then
			local rebuilt, result = pcall(buildPayload)
			if rebuilt then
				payload = result
				table.clear(scaledByLevel)
				for _, player in Players:GetPlayers() do
					publishTo(player)
				end
			else
				warn(`[Storefront] refresh rebuild failed: {result}`)
			end
		elseif not ok then
			warn(`[Storefront] refresh failed: {moved}`)
		end
	end
end

function Storefront.Start(analytics: any)
	local promptLimit = RateLimit.New(PROMPT_RATE)

	Network.getRemoteFunction("Storefront").OnServerInvoke = function(player)
		return payloadFor(player)
	end
	-- A level that lands after the player already has their payload has to re-publish it, and that is
	-- the ORDINARY case: the fetch is a web call and the client asks the moment it boots.
	PriceLevels.Start(publishTo)
	-- Every client asks for this the moment it boots; building it now means the first join is served
	-- from cache instead of paying for the gamepass price lookups itself.
	task.spawn(getPayload)
	task.spawn(refreshLoop)

	Network.OnServerEvent("RequestCatalogPurchase"):Connect(function(player, kind, id)
		if type(kind) ~= "string" or type(id) ~= "string" then
			return
		end
		if not promptLimit:CheckRate(player) then
			return
		end
		-- Buying for YOURSELF: a second copy of something you own is a spare in the backpack, so owning
		-- it is not a refusal here. The gift door asks without this, since a duplicate is not a present.
		local allowed, reason = Catalog.canBuy(player, kind, id, true)
		if not allowed then
			Network:FireClient("ShopPaymentFinished", player, false)
			Log.print(`[Storefront] {player.Name} cannot buy {kind}/{id}: {reason}`)
			return
		end
		local productId = CatalogKinds.productId(kind, id)
		-- Statement, not an if-EXPRESSION: that yields one value, so `err` was always nil and a failed
		-- prompt warned literally "nil".
		local ok, err
		if productId then
			ok, err = products.PromptById(player, productId)
		else
			ok, err = products.Prompt(player, CatalogKinds.productName(kind, id))
		end
		if not ok then
			Network:FireClient("ShopPaymentFinished", player, false)
			warn(`[Storefront] {err}`)
			return
		end
		Network:FireClient("ProductPurchaseStatus", player, "Begin")
		analytics.funnel(player, "Purchase", "PromptShown", {
			currency = AnalyticsConfig.CURRENCY_HARD,
			itemKind = kind,
			itemId = id,
		})
	end)
end

return Storefront
