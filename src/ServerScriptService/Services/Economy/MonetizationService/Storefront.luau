--!strict

--@title: Storefront
--[[@description:
	What the client is allowed to see (the Storefront RemoteFunction) and how it asks to buy a
	catalogue item (RequestCatalogPurchase). Only what MarketplaceService actually returned is
	listed, so a row whose product hasn't been made yet is invisible rather than a button that
	prompts nothing. Built once per server. Wired up by MonetizationService; do not require directly.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local Signal = require(Shared.Signal)
local ShopConfig = require(Config.ShopConfig)
local CatalogKinds = require(Config.CatalogKinds)
local AnalyticsConfig = require(Config.AnalyticsConfig)
local Catalog = require(script.Parent.Catalog)
-- Services load after this module, so AdminAuth is reached lazily at call time (same as Catalog does).
local Import = require(script:FindFirstAncestor("Services").Import)

local Storefront = {}

-- Per second. Opening a tab is one request; a prompt is a deliberate press.
local PROMPT_RATE = 2

local products: any
local gamepasses: any
local payload: any = nil
local building = false
local built = Signal.New()

local function cardOf(row: any, robux: number): any
	return {
		title = row.title,
		icon = row.icon,
		tag = row.tag,
		rarity = row.rarity,
		robux = robux,
	}
end

local function buildPayload(): any
	local out = {
		catalog = {} :: { [string]: { [string]: number } },
		products = {} :: { any },
		passes = {} :: { any },
	}
	for _, kind in Catalog.ORDER do
		out.catalog[kind] = {}
	end

	-- A catalogue item is on sale exactly when a product carrying its name exists. The price shown is
	-- the dashboard's, not PriceConfig's: the two should agree, but the one the player is charged wins.
	for _, entry in Catalog.entries() do
		local price = products.GetPriceByName(entry.product)
		if price then
			out.catalog[entry.kind][entry.id] = price
		end
	end

	for _, row in ShopConfig.Products do
		local price = if row.hidden then nil else products.GetPriceByName(row.product)
		if price then
			local card = cardOf(row, price)
			card.product = row.product
			table.insert(out.products, card)
		end
	end

	for _, row in ShopConfig.Gamepasses do
		if gamepasses.GetIdByName(row.name) then
			local card = cardOf(row, gamepasses.GetPriceById(row.id))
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
			payload = { catalog = {}, products = {}, passes = {} }
		end
		built:Fire()
	end
	if not payload then
		built:Wait()
	end
	return payload
end

function Storefront.Init(productsModule: any, gamepassesModule: any)
	products = productsModule
	gamepasses = gamepassesModule
	payload = nil
	Network.getRemoteEvent("RequestCatalogPurchase")
	Network.getRemoteFunction("Storefront")
end

function Storefront.Start(analytics: any)
	local promptLimit = RateLimit.New(PROMPT_RATE)

	Network.getRemoteFunction("Storefront").OnServerInvoke = function()
		return getPayload()
	end
	-- Every client asks for this the moment it boots; building it now means the first join is served
	-- from cache instead of paying for the gamepass price lookups itself.
	task.spawn(getPayload)

	Network.OnServerEvent("RequestCatalogPurchase"):Connect(function(player, kind, id)
		if type(kind) ~= "string" or type(id) ~= "string" then
			return
		end
		if not promptLimit:CheckRate(player) then
			return
		end
		local allowed, reason = Catalog.canBuy(player, kind, id)
		if not allowed then
			Network:FireClient("ShopPaymentFinished", player, false)
			warn(`[Storefront] {player.Name} cannot buy {kind}/{id}: {reason}`)
			return
		end
		local ok, err = products.Prompt(player, CatalogKinds.productName(kind, id))
		if not ok then
			-- No developer product exists for this item yet, so there is nothing to charge. In STUDIO,
			-- for an ADMIN, grant it anyway so the Robux path can be exercised end to end before the
			-- dashboard products are made. Both gates are load-bearing: RunService:IsStudio() is false
			-- on every live server, so this can never hand out free items in production, and the admin
			-- check keeps it off a teammate testing in the same Studio session. Delete once the products
			-- exist -- at that point Prompt succeeds and this branch stops being reachable anyway.
			if RunService:IsStudio() and Import("AdminAuth").isAdmin(player) then
				local verbs = Catalog.Kinds[kind]
				local granted = verbs ~= nil and verbs.grant(player, id, AnalyticsConfig.RewardSource.Admin) == true
				Network:FireClient("ShopPaymentFinished", player, granted)
				warn(`[Storefront] STUDIO TEST GRANT {kind}/{id} for {player.Name} (no product: {err})`)
				return
			end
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
