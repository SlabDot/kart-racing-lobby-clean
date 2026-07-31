--@title: StockShopController
--[[@description:
	Drives the authored StarterGui.ModalUI.StockShop: the ability wall. One authored Unit is the
	template, and there is a card for EVERY purchasable ability. Registered with MenuManager as
	"StockShop" in the "panel" group. Layout lives in Studio; this fills + wires it.

	The rotating shelf (StockShopService) no longer decides what is LISTED, only what VOLTS can buy
	today: those cards read IN STOCK! and everything else reads NOT IN STOCK! and sells for Robux
	alone. That split is also what the server can honour -- a Volts buy is keyed by shelf slot, which
	an off-shelf ability doesn't have, while a Robux product is never rotated.

	The wall is ordered by RARITY alone, shelved or not: the badge and the live BUY button say which
	cards today's shelf is offering, and sorting on that as well tore the tiers apart.

	Nothing runs out -- the shelf is scarce in TIME, so a card is buyable for the whole cycle and the
	countdown is the only pressure.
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
local StockText = require(Config.StockText)
local ShopConfig = require(Config.ShopConfig)
local CatalogKinds = require(Config.CatalogKinds)
local IconConfig = require(Config.IconConfig)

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
local StateArt = require(SharedUI:WaitForChild("StateArt"))
local AbilityCard = require(SharedUI:WaitForChild("AbilityCard"))
local AbilityIcon = require(SharedUI:WaitForChild("AbilityIcon"))
local IconBadge = require(SharedUI:WaitForChild("IconBadge"))

local StockShopController = {}

local TOGGLE_KEY = Enum.KeyCode.U

local BUY_CUE = "Purchase"
local DENY_CUE = "Ability Denied"
local CARD_STAGGER = 0.05 -- seconds between card fade-ins
-- Flat, not the sheet's raked rim angle: the card's tier line is one short word in a tight slot, and
-- the ramp read as a diagonal wash across it rather than as the tier. Colours are still the sheet's.
local RARITY_ROTATION = 0
local URGENT_RESET = 5 * 60 -- the clock icon starts breathing inside this many seconds of the reset

-- Why the server refused, in words. A repaint alone made a refusal look like a success minus the
-- balance change.
local REFUSAL = {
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
-- Keyed by ability, not by shelf slot: most cards on the wall have no slot at all now, and the ones
-- that do get a different one every rotation.
local entries: { any } = {}
local cards: { [string]: Frame } = {} -- abilityId -> the authored Unit clone
local ownedSeen: { [string]: boolean } = {} -- abilityId -> owned last paint, so only the FLIP celebrates
local shines: { [string]: { rarity: string?, stop: () -> () } } = {}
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

-- The real Volts mark rather than the ⚡ glyph, so the price on a card and the balance in the lobby
-- pill are the same piece of art. The price slot is a shadow TWIN (Price[Shadow] > Price[Text])
-- carrying one string: both halves take the number, and the mark goes on the OUTER one, whose
-- padding the inner inherits (see IconBadge.prefix).
local function setVolts(holder: Instance?, amount: number)
	if not holder then
		return
	end
	local text = tostring(amount)
	setText(holder, text) -- both halves of the twin carry the string
	IconBadge.prefix(holder :: TextLabel, IconConfig.VOLTS, IconConfig.VOLTS_GLYPH, text)
end

-- DEAD BUY BUTTON. An off-shelf card keeps its Volts button rather than dropping it: the price is
-- still worth reading, and a button that vanishes says less than one you can see you can't press.
--
-- GREY, never faded. Transparency would let the card art show through and read as a rendering fault;
-- a solid grey button reads as a button that is off. So the disabled look is the authored gradient
-- with the colour taken out of it -- every stop flattened to its own luminance and darkened a notch,
-- which keeps the ramp's SHAPE (the design's highlight and trough stay where the designer put them)
-- and only drains the hue. Unlike the garage's Buy widget this one ships no NoStock half to switch
-- to, so the look is derived rather than authored; captured once per gradient so re-enabling puts
-- the design back exactly.
local DEAD_VALUE = 0.72 -- how far the flattened grey is darkened, so "off" reads as off and not just dull

local authoredRamp: { [UIGradient]: ColorSequence } = setmetatable({}, { __mode = "k" }) :: any

local function drained(seq: ColorSequence): ColorSequence
	local keys: { ColorSequenceKeypoint } = {}
	for _, k in seq.Keypoints do
		local c = k.Value
		local lum = (0.299 * c.R + 0.587 * c.G + 0.114 * c.B) * DEAD_VALUE
		table.insert(keys, ColorSequenceKeypoint.new(k.Time, Color3.new(lum, lum, lum)))
	end
	return ColorSequence.new(keys)
end

-- `live` false = visible, grey and inert. Active is what actually blocks the press (a GuiButton with
-- Active false never fires Activated), and the hover binding is simply never attached to a dead
-- button -- UIAnim.bindButton forces Active back on, so binding it and then disabling it would undo
-- this on the next hover.
local function setBuyLive(button: GuiButton, live: boolean)
	button.Active = live
	button.AutoButtonColor = live
	for _, d in button:GetDescendants() do
		if d:IsA("UIGradient") then
			local base = authoredRamp[d]
			if not base then
				base = d.Color
				authoredRamp[d] = base
			end
			d.Color = if live then base else drained(base)
		elseif d:IsA("ImageLabel") and d.Name == "IconMark" then
			-- The Volts bolt is our own overlay, not authored art, and a gradient can't reach an image:
			-- left alone it stays full-colour on a grey button, which is the one thing that still looks
			-- lit up. ImageColor3 multiplies, so grey here IS the drained bolt.
			d.ImageColor3 = if live then Color3.new(1, 1, 1) else Color3.new(DEAD_VALUE, DEAD_VALUE, DEAD_VALUE)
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
	local card = cards[offer.abilityId]
	if not card then
		return
	end
	local body = card:FindFirstChild("Body")
	if not body then
		return
	end
	local ability = AbilityConfigs.get(offer.abilityId)
	local owned = GarageData.owns("Abilities", offer.abilityId)
	-- The tier the card LOOKS like, resolved exactly the way the garage resolves it
	-- (AbilitySkins.rarityFor -> AbilitySkinConfig.rarityOf): an equipped skin outranks the ability's
	-- own band, so the same ability can't read Epic here and Mythic two steps away in the garage.
	-- `offer.rarity` stays the economy answer -- it is what the shelf drew and what the wall sorts on.
	local tier = AbilityIcon.rarity(offer.abilityId) or offer.rarity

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

	local rarityColor = RarityConfig.color(tier)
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
	local art = RarityConfig.cardArt(tier)
	local bodyGradient = body:FindFirstChildOfClass("UIGradient")
	if bodyGradient then
		bodyGradient.Color = art.body
		bodyGradient.Rotation = art.bodyRotation
	end
	-- Lit the same way the in-race ability bar is (AbilityCard.dress): the tier ramp slides along its own
	-- angle, staggered per card. Restarted only when the tier changes -- a repaint for a coin change
	-- would otherwise reset every card's shimmer to the top of its cycle.
	local shine = shines[offer.abilityId]
	if bodyGradient and (shine == nil or shine.rarity ~= tier) then
		if shine then
			shine.stop()
		end
		shines[offer.abilityId] = {
			rarity = tier,
			stop = UIAnim.shine({ bodyGradient }, { phase = AbilityCard.phaseFor(card.LayoutOrder) }),
		}
	end
	-- Names the tier in the garage's own treatment (RarityText paints the sheet's rim ramp over white),
	-- so a card here and a card in the garage read as the same design rather than two takes on rarity.
	local rarityLabel = body:FindFirstChild("Rarity")
	if rarityLabel and rarityLabel:IsA("TextLabel") then
		rarityLabel.Text = string.upper(tostring(tier or ""))
		RarityText.paint(rarityLabel, tier, RARITY_ROTATION)
	end

	-- Owned is the OwnedFrame's line to say -- the authored overlay ships its own "Owned" title and
	-- checkmark -- so the badge stands down rather than printing the word a second time next to it.
	-- Otherwise it answers the one question the wall now has to: is this on today's shelf?
	local badge = body:FindFirstChild("Stock[Shadow]")
	if badge and badge:IsA("GuiObject") then
		badge.Visible = not owned
	end
	if not owned and badge then
		setText(badge, if offer.shelved then StockText.IN_STOCK else StockText.NO_STOCK)
		-- The badge's own two-state pair, cloned from the garage's "No stock!" readout so the same answer
		-- is the same red in both places. Switched, never written: the colours live in the design.
		StateArt.toggle(badge, offer.shelved, StateArt.IN_STOCK, StateArt.OUT_STOCK)
	end
	-- The card's MidStroke rim is switched OFF in the design, so the ON/OFF pair it carried is no longer
	-- driven from here: the badge's words and the greyed BUY button already say whether this is on the
	-- shelf, and the rim was a third voice saying it. Re-enable the stroke in Studio and this comes back
	-- as one StateArt.toggle(body, ...) line.
	local ownedFrame = body:FindFirstChild("OwnedFrame")
	if ownedFrame and ownedFrame:IsA("GuiObject") then
		ownedFrame.Visible = owned
		-- Celebrate the flip, not the state: a repaint for someone else's purchase must not re-punch
		-- every card the player already owns.
		if owned and ownedSeen[offer.abilityId] == false then
			local check = ownedFrame:FindFirstChild("CheckMark")
			if check and check:IsA("GuiObject") then
				UIAnim.punch(check, 1.5)
			end
			UIAnim.flash(card, rarityColor)
		end
	end
	ownedSeen[offer.abilityId] = owned

	local buttons = body:FindFirstChild("ButtonsHolder")
	if not buttons then
		return
	end
	-- Owned is the end of the card's story: the green overlay covers it, and a buy button under that
	-- reads as something still on offer.
	buttons.Visible = not owned

	-- Volts buy ONLY what the rotation is offering today: that is the whole point of the shelf, and it
	-- is also the only half the server can honour -- StockBuyRequest is keyed by shelf slot, and an
	-- ability that isn't on it has none. Robux is unrotated, so the rest of the wall stays purchasable.
	-- Off-shelf the button stays on screen with its price, drained and inert.
	local volts = buttons:FindFirstChild("BuyButton")
	if volts and volts:IsA("GuiObject") then
		volts.Visible = offer.volts > 0
		setVolts(volts:FindFirstChild("Price[Shadow]"), offer.volts)
		if volts:IsA("GuiButton") then
			setBuyLive(volts, offer.shelved)
		end
	end
	local price = robuxFor(offer.abilityId)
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

-- EVERY purchasable ability, not only the ones on the shelf. The rotation no longer decides what is
-- listed, just what VOLTS can buy today -- everything else stays on the wall at its Robux price. Drawn
-- from the same pool call the server draws the shelf from, so the two can't disagree about what
-- belongs in here, and merged with the live shelf so a card knows which half it's in.
local function catalogue(): { any }
	local onShelf: { [string]: any } = {}
	if shelf and type(shelf.offers) == "table" then
		for _, offer in shelf.offers do
			onShelf[offer.abilityId] = offer
		end
	end
	local out: { any } = {}
	for _, id in StockShopConfig.poolFrom(AbilityConfigs.playerIds()) do
		local offer = onShelf[id]
		table.insert(out, {
			abilityId = id,
			slot = offer and offer.slot, -- the Volts buy is keyed by slot; nil off-shelf, and unbuyable
			volts = if offer then offer.volts else StockShopConfig.voltsOf(id),
			rarity = if offer then offer.rarity else StockShopConfig.rarityOf(id),
			shelved = offer ~= nil,
		})
	end
	return out
end

-- RARITY ONLY. Shelf membership is deliberately not a sort key: it already reads from the badge and
-- the live BUY button, and leading with it scattered each tier across two blocks, so the wall no
-- longer read as a rarity ladder at all. Commonest first, cheapest within a tier, so it builds up to
-- its rarest card.
local function displayOrder(entries: { any }): { any }
	local sorted = table.clone(entries)
	table.sort(sorted, function(a, b)
		local rankA, rankB = RarityConfig.rank(a.rarity), RarityConfig.rank(b.rarity)
		if rankA ~= rankB then
			return rankA < rankB
		end
		if (a.volts or 0) ~= (b.volts or 0) then
			return (a.volts or 0) < (b.volts or 0)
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

-- No `shelf` requirement: the catalogue is known from config alone, so the wall is populated on the
-- first open rather than sitting empty for a round trip. Everything reads NOT IN STOCK until the
-- server's shelf lands, which is the truthful answer while we don't know one.
local function build()
	if not (scroll and template) then
		return
	end
	clearCards()
	entries = displayOrder(catalogue())
	for rank, offer in entries do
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
			-- The art ships a 🎁 glyph in the button's price labels. setText first so the shadow twin is
			-- cleared too, then the image goes on as IconBadge's overlay — writing it to the child alone
			-- would leave the shadow's emoji sitting behind the art.
			local giftLabel = gift:FindFirstChild("Price[Shadow]")
			setText(giftLabel, "")
			IconBadge.apply(giftLabel :: any, IconConfig.GIFT, "🎁")
			UIAnim.bindButton(gift)
			gift.Activated:Connect(function()
				local ability = AbilityConfigs.get(offer.abilityId)
				UiSound.play(UiSound.TICK, 0.3, 1.35)
				GiftPickerController.Choose(`Gift {if ability then ability.Name else offer.abilityId}`, function(userId)
					Telemetry.step("Purchase", "ItemViewed", { itemId = offer.abilityId })
					Monetization:GiftProduct(userId, ShopConfig.giftName(CatalogKinds.productName("Abilities", offer.abilityId)))
				end)
			end)
		end
		-- Bound only when the card is actually buyable with Volts. Not a style choice: bindButton FORCES
		-- Active back on, so binding a dead button and disabling it afterwards would revive it on the
		-- first hover. Shelf membership only changes on a cycle flip, which rebuilds the wall anyway.
		if volts and volts:IsA("GuiButton") and offer.shelved then
			UIAnim.bindButton(volts)
			volts.Activated:Connect(function()
				if not offer.slot then
					return -- the shelf moved under us; the server has no slot to sell
				end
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
		cards[offer.abilityId] = card
	end
	builtCycle = if shelf then shelf.cycle else nil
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

-- A shelf reset hands each card a different slot and moves which BUY buttons are live, and a live
-- button is bound at CLONE time, so the wall is rebuilt; a purchase only flips this player's OWNED
-- overlay, and re-cloning the whole catalogue for that would throw away the scroll position.
local function render()
	if not panel then
		return
	end
	local cycle = if shelf then shelf.cycle else nil
	if builtCycle ~= cycle or #entries == 0 then
		build()
	end
	for _, offer in entries do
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
				-- Raised BEFORE the panel animates in, so the lobby chrome is already gone as the shop
				-- rises rather than blinking out from under it a frame later.
				UI.setContext("stockShop", true, "StockShopController")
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
			else
				UIAnim.sinkOut(panel)
				-- Released on the same beat the panel starts sinking: the chrome springs back underneath
				-- it, which reads as the shop lifting off the lobby rather than the lobby popping in after.
				UI.setContext("stockShop", false, "StockShopController")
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
