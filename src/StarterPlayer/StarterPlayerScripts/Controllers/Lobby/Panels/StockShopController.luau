--@title: StockShopController
--[[@description:
	Drives the authored StarterGui.ModalUI.StockShop: the rotating ability shelf. One authored Unit is
	the template; the server's shelf (StockShopService) says which abilities are on it, how many are
	LEFT and when it resets, and this fills the header countdown + one card per offer. Registered with
	MenuManager as "StockShop" in the "panel" group. Layout lives in Studio; this fills + wires it.

	Volts presses go to the server, which is the only thing that may spend a unit of stock. The Robux
	half is the ordinary catalogue prompt, so a shelf ability costs the same Robux as it does in the
	garage, and hides when no developer product for it exists.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local AbilityConfigs = require(Shared.Abilities)
local StockShopConfig = require(Config.StockShopConfig)
local PriceConfig = require(Config.PriceConfig)
local RarityConfig = require(Config.RarityConfig)
local ShopConfig = require(Config.ShopConfig)
local CatalogKinds = require(Config.CatalogKinds)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local GarageData = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("GarageData"))
local GiftPickerController = require(script.Parent.GiftPickerController)
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local UI = require(SharedUI:WaitForChild("UI"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local RarityText = require(SharedUI:WaitForChild("RarityText"))
local AbilityCard = require(SharedUI:WaitForChild("AbilityCard"))

local StockShopController = {}

local TOGGLE_KEY = Enum.KeyCode.U

local BUY_CUE = "Purchase"
local DENY_CUE = "Ability Denied"
local CARD_STAGGER = 0.05 -- seconds between card fade-ins
local URGENT_RESET = 5 * 60 -- the clock icon starts breathing inside this many seconds of the reset

-- Why the server refused, in words. A repaint alone made a refusal look like a success minus the
-- balance change.
local REFUSAL = {
	["sold-out"] = "Sold out — back in stock after the reset",
	["not-enough-volts"] = "Not enough Volts",
	["already-owned"] = "You already own that ability",
	["not-on-shelf"] = "The shelf just changed — take another look",
	["no-profile"] = "Still loading your data",
	["unavailable"] = "That ability isn't for sale",
}

local panel: Frame?
local scroll: ScrollingFrame?
local template: Frame?
local timerLabel: TextLabel?

local shelf: any = nil
local builtCycle: number? = nil
local cards: { [number]: Frame } = {} -- slot -> the authored Unit clone
local ownedSeen: { [number]: boolean } = {} -- slot -> owned last paint, so only the FLIP celebrates
local shines: { [number]: { rarity: string?, stop: () -> () } } = {}
local stopClockPulse: (() -> ())? = nil
local clockIcon: GuiObject? = nil
local headerStars: { GuiObject } = {}

-- The label and its drop shadow are one nested pair (Title[Shadow] > Title[Text]), so both take the
-- same string rather than the caller addressing each.
local function setText(node: Instance?, value: string)
	if not node then
		return
	end
	if node:IsA("TextLabel") then
		(node :: TextLabel).Text = value
	end
	for _, child in node:GetDescendants() do
		if child:IsA("TextLabel") then
			child.Text = value
		end
	end
end

-- Two-state authored art: both looks ship as same-shaped gradients named for the state they belong to
-- (the unit's MidStroke carries ON and OFF), so switching is enabling one and disabling the other.
-- Nothing here writes a colour -- both looks stay entirely in the design.
local function applyVariant(root: Instance, wanted: string, other: string)
	for _, d in root:GetDescendants() do
		if d:IsA("UIGradient") then
			if d.Name == wanted then
				d.Enabled = true
			elseif d.Name == other then
				d.Enabled = false
			end
		end
	end
end

local function countdownText(secondsLeft: number): string
	if secondsLeft <= 0 then
		return "Resetting…"
	end
	local hours = math.floor(secondsLeft / 3600)
	local minutes = math.floor((secondsLeft % 3600) / 60)
	if hours > 0 then
		return `Resets in {hours}h {minutes}m`
	end
	if minutes > 0 then
		return `Resets in {minutes}m`
	end
	return `Resets in {secondsLeft}s`
end

local function paintTimer()
	if not (timerLabel and shelf) then
		return
	end
	local left = math.max(0, (shelf.resetsAt or 0) - os.time())
	setText(timerLabel, countdownText(left))
	-- The authored clock icon breathes only once the reset is near: an always-on pulse reads as decoration
	-- and stops meaning anything, which is the whole point of putting it next to the countdown.
	if clockIcon then
		local urgent = left > 0 and left <= URGENT_RESET
		if urgent and not stopClockPulse then
			stopClockPulse = UIAnim.pulse(clockIcon, 1.12, 0.9)
		elseif not urgent and stopClockPulse then
			stopClockPulse()
			stopClockPulse = nil
		end
	end
end

local function robuxFor(abilityId: string): number?
	local live = Monetization.robuxFor("Abilities", abilityId)
	-- STUDIO ONLY. The storefront lists an item exactly when a developer product carrying its name
	-- exists, and this place has none yet -- so the Robux half could never be seen while the panel is
	-- being built. The prompt still goes through the server, which refuses without a real product.
	-- LIVE IS UNCHANGED: a price with no product stays hidden. Delete once the products exist.
	if not live and RunService:IsStudio() then
		return PriceConfig.robux("Abilities", abilityId, StockShopConfig.voltsOf(abilityId))
	end
	return live
end

local function paintCard(offer: any)
	local card = cards[offer.slot]
	if not card then
		return
	end
	local body = card:FindFirstChild("Body")
	if not body then
		return
	end
	local ability = AbilityConfigs.get(offer.abilityId)
	local owned = GarageData.owns("Abilities", offer.abilityId)
	local inStock = (offer.left or 0) > 0

	setText(body:FindFirstChild("Title[Shadow]"), if ability then ability.Name else offer.abilityId)
	setText(body:FindFirstChild("Desc[Shadow]"), if ability then ability.Description else "")

	-- The base ability's own art, deliberately not AbilityIcon's skin-aware answer: this card sells the
	-- ability, so showing a skin the player happens to have equipped would advertise the wrong thing.
	local iconHolder = body:FindFirstChild("IconHolder") or body:FindFirstChild("ViewportHolder")
	local icon = iconHolder and iconHolder:FindFirstChild("Icon")
	if icon and icon:IsA("ImageLabel") then
		local image = ability and ability.Image
		icon.Image = image or ""
		icon.Visible = image ~= nil and image ~= ""
	end

	local rarityColor = RarityConfig.color(offer.rarity)
	local glow = card:FindFirstChild("Glow")
	if glow and glow:IsA("ImageLabel") then
		glow.ImageColor3 = rarityColor
	end
	-- The card's outer rim takes the tier too, so rarity reads from the card's edge and not only from
	-- the glow behind it -- the authored stroke was drawn for this and was never being coloured.
	local outer = body:FindFirstChild("OuterStroke")
	if outer and outer:IsA("UIStroke") then
		outer.Color = rarityColor
	end
	-- The card body carries the tier itself. It used to be one baked-blue image for every ability, and no
	-- tint could fix that: a UIGradient MULTIPLIES the art, so blue under a gold ramp comes out green.
	-- The body is a gradient now (the in-race ability card is built the same way) and takes the sheet's
	-- deep ramp -- near-black at both ends, tier through the middle -- which is the one drawn to sit
	-- UNDER content, as this card's title/description/buttons do.
	local art = RarityConfig.cardArt(offer.rarity)
	local bodyGradient = body:FindFirstChildOfClass("UIGradient")
	if bodyGradient then
		bodyGradient.Color = art.body
		bodyGradient.Rotation = art.bodyRotation
	end
	-- Lit the same way the in-race ability bar is (AbilityCard.dress): the tier ramp slides along its own
	-- angle, staggered per card. Restarted only when the tier changes -- a repaint for a coin change
	-- would otherwise reset every card's shimmer to the top of its cycle.
	local shine = shines[offer.slot]
	if bodyGradient and (shine == nil or shine.rarity ~= offer.rarity) then
		if shine then
			shine.stop()
		end
		shines[offer.slot] = {
			rarity = offer.rarity,
			stop = UIAnim.shine({ bodyGradient }, { phase = AbilityCard.phaseFor(card.LayoutOrder) }),
		}
	end
	-- Names the tier in the garage's own treatment (RarityText paints the sheet's rim ramp over white),
	-- so a card here and a card in the garage read as the same design rather than two takes on rarity.
	local rarityLabel = body:FindFirstChild("Rarity")
	if rarityLabel and rarityLabel:IsA("TextLabel") then
		rarityLabel.Text = string.upper(tostring(offer.rarity or ""))
		RarityText.paint(rarityLabel, offer.rarity)
	end

	local badge = body:FindFirstChild("Stock[Shadow]")
	if badge then
		local text = if not inStock
			then "SOLD OUT!"
			elseif StockShopConfig.ShowCounts then `{offer.left} LEFT`
			else "IN STOCK!"
		setText(badge, text)
	end
	-- The unit's rim states the same answer the badge does, so the two can never contradict each other.
	applyVariant(body, if inStock then "ON" else "OFF", if inStock then "OFF" else "ON")

	local ownedFrame = body:FindFirstChild("OwnedFrame")
	if ownedFrame and ownedFrame:IsA("GuiObject") then
		ownedFrame.Visible = owned
		-- Celebrate the flip, not the state: a repaint for someone else's purchase must not re-punch
		-- every card the player already owns.
		if owned and ownedSeen[offer.slot] == false then
			local check = ownedFrame:FindFirstChild("CheckMark")
			if check and check:IsA("GuiObject") then
				UIAnim.punch(check, 1.5)
			end
			UIAnim.flash(card, rarityColor)
		end
	end
	ownedSeen[offer.slot] = owned

	local buttons = body:FindFirstChild("ButtonsHolder")
	if not buttons then
		return
	end
	-- Owned is the end of the card's story: the green overlay covers it, and a buy button under that
	-- reads as something still on offer.
	buttons.Visible = not owned

	local volts = buttons:FindFirstChild("BuyButton")
	if volts and volts:IsA("GuiObject") then
		volts.Visible = offer.volts > 0 and inStock
		setText(volts:FindFirstChild("Price[Shadow]"), `⚡ {offer.volts}`)
	end
	local price = if inStock then robuxFor(offer.abilityId) else nil
	local robux = buttons:FindFirstChild("Buy2Button")
	if robux and robux:IsA("GuiObject") then
		robux.Visible = price ~= nil
		if price then
			setText(robux:FindFirstChild("Price[Shadow]"), `R$ {price}`)
		end
	end
	-- A gift is a Robux purchase of the "Gift: <product>" twin, so it lives and dies with the Robux
	-- half: no product to buy, nothing to gift.
	local gift = buttons:FindFirstChild("GiftButton")
	if gift and gift:IsA("GuiObject") then
		gift.Visible = price ~= nil
	end
end

-- Shelf order is the server's rotation slot, which is arbitrary to look at. Sort the SHELF instead:
-- rarest first, and within a tier the dearest first, so the headline item is always the top card.
-- Slot stays the identity (paintCard and the buy request are keyed by it); only LayoutOrder moves.
local function displayOrder(offers: { any }): { any }
	local sorted = table.clone(offers)
	table.sort(sorted, function(a, b)
		local rankA, rankB = RarityConfig.rank(a.rarity), RarityConfig.rank(b.rarity)
		if rankA ~= rankB then
			return rankA > rankB
		end
		if (a.volts or 0) ~= (b.volts or 0) then
			return (a.volts or 0) > (b.volts or 0)
		end
		return tostring(a.abilityId) < tostring(b.abilityId) -- stable: never reshuffle on a repaint
	end)
	return sorted
end

local function clearCards()
	if not scroll then
		return
	end
	for _, shine in shines do
		shine.stop() -- a playing tween holds its gradient, and its card, alive
	end
	table.clear(shines)
	for _, child in scroll:GetChildren() do
		if child:IsA("GuiObject") and child.Name == "Unit" then
			child:Destroy()
		end
	end
	table.clear(cards)
	table.clear(ownedSeen)
end

local function build()
	if not (scroll and template and shelf) then
		return
	end
	clearCards()
	for rank, offer in displayOrder(shelf.offers) do
		local card = (template :: Frame):Clone()
		card.Name = "Unit"
		card.Visible = true
		card.LayoutOrder = rank
		local body = card:FindFirstChild("Body")
		local buttons = body and body:FindFirstChild("ButtonsHolder")
		local volts = buttons and buttons:FindFirstChild("BuyButton")
		local robux = buttons and buttons:FindFirstChild("Buy2Button")
		local gift = buttons and buttons:FindFirstChild("GiftButton")
		if gift and gift:IsA("GuiButton") then
			UIAnim.bindButton(gift)
			gift.Activated:Connect(function()
				local ability = AbilityConfigs.get(offer.abilityId)
				UiSound.play(UiSound.TICK, 0.3, 1.35)
				GiftPickerController.Choose(`Gift {if ability then ability.Name else offer.abilityId}`, function(target)
					Telemetry.step("Purchase", "ItemViewed", { itemId = offer.abilityId })
					Monetization:GiftProduct(target.UserId, ShopConfig.giftName(CatalogKinds.productName("Abilities", offer.abilityId)))
				end)
			end)
		end
		if volts and volts:IsA("GuiButton") then
			UIAnim.bindButton(volts)
			volts.Activated:Connect(function()
				Telemetry.step("Purchase", "ItemViewed", { itemId = offer.abilityId })
				if GarageData.coins() < offer.volts then
					UiSound.play(DENY_CUE, 0.35, 0.9)
					return Notice.flash(REFUSAL["not-enough-volts"])
				end
				UiSound.play(UiSound.TICK, 0.3, 1.35)
				Network:FireServer("StockBuyRequest", offer.slot)
			end)
		end
		if robux and robux:IsA("GuiButton") then
			UIAnim.bindButton(robux)
			robux.Activated:Connect(function()
				Telemetry.step("Purchase", "ItemViewed", { itemId = offer.abilityId })
				UiSound.play(UiSound.TICK, 0.3, 1.35)
				Monetization:PromptCatalog("Abilities", offer.abilityId)
			end)
		end
		card.Parent = scroll
		cards[offer.slot] = card
	end
	builtCycle = shelf.cycle
end

-- Cards FADE in, staggered, and are never scaled: they are UIListLayout children, so a scaling card
-- shoves the ones under it and the shelf squirms while it opens (the same reason TasksPanel fades its
-- rows). Fading the card means fading its subtree, so this runs after the panel is populated.
local function staggerCards()
	local ordered: { Frame } = {}
	for _, card in cards do
		table.insert(ordered, card)
	end
	table.sort(ordered, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	for i, card in ordered do
		UIAnim.fadeTree(card, 1, 0)
		task.delay(CARD_STAGGER * (i - 1), function()
			if card.Parent then
				UIAnim.fadeTree(card, 0, 0.16)
			end
		end)
	end
end

-- A shelf reset changes WHICH abilities are on the cards, so the cards are rebuilt; a sale only changes
-- the numbers on them, and re-cloning five units for one purchase would throw away the scroll position.
local function render()
	if not (panel and shelf) then
		return
	end
	if builtCycle ~= shelf.cycle then
		build()
	end
	for _, offer in shelf.offers do
		paintCard(offer)
	end
	paintTimer()
end

local repaintQueued = false
local function repaint()
	if repaintQueued or not StockShopController.IsOpen() then
		return
	end
	repaintQueued = true
	task.defer(function()
		repaintQueued = false
		if StockShopController.IsOpen() then
			render()
		end
	end)
end

function StockShopController.IsOpen(): boolean
	return panel ~= nil and (panel :: Frame).Visible
end

function StockShopController:Init()
	local found = UI.wait("StockShop", 10)
	if not (found and found:IsA("Frame")) then
		warn("[StockShop] ModalUI.StockShop missing; the stock shop is disabled")
		return
	end
	panel = found :: Frame
	panel.Visible = false

	local content = panel:FindFirstChild("ContentHolder")
	local list = content and content:FindFirstChild("ScrollingFrame")
	local unit = list and list:FindFirstChild("Unit")
	if not (list and list:IsA("ScrollingFrame") and unit and unit:IsA("Frame")) then
		warn("[StockShop] layout incomplete (ContentHolder.ScrollingFrame.Unit); the stock shop is disabled")
		panel = nil
		return
	end
	scroll = list :: ScrollingFrame
	template = (unit :: Frame):Clone()
	clearCards()

	local header = panel:FindFirstChild("Header")
	local headerBody = header and header:FindFirstChild("Body")
	local timerHolder = headerBody and headerBody:FindFirstChild("TimerHolder")
	local timer = timerHolder and timerHolder:FindFirstChild("Timer[Shadow]")
	timerLabel = if timer and timer:IsA("TextLabel") then timer else nil
	local clockHolder = timerHolder and timerHolder:FindFirstChild("IconHolder")
	local clock = clockHolder and clockHolder:FindFirstChild("Icon")
	clockIcon = if clock and clock:IsA("GuiObject") then clock :: GuiObject else nil

	-- The header's two authored stars, punched on open so the panel arrives with a flourish instead of
	-- carrying two static decals.
	for _, name in { "Star1", "Star2" } do
		local holder = headerBody and headerBody:FindFirstChild(name .. "Holder")
		local star = holder and holder:FindFirstChild(name)
		if star and star:IsA("GuiObject") then
			table.insert(headerStars, star :: GuiObject)
		end
	end

	local exitHolder = headerBody and headerBody:FindFirstChild("ExitButtonHolder")
	local exit = exitHolder and exitHolder:FindFirstChild("ExitButton")
	if exit and exit:IsA("GuiButton") then
		-- The authored Glow behind the X is the button's whole reaction, so it rests well below its
		-- drawn transparency and flares on hover/press.
		local glow = exitHolder and exitHolder:FindFirstChild("Glow")
		UIAnim.bindButton(exit, {
			lights = if glow and glow:IsA("GuiObject") then { glow :: GuiObject } else nil,
			lightDim = 0.55,
		})
		exit.Activated:Connect(function()
			MenuManager.close("StockShop")
		end)
		-- The holder is itself an ImageButton, so the padding around the X swallowed presses that
		-- visibly landed on the button.
		if exitHolder and exitHolder:IsA("GuiButton") then
			(exitHolder :: GuiButton).Activated:Connect(function()
				MenuManager.close("StockShop")
			end)
		end
	else
		warn("[StockShop] Header.Body.ExitButtonHolder.ExitButton missing; the panel closes from outside only")
	end

	MenuManager.register("StockShop", {
		key = TOGGLE_KEY,
		group = "panel",
		label = "Stock Shop",
		modal = true,
		freeze = false, -- a lobby overlay: keep walking while you browse
		setOpen = function(on)
			if on then
				Telemetry.step("Purchase", "ShopOpened")
				-- Before riseIn: it snapshots the tree to fade it in, so cards created afterwards miss the
				-- fade and snap in at full opacity over a fading panel.
				render()
				UIAnim.riseIn(panel)
				staggerCards()
				for i, star in headerStars do
					task.delay(0.06 * i, function()
						if star.Parent then
							UIAnim.punch(star, 1.35)
						end
					end)
				end
				UiSound.play(UiSound.OPEN, 0.5)
			else
				UIAnim.sinkOut(panel)
				UiSound.play(UiSound.CLOSE, 0.5)
				if stopClockPulse then
					stopClockPulse()
					stopClockPulse = nil
				end
			end
		end,
	})
end

function StockShopController:Start()
	if not panel then
		return
	end

	Network.OnClientEvent("StockShelfUpdate"):Connect(function(payload)
		if type(payload) == "table" then
			shelf = payload
			repaint()
		end
	end)

	Network.OnClientEvent("StockBuyResult"):Connect(function(ok, abilityId, reason)
		if ok then
			local ability = AbilityConfigs.get(abilityId)
			Notice.flash(`Bought {if ability then ability.Name else abilityId}!`)
			-- The card's own punch + flash rides on the OwnedFrame flip in paintCard, which the repaint
			-- below triggers once the profile lands.
			UiSound.play(BUY_CUE, 0.55)
		else
			Notice.flash(REFUSAL[reason] or `Purchase failed ({tostring(reason)})`)
			UiSound.play(DENY_CUE, 0.35, 0.9)
			warn(`[StockShop] {tostring(abilityId)} refused: {tostring(reason)}`)
		end
		repaint()
	end)

	-- Off the lifecycle thread: the shelf is a round trip, and no controller's Start should sit behind
	-- one. A press before it lands finds an empty panel, which the update fills.
	task.spawn(function()
		local ok, payload = pcall(function()
			return Network:InvokeServer("StockShelf")
		end)
		if ok and type(payload) == "table" then
			shelf = payload
			repaint()
		else
			warn(`[StockShop] could not fetch the shelf: {payload}`)
		end
	end)

	Monetization.onStorefront(repaint)
	Monetization.OnPaymentFinished:Connect(repaint)

	DataController:OnReady(function()
		repaint()
		DataController:OnChange("Coins", repaint)
		DataController:OnChange("OwnedAbilities", repaint)
	end)

	-- The header counts down to the shelf reset; only while the panel is up, so a closed shop costs
	-- nothing per second.
	task.spawn(function()
		while true do
			task.wait(1)
			if StockShopController.IsOpen() then
				paintTimer()
			end
		end
	end)
end

return StockShopController
