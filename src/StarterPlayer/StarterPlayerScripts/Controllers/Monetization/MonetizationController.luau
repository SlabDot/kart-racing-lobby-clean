--@title: MonetizationController
--@author: wharkk
--@date: 04/22/26
--[[@description: Client wrapper around the Monetization remotes: typed prompt/gift entry points +
	signals, so UI never touches RemoteEvents directly. Also holds the storefront -- the server's
	answer to what is actually on sale. `robuxFor` returning nil is what tells a Robux button to stay
	hidden.

	The storefront is not a one-shot: the server republishes it when a dashboard price moves, and
	`onStorefront` runs again each time, so every panel that painted off it repaints itself. ]]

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
-- Private: callers want onStorefront, which also covers the already-landed case.
local storefrontLanded = Signal.New()
-- A push that beat the initial fetch home is the newer answer; the fetch must not overwrite it.
local storefrontPushed = false

-- HOW LONG THE ROBUX PROMPT IS IN THE WAY. It is Roblox's own full-screen UI and the SERVER opens it,
-- so there is no "opened" event to listen for: `pending` is set where we ask for one, and cleared when
-- the engine reports the prompt closed. The grant replicates on the server's receipt, which can land
-- while that prompt is still on screen — so anything that plays a payoff must ask how long to hold
-- rather than firing the moment ownership changes.
local PROMPT_SETTLE = 0.9
-- A prompt that never opens (no product behind the id, a refused request) would otherwise hold every
-- later payoff for the rest of the session.
local PENDING_TTL = 60

local promptPending = false
local promptClosedAt = -math.huge

local function promptOpened()
	promptPending = true
	task.delay(PENDING_TTL, function()
		promptPending = false
	end)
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
	Network.OnClientEvent("ShopPaymentFinished"):Connect(function(success)
		MonetizationController.OnPaymentFinished:Fire(success)
	end)
	Network.OnClientEvent("ProductPurchaseStatus"):Connect(function(status)
		MonetizationController.OnPurchaseStatus:Fire(status)
	end)
	Network.OnClientEvent("GiftSent"):Connect(function(data)
		MonetizationController.OnGiftSent:Fire(data.RecipientName, data.ItemName)
	end)
	Network.OnClientEvent("GiftFailed"):Connect(function(data)
		MonetizationController.OnGiftFailed:Fire(data.RecipientName, data.ItemName, data.Reason)
	end)
	Network.OnClientEvent("GiftReceived"):Connect(function(data)
		MonetizationController.OnGiftReceived:Fire(data.GifterName, data.ItemType, data.ItemName)
	end)
	Network.OnClientEvent("GiftValidationFailed"):Connect(function(data)
		MonetizationController.OnGiftValidationFailed:Fire(data.ItemName, data.Reason)
	end)
	-- The server refused to open a Robux prompt because this account may not be offered paid random
	-- items. Answered here rather than at the call site: every buy path goes through PromptProduct, and
	-- a refusal that only some of them reported would leave the others looking broken.
	Network.OnClientEvent("PolicyRefused"):Connect(function()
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
	Network.OnClientEvent("RewardGranted"):Connect(function(payload)
		if type(payload) ~= "table" then
			return
		end
		task.delay(MonetizationController.promptSettle(), function()
			if type(payload.refund) == "table" then
				RewardNotice.duplicate(payload.refund.kind, payload.refund.id, payload.refund.volts or 0)
			end
			if type(payload.rewards) == "table" then
				RewardNotice.granted(payload.rewards)
			end
		end)
	end)
	Network.OnClientEvent("StorefrontUpdated"):Connect(function(updated)
		if type(updated) ~= "table" then
			return
		end
		storefront = updated
		storefrontPushed = true
		storefrontLanded:Fire(storefront)
	end)
end

function MonetizationController:Start()
	-- Off the lifecycle thread: this is a round trip that also waits on the server's first catalog
	-- fetch, and no other controller's Start should sit behind a price lookup.
	task.spawn(function()
		local result: any = nil
		for attempt = 1, 3 do
			local ok, answer = pcall(function()
				return Network:InvokeServer("Storefront")
			end)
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
		storefront = result or { catalog = {}, products = {}, passes = {} }
		storefrontLanded:Fire(storefront)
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
