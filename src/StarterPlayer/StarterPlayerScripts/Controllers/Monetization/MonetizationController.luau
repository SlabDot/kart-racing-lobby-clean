--@title: MonetizationController
--@author: wharkk
--@date: 04/22/26
--[[@description: Client wrapper around the Monetization remotes: typed prompt/gift entry points + ]]

local MarketplaceService = game:GetService("MarketplaceService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")

local Network = require(Shared:WaitForChild("Network"))
local Signal = require(Shared:WaitForChild("Signal"))
local Config = ReplicatedStorage:WaitForChild("Config")
local NoticeConfig = require(Config:WaitForChild("NoticeConfig"))
local PolicyConfig = require(Config:WaitForChild("PolicyConfig"))
local IconConfig = require(Config:WaitForChild("IconConfig"))
local SharedUI = script:FindFirstAncestor("Controllers"):WaitForChild("Shared")
local Notice = require(SharedUI:WaitForChild("Notice"))
local RewardNotice = require(SharedUI:WaitForChild("RewardNotice"))

local MonetizationController = {}
local storefront: any = nil
-- What the server published, before this account's subscriber discount. Kept so the discount is
-- always applied to the base numbers: re-applying it to an already-discounted payload compounds.
local rawStorefront: any = nil
-- Private: callers want onStorefront, which also covers the already-landed case.
local storefrontLanded = Signal.New()
-- A push that beat the initial fetch home is the newer answer; the fetch must not overwrite it.
local storefrontPushed = false

-- SUBSCRIBER DISCOUNT ---------------------------------------------------------
-- Roblox Plus takes a percentage off what the player is CHARGED (10% for the first two months, 20%
-- after). The storefront payload is the dashboard price scaled to their region and knows nothing
-- about it, so a subscriber was quoted a price the purchase prompt then undercut. The discount is
-- per-ACCOUNT: the server has no way to read it, and MarketplaceService answers for whoever asks --
-- which is why this is resolved here, on the buyer's own client.
--
-- One probe, not a lookup per product: the discount is a property of the subscription, not of the
-- item, so the ratio it yields applies to the whole catalogue and to gamepasses too. Rounded the same
-- way PriceLevels rounds its regional pass, so the two can't disagree by a Robux.
local DISCOUNT_INFO_TYPE = Enum.InfoType.Product
-- Absent on older engine builds; without it everyone simply stays at the undiscounted price, which is
-- exactly how the shop behaved before.
local discountSupported = typeof((MarketplaceService :: any).GetProductInfoAsync) == "function"
local discountRatio = 1
local discountProbed = false

local PROMPT_SETTLE = 0.9

local PENDING_TTL = 60

local promptPending = false
local promptClosedAt = -math.huge

local function promptOpened()
	promptPending = true
	task.delay(PENDING_TTL, function()
		promptPending = false
	end)
end

-- For a buy that asks its OWN service for the prompt (the streak buy-back) rather than one of the
-- entry points below: without it promptSettle reads 0 and the receipt's toast fires under the dialog.
function MonetizationController.expectPrompt()
	promptOpened()
end

-- Seconds a caller should wait before showing something the player needs to SEE. 0 when no prompt is
-- involved, which is every non-Robux path.
function MonetizationController.promptSettle(): number
	if promptPending then
		return PROMPT_SETTLE
	end
	return math.max(0, PROMPT_SETTLE - (os.clock() - promptClosedAt))
end

MonetizationController.OnPaymentFinished = Signal.New()
MonetizationController.OnPurchaseStatus = Signal.New()
MonetizationController.OnGiftSent = Signal.New()
MonetizationController.OnGiftFailed = Signal.New()
MonetizationController.OnGiftReceived = Signal.New()
MonetizationController.OnGiftValidationFailed = Signal.New()

local function discountPrice(price: any): any
	if typeof(price) ~= "number" or price <= 0 then
		return price
	end
	return math.max(1, math.round(price * discountRatio))
end

local function discountCards(rows: any): any
	if type(rows) ~= "table" then
		return rows
	end
	local out = table.create(#rows)
	for i, card in rows do
		local copy = table.clone(card)
		copy.robux = discountPrice(card.robux)
		out[i] = copy
	end
	return out
end

-- Returns the payload UNTOUCHED at full price, which is every non-subscriber: no copies, no cost.
local function discountPayload(payload: any): any
	if discountRatio >= 1 or type(payload) ~= "table" then
		return payload
	end
	local out = table.clone(payload)
	out.products = discountCards(payload.products)
	out.passes = discountCards(payload.passes)
	if type(payload.streak) == "table" then
		local streak = table.create(#payload.streak)
		for i, price in payload.streak do
			streak[i] = discountPrice(price)
		end
		out.streak = streak
	end
	if type(payload.catalog) == "table" then
		local catalog = {}
		for kind, byId in payload.catalog do
			local priced = {}
			for id, price in byId do
				priced[id] = discountPrice(price)
			end
			catalog[kind] = priced
		end
		out.catalog = catalog
	end
	return out
end

local function publishStorefront()
	if not rawStorefront then
		return
	end
	storefront = discountPayload(rawStorefront)
	storefrontLanded:Fire(storefront)
end

-- Off the caller's thread: this is a web call, and it must never sit in front of the storefront
-- landing -- panels open on the undiscounted payload and repaint when the ratio arrives, which is
-- what onStorefront already promises its listeners.
local function probeDiscount(probeId: any)
	if discountProbed or not discountSupported or typeof(probeId) ~= "number" then
		return
	end
	discountProbed = true
	task.spawn(function()
		local ok, info = pcall(function()
			return (MarketplaceService :: any):GetProductInfoAsync(probeId, DISCOUNT_INFO_TYPE)
		end)
		if not ok or type(info) ~= "table" then
			warn(`[Monetization] could not read the price discount: {info}`)
			return
		end
		local base = tonumber(info.UserBasePriceInRobux)
		local paid = tonumber(info.PriceInRobux)
		-- Only ever DOWNWARD, and only off a sane pair: a bad read must not invent a discount, and it
		-- must never quote more than the dashboard price either.
		if base and paid and base > 0 and paid > 0 and paid < base then
			discountRatio = paid / base
			publishStorefront()
		end
	end)
end

function MonetizationController:Init()
	-- All three close the same piece of screen, and which one fires depends on what was prompted.
	for _, signal in
		{
			MarketplaceService.PromptProductPurchaseFinished,
			MarketplaceService.PromptPurchaseFinished,
			MarketplaceService.PromptGamePassPurchaseFinished,
		}
	do
		signal:Connect(function()
			promptPending = false
			promptClosedAt = os.clock()
		end)
	end
	Network.onClient("ShopPaymentFinished", function(success)
		MonetizationController.OnPaymentFinished:Fire(success)
	end)
	Network.onClient("ProductPurchaseStatus", function(status)
		MonetizationController.OnPurchaseStatus:Fire(status)
	end)
	Network.onClient("GiftSent", function(data)
		MonetizationController.OnGiftSent:Fire(data.RecipientName, data.ItemName)
	end)
	Network.onClient("GiftFailed", function(data)
		MonetizationController.OnGiftFailed:Fire(data.RecipientName, data.ItemName, data.Reason)
	end)
	Network.onClient("GiftReceived", function(data)
		MonetizationController.OnGiftReceived:Fire(data.GifterName, data.ItemType, data.ItemName)
	end)
	Network.onClient("GiftValidationFailed", function(data)
		MonetizationController.OnGiftValidationFailed:Fire(data.ItemName, data.Reason)
	end)
	-- The server refused to open a Robux prompt because this account may not be offered paid random
	-- items. Answered here rather than at the call site: every buy path goes through PromptProduct, and
	-- a refusal that only some of them reported would leave the others looking broken.
	Network.onClient("PolicyRefused", function()
		promptPending = false
		Notice.fail(NoticeConfig.Text.PolicyBlocked, { icon = IconConfig.LOCK })
	end)
	-- What a RECEIPT just gave us. Every Volts buy answers on its own result remote and composes its own
	-- toast from what it asked for; this is the Robux half, which no client can see coming -- the grant
	-- happens inside ProcessReceipt with nothing going back to the button that prompted it.
	--
	-- Held for promptSettle, for the same reason the garage holds its unlock payoff: the grant lands
	-- while Roblox's own purchase dialog may still be covering the screen, and a toast fired under that
	-- has expired by the time the player can see it.
	Network.onClient("RewardGranted", function(payload)
		if type(payload) ~= "table" then
			return
		end
		task.delay(MonetizationController.promptSettle(), function()
			if type(payload.refund) == "table" then
				RewardNotice.duplicate(payload.refund.kind, payload.refund.id, payload.refund.volts or 0)
			end
			if type(payload.rewards) == "table" then
				if type(payload.by) == "string" then
					RewardNotice.gifted(payload.by, payload.rewards)
				else
					RewardNotice.granted(payload.rewards, { received = payload.earned == true })
				end
			end
		end)
	end)
	Network.onClient("StorefrontUpdated", function(updated)
		if type(updated) ~= "table" then
			return
		end
		rawStorefront = updated
		storefrontPushed = true
		publishStorefront()
		probeDiscount(updated.probe)
	end)
end

function MonetizationController:Start()
	-- Off the lifecycle thread: this is a round trip that also waits on the server's first catalog
	-- fetch, and no other controller's Start should sit behind a price lookup.
	task.spawn(function()
		local result: any = nil
		for attempt = 1, 3 do
			local ok, answer = Network.invoke("Storefront")
			if ok and type(answer) == "table" then
				result = answer
				break
			end
			warn(`[Monetization] storefront attempt {attempt} failed: {answer}`)
			task.wait(2)
		end
		if storefrontPushed then
			return
		end
		-- Settle on an EMPTY storefront rather than leaving it nil: nil means "not answered yet", and
		-- the shop sits on a loading state forever waiting for an answer that is never coming.
		rawStorefront = result or { catalog = {}, products = {}, passes = {} }
		publishStorefront()
		probeDiscount(rawStorefront.probe)
	end)
end

function MonetizationController.storefront(): any?
	return storefront
end

-- Runs now if the storefront already landed, and again on every republish -- a panel can open either
-- side of the fetch, and a price that moves under an open panel repaints it. `fn` must therefore be
-- a repaint, not a build.
function MonetizationController.onStorefront(fn: (any) -> ())
	storefrontLanded:Connect(fn)
	if storefront then
		fn(storefront)
	end
end

-- The Robux price of a catalogue item, or nil when it isn't on sale -- no product made for it yet,
-- or the storefront hasn't arrived. Either way the answer is "don't offer it".
function MonetizationController.robuxFor(kind: string, id: string): number?
	local byKind = storefront and storefront.catalog[kind]
	return if byKind then byKind[id] else nil
end

-- What the streak buy-back costs in Robux at `rung` (0-based, as the profile counts it), or nil when
-- that rung has no product on the dashboard yet -- the modal shows only its Volts half on one.
function MonetizationController.streakRobux(rung: number): number?
	local ladder = storefront and storefront.streak
	if type(ladder) ~= "table" or #ladder == 0 then
		return nil
	end
	local price = ladder[math.clamp(rung + 1, 1, #ladder)]
	return if type(price) == "number" and price > 0 then price else nil
end

function MonetizationController:PromptGamepass(gamepassName: string)
	promptOpened()
	Network:FireServer("RequestGamepass", gamepassName)
end

function MonetizationController:PromptProduct(productName: string)
	promptOpened()
	Network:FireServer("RequestProduct", productName)
end

-- Buy a catalogue item (a kart, an ability, a paint, a skin) for Robux. The server resolves which
-- product that is and refuses if it's already owned -- a developer product is consumable, so nothing
-- here can be trusted to only fire when it should.
function MonetizationController:PromptCatalog(kind: string, id: string)
	promptOpened()
	Network:FireServer("RequestCatalogPurchase", kind, id)
end

function MonetizationController:GiftGamepass(recipientUserId: number, gamepassName: string)
	Network:FireServer("GiftGamepass", recipientUserId, gamepassName)
end

function MonetizationController:GiftProduct(recipientUserId: number, productName: string)
	Network:FireServer("GiftProduct", recipientUserId, productName)
end

-- Gift a catalogue item. Takes the SAME (kind, id) PromptCatalog does — the server resolves which
-- product that is, refuses what the recipient already owns, and routes the receipt to them.
function MonetizationController:GiftCatalog(recipientUserId: number, kind: string, id: string)
	promptOpened()
	Network:FireServer("GiftCatalog", recipientUserId, kind, id)
end

return MonetizationController
