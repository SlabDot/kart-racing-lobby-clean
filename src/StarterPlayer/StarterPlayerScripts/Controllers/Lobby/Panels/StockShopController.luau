--@title: StockShopController
--[[@description:
	Drives the authored StarterGui.Shared.ModalUI.StockShop (or AbilitiesShop): the ability wall. There is a card for
	EVERY purchasable ability, cloned from one authored template PER TIER (UnitRare..UnitMythic) -- the tier
	art is drawn, not re-hued from RarityConfig, so nothing here paints a card's ramp, halo or rim.
	Registered with MenuManager as "StockShop" in the "panel" group. Layout lives in Studio.

	The rotating shelf (StockShopService) no longer decides what is LISTED, only what VOLTS can buy
	today: an off-shelf card greys its Volts button to NO STOCK and sells for Robux alone. That split
	is also what the server can honour -- a Volts buy is keyed by shelf slot, which an off-shelf
	ability doesn't have, while a Robux product is never rotated. One button says both things a card can
	say (a price / NO STOCK); owning it is not one of them -- a second copy is sold as a spare token.

	The wall is ordered by RARITY alone, shelved or not: the badge and the live BUY button say which
	cards today's shelf is offering, and sorting on that as well tore the tiers apart.

	Nothing runs out -- the shelf is scarce in TIME, so a card is buyable for the whole cycle and the
	countdown is the only pressure.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local NoticeConfig = require(Config.NoticeConfig)
local Network = require(Shared.Network)
local Format = require(Shared.Format)
local AbilityConfigs = require(Shared.Abilities)
local StockShopConfig = require(Config.StockShopConfig)
local RarityConfig = require(Config.RarityConfig)
local StockText = require(Config.StockText)
local IconConfig = require(Config.IconConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local GarageData = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("GarageData"))
local GiftPickerController = require(script.Parent.GiftPickerController)
local BackpackController = require(script.Parent.BackpackController)
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local StockAccess = require(SharedUI:WaitForChild("StockAccess"))
local Loop = require(SharedUI:WaitForChild("Loop"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local UI = require(SharedUI:WaitForChild("UI"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local RewardNotice = require(SharedUI:WaitForChild("RewardNotice"))
local Money = require(SharedUI:WaitForChild("Money"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local StateArt = require(SharedUI:WaitForChild("StateArt"))
local AbilityCard = require(SharedUI:WaitForChild("AbilityCard"))
local IconBadge = require(SharedUI:WaitForChild("IconBadge"))

local StockShopController = {}

local TOGGLE_KEY = Enum.KeyCode.U
-- The authored frame, which is NOT the MenuManager key: the menu, the profile record and every call
-- site still say StockShop. A re-draw renamed the frame to AbilitiesShop and the place still ships the
-- original name, so both are accepted -- the first one in PlayerGui wins.
local PANEL_NAMES = { "StockShop", "AbilitiesShop" }

local BUY_CUE = "Purchase"
local DENY_CUE = "Ability Denied"
-- The whole wall is dealt inside this, however many cards it holds: a fixed per-card gap makes the
-- reveal as long as the catalogue, and the tail of it plays under the fold where nobody sees it.
local REVEAL_WINDOW = 0.4
local CARD_STAGGER_MAX = 0.035
local CARD_FADE = 0.14
-- Comes in slightly small and off-square, and the sign of the tilt alternates down the list (staggerIn),
-- so the wall reads as dealt rather than as ten things blinking on. Scale is on the card's LAYERS and
-- the tilt on the card itself -- rotation cannot reflow a list layout, scale can.
local CARD_ENTER = { scale = 0.9, tilt = 3 }
-- Longest the wall may stay hidden waiting for the description fit before it shows anyway.
local REVEAL_DEADLINE = 0.3

-- The buttons SWIRL where the tier art scrolls. Their fills are asymmetric plates (the buy button's
-- green runs pale -> green -> dark), and sliding an asymmetric ramp drags its dark end across the plate
-- and parks it there -- which is what made the green read wrong. Turning the angle keeps every stop on
-- the button and just moves where the light falls.
local BUTTON_SWIRL = { arc = 22, period = 4.1 }
local ICON_GLOSS = { mult = 1.05, period = 5.5 }
-- The digits start breathing inside this many seconds of the reset. Kept well under
-- StockShopConfig.ResetSeconds: on a 10-minute cycle a five-minute warning is on for half the shelf's
-- life, which reads as decoration rather than as a warning.
local URGENT_RESET = 60

-- An owned card's body wears this over its tier art: the rim and the halo stay, just dimmed, so the
-- wall still reads as a rarity ladder while what you own steps back from what you don't. Both of the
-- body's channels take it: the card's fill is a BACKGROUND with a near-transparent texture over it, so
-- tinting the image alone dimmed nothing anyone could see. Authored colours pinned per card at clone
-- time (BODY_BASE / BODY_BASE_BG) and put back on the flip.
local OWNED_TINT = Color3.fromRGB(122, 123, 123)
local BODY_BASE = "BodyBaseColor"
local BODY_BASE_BG = "BodyBaseBackground"

-- Why the server refused, in words. A repaint alone made a refusal look like a success minus the
-- balance change.
local REFUSAL = NoticeConfig.Reason.Stock

local panel: Frame?
local scroll: ScrollingFrame?
local timerLabel: TextLabel?
local restockButton: GuiButton?

-- Tier -> the authored card drawn for it (UnitRare..UnitMythic), lifted out of the ScrollingFrame at
-- Init. The tier art is the DESIGN here rather than one card re-hued per rarity, which is why nothing
-- in paintCard touches the body ramp, the halo or the rim any more.
local templates: { [string]: Frame } = {}

local shelf: any = nil
local builtOn: string? = nil
-- Keyed by ability, not by shelf slot: most cards on the wall have no slot at all now, and the ones
-- that do get a different one every rotation.
local entries: { any } = {}
-- The CURRENT offer per ability, refreshed every render. A card's handlers read THIS rather than
-- closing over the offer they were cloned with: slot, price and stock all move on a rotation, and a
-- closure captured at clone time is the whole reason the wall used to be thrown away and rebuilt every
-- cycle. The catalogue itself only changes when an ability is added to the game.
local live: { [string]: any } = {}
-- abilityId -> unbind, while that card's Volts button is actually pressable. bindButton FORCES Active
-- back on, so a dead button must be unbound rather than merely disabled -- and now that a rotation no
-- longer rebuilds the wall, that binding has to come and go with the shelf.
local buyHover: { [string]: () -> () } = {}
local cards: { [string]: Frame } = {} -- abilityId -> the authored Unit clone
local ownedSeen: { [string]: boolean } = {} -- abilityId -> owned last paint, so only the FLIP celebrates
local shines: { [string]: { rarity: string?, stop: () -> () } } = {}
-- What the last completed description fit was measured against. The search costs ~6 frames of stepped
-- TextSize, so re-running it for a repaint that changed neither the strings nor the box (a coin change
-- repaints every card) is pure visible churn. Cleared by clearCards; see fitDescriptions.
local fittedOn: string? = nil
local stopClockPulse: (() -> ())? = nil
local timerFrame: GuiObject? = nil
local headerFrame: GuiObject? = nil
local headerTitle: TextLabel? = nil
local homeTitle: string? = nil -- what the header says when this is just the shop
local bagTabNode: GuiObject? = nil -- optional authored "send an item instead" tab; gift mode only

-- GIFT MODE. Entered from a player's own card (their Send Gift), so the recipient is already chosen
-- and the wall becomes "what can I send them": Volts buttons go (you cannot gift with Volts, the
-- server only takes Robux for a gift), the buy button goes (this errand is not about you), and every
-- card leads straight to the prompt instead of back through the who-picker.
local giftTo: { userId: number, name: string }? = nil
-- What the recipient already owns, answered by the server when gift mode opens. Their cards are
-- HIDDEN rather than greyed: a shelf of things you can't send is a shelf of dead ends, and the
-- refusal already covers the race where they buy one while you're browsing.
local giftOwned: { [string]: boolean } = {}
local closePlate: GuiObject? = nil

local function setLabel(node: Instance?, value: string)
	if node and node:IsA("TextLabel") then
		node.Text = value
	end
end

-- One button carries both answers the card can give -- a price or NO STOCK. The bolt + digits and the
-- word share a UIListLayout slot, so exactly ONE of them may be visible: both on screen lays them out
-- side by side. OWNING it is not one of the answers any more: the second copy is sold as a spare token
-- to gift or trade, and the OwnedFrame stamp is what says you already have it.
--
-- An off-shelf card keeps the button rather than dropping it: a button you can see you can't press says
-- more than one that vanished. It ships BOTH looks as named gradients (green Stock / grey NoStock), so
-- this switches rather than derives one. Active is what actually blocks a GuiButton, and the hover
-- binding is simply never attached to a button that can't fire (UIAnim.bindButton forces Active on).
local function paintBuy(button: GuiObject, live: boolean, volts: number)
	local price = button:FindFirstChild("Price")
	if price and price:IsA("TextLabel") then
		price.Visible = live
		price.Text = Money.volts(volts)
	end
	-- The bolt goes in the authored Icon SLOT rather than being parked over the digits (IconBadge.prefix,
	-- which is for price slots that ship as a single "⚡ 900" string). From IconConfig all the same, so
	-- the bolt on a card and the one in the lobby balance pill stay the same piece of art.
	local mark = button:FindFirstChild("Icon")
	if mark and mark:IsA("ImageLabel") then
		IconBadge.apply(mark, IconConfig.VOLTS, IconConfig.VOLTS_GLYPH)
		mark.Visible = live
	end
	local word = button:FindFirstChild("OwnedText")
	if word and word:IsA("TextLabel") then
		word.Visible = not live
		word.Text = StockText.NO_STOCK_SHORT
	end
	StateArt.toggle(button, live, "Stock", StateArt.NO_STOCK)
	if button:IsA("GuiButton") then
		local b = button :: GuiButton
		b.Active = live
		b.AutoButtonColor = live
	end
end

local function paintTimer()
	if not timerLabel then
		return
	end
	-- Hidden until the shelf lands rather than showing the authored placeholder: a countdown we can't
	-- compute yet would otherwise read as a real 24:00:00.
	-- Gift mode hides it outright: the restock clock belongs to the Volts rotation, and gift mode has
	-- no Volts buttons for it to be about.
	if timerFrame then
		(timerFrame :: GuiObject).Visible = shelf ~= nil and giftTo == nil
	end
	if not shelf then
		return
	end
	local left = math.max(0, (shelf.resetsAt or 0) - StockAccess.now())
	setLabel(timerLabel, Format.clock(left))
	-- The digits breathe only once the reset is near: an always-on pulse reads as decoration and stops
	-- meaning anything, which is the whole point of a countdown in the header.
	local urgent = left > 0 and left <= URGENT_RESET
	if urgent and not stopClockPulse then
		stopClockPulse = UIAnim.pulse(timerLabel :: GuiObject, 1.12, 0.9)
	elseif not urgent and stopClockPulse then
		stopClockPulse()
		stopClockPulse = nil
	end
end

-- The instant restock, sold for Robux. Shown only once the storefront prices its product: an unmade
-- dashboard product is a button that would prompt nothing (docs/monetization.md). No price is drawn on
-- it -- what it costs is what Roblox's own dialog says, which is the only figure that can't go stale.
-- Hidden in gift mode with the clock, for the same reason: this restocks YOUR shelf, not theirs.
local function paintRestock()
	local button = restockButton
	if not button then
		return
	end
	local store = Monetization.storefront()
	local priced = false
	if type(store) == "table" and type(store.products) == "table" then
		for _, row in store.products do
			if row.product == StockShopConfig.RestockProduct then
				priced = true
				break
			end
		end
	end
	button.Visible = priced and shelf ~= nil and giftTo == nil
end

-- Whose wall this is. The header is the only thing on screen that says a press will spend YOUR Robux
-- on someone ELSE, so it says it for as long as the errand lasts.
local function applyGiftMode()
	local to = giftTo
	setLabel(headerTitle, if to then `Gifting to {to.name}` else homeTitle or "")
	if bagTabNode then
		(bagTabNode :: GuiObject).Visible = to ~= nil
	end
	paintTimer()
	paintRestock()
end

-- nil hides the Robux half. What the storefront returns is what the prompt charges, so there is no
-- fallback: a price the server can't honour is a button that takes a press and does nothing.
local function robuxFor(abilityId: string): number?
	return Monetization.robuxFor("Abilities", abilityId)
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
	-- In gift mode the question is what the RECIPIENT has, not what you have: your own copy is no
	-- reason not to send them one, and theirs is every reason.
	local owned = if giftTo
		then giftOwned[offer.abilityId] == true
		else GarageData.ownsOutright("Abilities", offer.abilityId)
	-- Written on BOTH branches: a card hidden while gifting has to come back when the errand ends, and
	-- leaving Visible alone outside gift mode left the shop permanently short a few cards.
	if giftTo then
		card.Visible = not owned and robuxFor(offer.abilityId) ~= nil
		if not card.Visible then
			return
		end
	else
		card.Visible = true
	end
	local tier = offer.rarity

	if body:IsA("ImageLabel") then
		local fill = body :: ImageLabel
		local function pinned(attr: string, fallback: Color3): Color3
			local base = card:GetAttribute(attr)
			return if typeof(base) == "Color3" then base else fallback
		end
		fill.BackgroundColor3 = if owned then OWNED_TINT else pinned(BODY_BASE_BG, fill.BackgroundColor3)
		fill.ImageColor3 = if owned then OWNED_TINT else pinned(BODY_BASE, Color3.new(1, 1, 1))
	end
	StateArt.toggle(card:FindFirstChild("Glow"), owned, "Owned", "Normal")

	setLabel(body:FindFirstChild("Title"), if ability then ability.Name else offer.abilityId)
	setLabel(body:FindFirstChild("Description"), if ability then ability.Description else "")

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
	-- NOTHING here paints the tier any more. The wall ships one authored card per tier and this clone
	-- came off the right one, so the body ramp, the halo behind it and the rim are the design's own --
	-- overwriting them from RarityConfig would throw away the four cards the sheet was drawn for.
	--
	-- Only the WORD, never its gradient: each tier's card ships its own drawn shine on this label, same
	-- as the body ramp. A card borrowed from a lower tier (see templateFor) therefore names its real tier
	-- in the borrowed tier's colours, which is the same trade the body art already makes.
	local rarityLabel = body:FindFirstChild("Rarity")
	if rarityLabel and rarityLabel:IsA("TextLabel") then
		rarityLabel.Text = tostring(tier or "")
	end

	-- Lit the same way the in-race ability bar is (AbilityCard.dress): the TIER ramps take the rarity
	-- scroll -- colours travelling through the art, one shared clock, no per-card stagger, so two cards
	-- of a tier read as that tier. Restarted only when the tier changes, or a repaint for a coin change
	-- would capture a mid-scroll frame as the card's resting colour.
	--
	-- The BUTTONS are not a tier and keep their own motion (swirl), for the same reason the buy chips on
	-- the hourly shelf do: a button that moves like a rarity reads as one.
	local shine = shines[offer.abilityId]
	if shine == nil or shine.rarity ~= tier then
		if shine then
			shine.stop()
		end
		local phase = AbilityCard.phaseFor(card.LayoutOrder)
		local stops: { () -> () } = {}

		-- The card's own ramp, wherever this design keeps it: a fill gradient on older art, and on the
		-- current card the RIM -- a gradient inside one of the body's UIStrokes. Direct children only,
		-- so a button's or a stamp's own gradient stays out of the tier's clock.
		local tierLit: { UIGradient } = {}
		for _, child in body:GetChildren() do
			if child:IsA("UIGradient") then
				table.insert(tierLit, child)
			elseif child:IsA("UIStroke") then
				local rim = child:FindFirstChildOfClass("UIGradient")
				if rim then
					table.insert(tierLit, rim)
				end
			end
		end

		-- The halo behind the card and the white flash drawn into the rarity word: where the movement
		-- actually reads. The Glow ships two (Owned/Normal) and only one is ever enabled -- both are
		-- driven so the shine survives the ownership flip without being restarted.
		local wordGradient = rarityLabel and rarityLabel:FindFirstChildOfClass("UIGradient")
		if wordGradient then
			table.insert(tierLit, wordGradient)
		end
		local glow = card:FindFirstChild("Glow")
		for _, g in if glow then glow:GetChildren() else {} do
			if g:IsA("UIGradient") then
				table.insert(tierLit, g)
			end
		end
		if #tierLit > 0 then
			table.insert(stops, UIAnim.scroll(tierLit))
		end

		-- Each button's own FILL only. Its strokes and price label carry gradients too, and moving those
		-- alongside made the button look like it was melting rather than catching light.
		local buttonLit: { UIGradient } = {}
		local holder = body:FindFirstChild("ButtonsHolder")
		for _, b in if holder then holder:GetChildren() else {} do
			if b:IsA("GuiButton") then
				for _, g in b:GetChildren() do
					if g:IsA("UIGradient") then
						table.insert(buttonLit, g)
					end
				end
			end
		end
		if #buttonLit > 0 then
			table.insert(stops, UIAnim.swirl(buttonLit, { arc = BUTTON_SWIRL.arc, period = BUTTON_SWIRL.period, phase = phase }))
		end

		-- The gloss sitting BEHIND the ability icon (ZIndex -1). It has no gradient to slide, so it
		-- breathes instead -- slowest of the four, because it is the one thing directly under the art the
		-- card is selling.
		local gloss = iconHolder and iconHolder:FindFirstChild("Shine")
		if gloss and gloss:IsA("GuiObject") then
			table.insert(stops, UIAnim.pulse(gloss :: GuiObject, ICON_GLOSS.mult, ICON_GLOSS.period))
		end

		shines[offer.abilityId] = {
			rarity = tier,
			stop = function()
				for _, s in stops do
					s()
				end
			end,
		}
	end

	local buttons = body:FindFirstChild("ButtonsHolder")
	if not buttons then
		return
	end

	local price = robuxFor(offer.abilityId)

	-- Volts buy ONLY what the rotation is offering today: that is the whole point of the shelf, and it
	-- is also the only half the server can honour -- StockBuyRequest is keyed by shelf slot, and an
	-- ability that isn't on it has none. Robux is unrotated, so the rest of the wall stays purchasable.
	-- Off-shelf the button stays on screen reading NO STOCK, greyed and inert; owning it changes
	-- nothing -- the same price buys a spare copy to gift.
	local volts = buttons:FindFirstChild("BuyButton")
	if volts and volts:IsA("GuiObject") then
		-- Volts is not a gifting currency: a gift is a Robux product, so the shelf's own buy row has
		-- nothing to offer this errand.
		volts.Visible = offer.volts > 0 and not giftTo
		-- The hover binding tracks the shelf, because a rotation repaints this card rather than rebuilding
		-- it. Bound BEFORE paintBuy: bindButton forces Active on, so paintBuy's Active write has to be the
		-- last one, and an unbound button must be left inert rather than merely un-hovering.
		local live_ = offer.shelved
		local stop = buyHover[offer.abilityId]
		if live_ and not stop and volts:IsA("GuiButton") then
			buyHover[offer.abilityId] = UIAnim.bindButton(volts :: GuiButton)
		elseif not live_ and stop then
			stop()
			buyHover[offer.abilityId] = nil
		end
		paintBuy(volts, offer.shelved, offer.volts)
	end
	local robux = buttons:FindFirstChild("Buy2Button")
	if robux and robux:IsA("GuiObject") then
		-- Owning it is NOT a reason to hide this. The second one is bought as a SPARE -- a permanent
		-- token in the backpack to gift, trade or sell -- which is the same thing a Volts duplicate
		-- mints, and the server's own door allows it (Catalog.canBuy `spareOk`).
		robux.Visible = price ~= nil and not giftTo
		if price then
			setLabel(robux:FindFirstChild("Price"), Money.robuxSpaced(price))
		end
	end
	-- A gift is a Robux purchase of the SAME product the buy button uses, so it lives and dies with the
	-- Robux price: no product to buy, nothing to gift. Owning the ability is NOT a reason to hide it --
	-- the gift is for someone else either way. In gift mode it is the ONLY button left, so it carries
	-- the price the buy button would have shown.
	local gift = buttons:FindFirstChild("GiftButton")
	if gift and gift:IsA("GuiObject") then
		gift.Visible = price ~= nil
		if giftTo and price then
			setLabel(gift:FindFirstChild("Price"), Money.robuxSpaced(price))
		end
	end

	-- The overlay stamps the card as yours instead of covering it, which is what lets the price row
	-- underneath keep talking.
	local ownedFrame = body:FindFirstChild("OwnedFrame")
	if ownedFrame and ownedFrame:IsA("GuiObject") then
		-- Celebrate the flip, not the state: a repaint for someone else's purchase must not re-punch
		-- every card the player already owns. The stamp POPS on (it is arriving, not already there --
		-- punching a check inside a frame that blinked into place read as a stutter), the button behind
		-- it kicks so the eye lands on the new word, and the card's rim flashes its tier.
		if owned and ownedSeen[offer.abilityId] == false then
			UIAnim.popIn(ownedFrame)
			if volts and volts:IsA("GuiObject") and volts.Visible then
				UIAnim.punch(volts, 1.12)
			end
			UIAnim.flash(card, rarityColor)
		else
			ownedFrame.Visible = owned
		end
	end
	-- Only what the PROFILE said, never what an unreplicated one implies. A shelf update can land
	-- before the data does -- neither round trip waits for the other -- and every card then reads as
	-- unowned; recording that guess makes the real answer arrive as a flip, and the wall celebrates
	-- everything the player has owned for weeks. A paint with no data paints, and remembers nothing.
	if DataController:IsReady() then
		ownedSeen[offer.abilityId] = owned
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
		local rarity = if offer then offer.rarity else StockShopConfig.rarityOf(id)
		table.insert(out, {
			abilityId = id,
			slot = offer and offer.slot, -- the Volts buy is keyed by slot; nil off-shelf, and unbuyable
			volts = if offer then offer.volts else StockShopConfig.voltsOf(id),
			-- The ABILITY's own band, never the equipped skin's. A shop card advertises the thing it
			-- sells, and what this player happens to be wearing is not part of it: reading the skin here
			-- made UFO announce itself as Mythic to the one player who owns the Mothership skin, and
			-- Epic to everyone else looking at the same shelf. Same call the icon already makes one field
			-- down, for the same reason.
			rarity = rarity,
			shelved = offer ~= nil,
		})
	end
	return out
end

-- What the built wall is STRUCTURALLY standing on: which abilities, at which tier. Deliberately NOT the
-- shelf. Slot, price and stock all move every rotation, and re-cloning twelve cards for that threw away
-- the scroll position, the fitted text size and every running shine -- to end up at the same twelve
-- cards. Those are repainted now (see `live`), so this only changes when the game gains an ability.
-- Nothing the player owns or wears is in here: the wall is the same for everyone.
local function signature(list: { any }): string
	local parts = table.create(#list)
	for i, offer in list do
		parts[i] = `{offer.abilityId}:{offer.rarity}`
	end
	return table.concat(parts, "|")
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
	for _, stop in buyHover do
		stop() -- the buttons are about to be destroyed; their hover springs must not outlive them
	end
	table.clear(buyHover)
	table.clear(cards)
	table.clear(ownedSeen)
	-- The rebuild clones fresh labels back at their authored TextScaled, so the previous fit describes
	-- nothing on screen any more -- and an identical wall would otherwise match the cache key and skip
	-- the search that has to run.
	fittedOn = nil
end

-- Only Rare..Mythic are drawn, and that is the whole wall: a Common ability is a starter, costs 0
-- Volts and is filtered out of the pool before it gets here. A tier with no card of its own (Admin,
-- which only ever arrives via a skin) borrows the nearest one BELOW it rather than a fixed default,
-- so an unauthored top tier reads as the rarest thing on the wall instead of as the commonest.
local function templateFor(tier: string?): Frame
	local exact = tier and templates[tier]
	if exact then
		return exact
	end
	local want = RarityConfig.rank(tier)
	local best: Frame?, bestRank: number = nil, -math.huge
	local floor: Frame?, floorRank: number = nil, math.huge
	for name, frame in templates do
		local rank = RarityConfig.rank(name)
		if rank <= want and rank > bestRank then
			best, bestRank = frame, rank
		end
		if rank < floorRank then
			floor, floorRank = frame, rank
		end
	end
	return (best or floor) :: Frame
end

-- Every string the template ships is the DESIGNER's, not this player's: a name, a lorem description, a
-- placeholder price. Emptied on the clone so the worst a card can ever show is a blank slot rather than
-- the wrong ability -- paintCard fills all of them a few lines later, and a label it does not reach is
-- one nothing knows how to fill.
local COPY = { "Title", "Description", "Rarity" }

local function blankCopy(card: Frame)
	local body = card:FindFirstChild("Body")
	if not body then
		return
	end
	for _, name in COPY do
		local label = body:FindFirstChild(name)
		if label and label:IsA("TextLabel") then
			label.Text = ""
		end
	end
	local holder = body:FindFirstChild("ButtonsHolder")
	for _, b in if holder then holder:GetChildren() else {} do
		if b:IsA("GuiButton") then
			for _, name in { "Price", "OwnedText" } do
				local label = b:FindFirstChild(name)
				if label and label:IsA("TextLabel") then
					label.Text = ""
				end
			end
		end
	end
end

-- No `shelf` requirement: the catalogue is known from config alone, so the wall is populated on the
-- first open rather than sitting empty for a round trip. Everything reads NOT IN STOCK until the
-- server's shelf lands, which is the truthful answer while we don't know one.
local function build(ordered: { any })
	if not scroll then
		return
	end
	clearCards()
	entries = ordered
	for rank, offer in entries do
		local card = templateFor(offer.rarity):Clone()
		card.Name = "Unit" -- what clearCards sweeps; the authored names are per tier
		blankCopy(card)
		card.Visible = true
		card.LayoutOrder = rank
		local body = card:FindFirstChild("Body")
		if body and body:IsA("ImageLabel") then
			-- What OWNED_TINT is put back to, both channels: the fill is a background now, with the
			-- texture over it.
			card:SetAttribute(BODY_BASE_BG, (body :: ImageLabel).BackgroundColor3)
			card:SetAttribute(BODY_BASE, (body :: ImageLabel).ImageColor3)
		end
		local buttons = body and body:FindFirstChild("ButtonsHolder")
		local volts = buttons and buttons:FindFirstChild("BuyButton")
		local robux = buttons and buttons:FindFirstChild("Buy2Button")
		-- The one field that CAN'T move under a card: which ability it is. Everything else comes from
		-- `live` at press time.
		local abilityId = offer.abilityId
		local function sendTo(userId: number)
			Telemetry.step("Purchase", "ItemViewed", { itemId = abilityId })
			Monetization:GiftCatalog(userId, "Abilities", abilityId)
		end
		-- Two ways in, and they differ only in whether the recipient is already known: from the shop you
		-- pick the ability then the person, from a player's card the person is the reason you're here.
		local function chooseRecipient()
			local to = giftTo
			UiSound.play(UiSound.TICK, 0.3, 1.35)
			if to then
				sendTo(to.userId)
				return
			end
			local ability = AbilityConfigs.get(abilityId)
			GiftPickerController.Choose(`Gift {if ability then ability.Name else abilityId}`, sendTo)
		end
		local gift = buttons and buttons:FindFirstChild("GiftButton")
		if gift and gift:IsA("GuiButton") then
			-- The mark comes from IconConfig, so the gift icon is the same art here as everywhere else.
			IconBadge.apply(gift:FindFirstChild("IconImage") :: any, IconConfig.GIFT, "🎁")
			UIAnim.bindButton(gift)
			gift.Activated:Connect(chooseRecipient)
		end
		-- Connected once and kept for the card's life; the HOVER binding is what comes and goes with the
		-- shelf (see paintCard). Every field it acts on is read from `live` at press time, because the
		-- offer this closure was built with is one rotation from being wrong.
		if volts and volts:IsA("GuiButton") then
			volts.Activated:Connect(function()
				local now = live[abilityId]
				if not (now and now.slot) then
					return -- off the shelf; the server has no slot to sell
				end
				Telemetry.step("Purchase", "ItemViewed", { itemId = abilityId })
				if GarageData.coins() < now.volts then
					UiSound.play(DENY_CUE, 0.35, 0.9)
					return RewardNotice.shortOnVolts(now.volts)
				end
				UiSound.play(UiSound.TICK, 0.3, 1.35)
				Network:FireServer("StockBuyRequest", now.slot)
			end)
		end
		if robux and robux:IsA("GuiButton") then
			UIAnim.bindButton(robux)
			robux.Activated:Connect(function()
				Telemetry.step("Purchase", "ItemViewed", { itemId = abilityId })
				UiSound.play(UiSound.TICK, 0.3, 1.35)
				Monetization:PromptCatalog("Abilities", abilityId)
			end)
		end
		-- PAINTED BEFORE IT IS PARENTED. The clone carries the designer's placeholder copy ("Ability
		-- Power", the lorem description, a 399 price), so a card that enters the tree unpainted shows
		-- somebody else's ability until the paint pass reaches it -- on the first open, and again every
		-- time a shelf flip rebuilds the wall under an open panel. render() repaints it a moment later;
		-- paintCard is idempotent, so the second pass costs a few writes and nothing else.
		cards[offer.abilityId] = card
		paintCard(offer)
		card.Parent = scroll
	end
	builtOn = signature(entries)
end

-- ONE description size for the whole wall. TextScaled sizes each card to its OWN string, so a
-- one-line ability sat half again as big as a three-line one and the column read as ransom-note text.
-- The size is the largest at which EVERY description still fits its box, and the engine is what
-- measures it (TextFits, which is answered by the renderer a frame after the write) -- wrapping does
-- not follow character counts, so a guess from string length is wrong on exactly the long ones.
local DESC_MIN, DESC_MAX = 8, 42
-- A panel shown this frame has no geometry yet. Waiting a few frames for the layout beats bailing:
-- the search that bails runs later off the AbsoluteSize connection, which is AFTER the wall is on
-- screen, and the player watches it resize.
local FIT_GEOMETRY_FRAMES = 6
local fitToken = 0
-- Everyone waiting for the wall to reach its final size. Held in ONE list rather than per-search
-- because a search can be superseded before it finishes -- the panel gaining geometry on open fires the
-- resize watcher, which starts a newer search over the top of the one the reveal is waiting on. The
-- newer search flushes the list, so a waiter is never stranded by being handed off.
local fitWaiters: { () -> () } = {}

local function flushFitWaiters()
	if #fitWaiters == 0 then
		return
	end
	local waiting = fitWaiters
	fitWaiters = {}
	for _, fn in waiting do
		task.spawn(fn) -- one bad waiter must not strand the rest
	end
end

local function descLabels(): { TextLabel }
	local labels: { TextLabel } = {}
	for _, card in cards do
		local body = card:FindFirstChild("Body")
		local desc = body and body:FindFirstChild("Description")
		if desc and desc:IsA("TextLabel") then
			table.insert(labels, desc)
		end
	end
	return labels
end

-- `onDone` fires once the wall is at its final size -- including the paths that do no work at all, so a
-- caller can hold the reveal behind it without ever stranding the cards invisible.
local function fitDescriptions(onDone: (() -> ())?)
	if onDone then
		table.insert(fitWaiters, onDone)
	end
	local labels = descLabels()
	if #labels == 0 then
		return flushFitWaiters()
	end
	fitToken += 1
	local token = fitToken
	task.spawn(function()
		local waited = 0
		-- A CLOSED panel measures nothing (every box is zero-sized and NOTHING fits), which would drive
		-- the search to its floor and leave the wall in 8pt when it opened.
		while labels[1].AbsoluteSize.Y <= 0 do
			if waited >= FIT_GEOMETRY_FRAMES or not (panel and (panel :: Frame).Visible) then
				return flushFitWaiters()
			end
			RunService.Heartbeat:Wait()
			if token ~= fitToken then
				return
			end
			waited += 1
		end

		local key = tostring(math.round(labels[1].AbsoluteSize.Y)) .. "|" .. tostring(#labels)
		for _, label in labels do
			key ..= "|" .. label.Text
		end
		if key == fittedOn then
			return flushFitWaiters()
		end

		
		local lo, hi = DESC_MIN, DESC_MAX
		while lo < hi do
			local mid = math.ceil((lo + hi) / 2)
			for _, label in labels do
				label.TextSize = mid
			end
			RunService.Heartbeat:Wait()
			if token ~= fitToken then
				return -- a rebuild or a resize started a newer search
			end
			local fits = true
			for _, label in labels do
				if not label.TextFits then
					fits = false
					break
				end
			end
			if fits then
				lo = mid
			else
				hi = mid - 1
			end
		end
		for _, label in labels do
			label.TextSize = lo
		end
		fittedOn = key
		flushFitWaiters()
	end)
end

-- Cards fade AND scale in, staggered. The card frame itself is never scaled: it is a UIListLayout
-- child, so growing it shoves the ones under it and the shelf squirms while it opens. What scales is
-- its layers -- the body, rim and halo it is built out of -- which staggerIn springs as one beat, with
-- the tilt on the frame where rotation cannot reflow the row.
local function staggerCards()
	local ordered: { Frame } = {}
	for _, card in cards do
		table.insert(ordered, card)
	end
	table.sort(ordered, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	local dealt: { any } = {}
	for _, card in ordered do
		UIAnim.fadeTree(card, 1, 0)
		local layers: { GuiObject } = {}
		for _, child in card:GetChildren() do
			if child:IsA("GuiObject") then
				table.insert(layers, child)
			end
		end
		table.insert(dealt, { nodes = layers, spin = card })
	end
	local gap = math.min(CARD_STAGGER_MAX, REVEAL_WINDOW / math.max(#ordered, 1))
	-- Held behind the fit. The search steps every description's TextSize over several frames to measure
	-- it, and on a first open it cannot even start until the panel has geometry -- so revealing first
	-- meant the wall arrived at the authored size and visibly reflowed in front of the player.
	--
	-- The reveal is idempotent and ALSO on a timer. The cards start invisible, so anything that stops the
	-- fit from reporting back leaves the player looking at an empty shop -- the one failure here they
	-- cannot get out of. A late fit is a visible resize; a lost one is a blank panel.
	local revealed = false
	local function reveal()
		if revealed then
			return
		end
		revealed = true
		UIAnim.staggerIn(dealt, gap, CARD_ENTER)
		for i, card in ordered do
			task.delay(gap * (i - 1), function()
				if card.Parent then
					UIAnim.fadeTree(card, 0, CARD_FADE)
				end
			end)
		end
	end
	fitDescriptions(reveal)
	task.delay(REVEAL_DEADLINE, reveal)
end

-- Rebuilt only when the wall itself changed (see `signature`); a purchase merely flips this player's
-- OWNED overlay, and re-cloning the whole catalogue for that would throw away the scroll position.
local function render()
	if not panel then
		return
	end
	local fresh = displayOrder(catalogue())
	-- Refreshed BEFORE anything paints or fires: every card handler reads its offer from here.
	table.clear(live)
	for _, offer in fresh do
		live[offer.abilityId] = offer
	end
	if builtOn ~= signature(fresh) or #entries == 0 then
		build(fresh)
	else
		-- Same wall, moved shelf. `entries` is what the paint loop below reads, so it has to become the
		-- fresh offers or the repaint would faithfully redraw last cycle's prices and stock.
		entries = fresh
	end
	for rank, offer in entries do
		local card = cards[offer.abilityId]
		if card then
			-- displayOrder sorts by price within a tier, and a rotation changes prices -- so the order can
			-- move without the wall being rebuilt.
			card.LayoutOrder = rank
		end
		paintCard(offer)
	end
	applyGiftMode() -- header + clock; also covers paintTimer
	fitDescriptions()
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

-- Recipient first: their card asked to send something, so the wall becomes the gift shelf. Their owned
-- list is fetched in the background — the panel opens NOW and the owned cards drop out a beat later,
-- rather than the button hanging on a round trip before anything appears.
function StockShopController.OpenForGift(userId: number, name: string)
	if not panel then
		return
	end
	giftTo = { userId = userId, name = name }
	table.clear(giftOwned)
	applyGiftMode()
	task.spawn(function()
		local ok, answer = Network.invoke("GiftTargetOwned", userId, "Abilities")
		local to = giftTo
		if not (ok and type(answer) == "table" and to and to.userId == userId) then
			return -- they left, or the errand moved on; the refusal still covers a card that shouldn't sell
		end
		for _, id in answer do
			if type(id) == "string" then
				giftOwned[id] = true
			end
		end
		repaint()
		-- Everything on the wall is already theirs: say so and get out, rather than leaving an empty
		-- panel under their name to be read as a broken screen.
		for _, offer in entries do
			if not giftOwned[offer.abilityId] and robuxFor(offer.abilityId) ~= nil then
				return
			end
		end
		Notice.fail(NoticeConfig.fill(NoticeConfig.Say.OwnsEverything, { who = name }), { icon = IconConfig.GIFT })
		MenuManager.close("StockShop")
	end)
	if StockShopController.IsOpen() then
		render() -- already up: switch it over rather than re-entering the menu
	else
		MenuManager.open("StockShop")
	end
end

-- The thing to press to buy an ability, scrolled into view. The lobby guide parks its click icon on
-- what this returns; the wall is taller than the window, so a card sitting three screens down would
-- otherwise be pointed at off-screen. Falls back to the card when the Volts button is not the live
-- one (off-shelf, or already owned), which is still the right thing to look at.
function StockShopController.reveal(abilityId: string): GuiObject?
	local card = cards[abilityId]
	if not (card and scroll) then
		return nil
	end
	local list = scroll :: ScrollingFrame
	local offset = card.AbsolutePosition.Y - list.AbsolutePosition.Y + list.CanvasPosition.Y
	local centred = offset - (list.AbsoluteWindowSize.Y - card.AbsoluteSize.Y) * 0.5
	local span = math.max(0, list.AbsoluteCanvasSize.Y - list.AbsoluteWindowSize.Y)
	list.CanvasPosition = Vector2.new(list.CanvasPosition.X, math.clamp(centred, 0, span))

	local body = card:FindFirstChild("Body")
	local buttons = body and body:FindFirstChild("ButtonsHolder")
	local volts = buttons and buttons:FindFirstChild("BuyButton")
	if volts and volts:IsA("GuiObject") and volts.Visible and volts.Active then
		return volts
	end
	return card
end

-- The way OUT of the wall, for a guide that has got what it sent the player here for. The plate, not
-- its hit button: the button is a transparent full-bleed area over the art, so an icon parked on it
-- points at nothing visible.
function StockShopController.closeNode(): GuiObject?
	return if StockShopController.IsOpen() then closePlate else nil
end

function StockShopController.close()
	MenuManager.close("StockShop")
end

function StockShopController:Init()
	local found = UI.wait(PANEL_NAMES[1], 10)
	for i = 2, #PANEL_NAMES do
		if found and found:IsA("Frame") then
			break
		end
		found = UI.get(PANEL_NAMES[i])
	end
	if not (found and found:IsA("Frame")) then
		warn(`[StockShop] ModalUI.{table.concat(PANEL_NAMES, "/")} missing; the stock shop is disabled`)
		return
	end
	panel = found :: Frame
	panel.Visible = false

	-- The panel was authored with its own blurred backdrop, half again as wide as the card list. The
	-- shared modal backdrop is what fills the screen now, and the two stacked read as one muddy layer,
	-- so this look loses. Hidden rather than deleted: the art stays in Studio to be turned back on.
	local ownArt = panel:FindFirstChild("Background")
	local ownBlur = ownArt and ownArt:FindFirstChild("Blur")
	if ownBlur and ownBlur:IsA("GuiObject") then
		ownBlur.Visible = false
	end

	-- The authored panel keeps its list either in a ContentHolder wrapper or straight under the root, and
	-- it has moved between the two. Either shape is fine: what the wall needs is the one ScrollingFrame.
	local content = panel:FindFirstChild("ContentHolder")
	local list = (content and content:FindFirstChild("ScrollingFrame")) or panel:FindFirstChildWhichIsA("ScrollingFrame", true)
	if not (list and list:IsA("ScrollingFrame")) then
		warn("[StockShop] layout incomplete (no ScrollingFrame under the panel); the stock shop is disabled")
		panel = nil
		return
	end
	scroll = list :: ScrollingFrame
	-- Taken by NAME, not by position: the designer's cards sit among the layout's padding sentinels, and
	-- an unrecognised tier is a typo worth a warning rather than a card that quietly never gets cloned.
	for _, child in (list :: ScrollingFrame):GetChildren() do
		local tier = child:IsA("Frame") and string.match(child.Name, "^Unit(%a+)$")
		if tier then
			if RarityConfig.Tiers[tier] then
				templates[tier] = (child :: Frame):Clone()
			else
				warn(`[StockShop] {child.Name} names no tier in RarityConfig; ignored`)
			end
			child:Destroy()
		end
	end
	if not next(templates) then
		warn("[StockShop] no Unit<Tier> card in the panel's ScrollingFrame; the stock shop is disabled")
		panel = nil
		return
	end
	clearCards()

	local header = panel:FindFirstChild("Header")
	headerFrame = if header and header:IsA("GuiObject") then header :: GuiObject else nil
	-- The authored heading, whatever it says, is what the shop goes back to when a gift errand ends.
	local heading = header and header:FindFirstChild("Title", true)
	headerTitle = if heading and heading:IsA("TextLabel") then heading else nil
	homeTitle = if headerTitle then (headerTitle :: TextLabel).Text else nil
	-- The authored Timer widget: a static "Restock in:" word plus the Countdown digits this drives. The
	-- whole widget is hidden while there is no shelf, so both halves are held.
	local timer = header and header:FindFirstChild("Timer", true)
	timerFrame = if timer and timer:IsA("GuiObject") then timer :: GuiObject else nil
	local countdown = timer and timer:FindFirstChild("Countdown", true)
	timerLabel = if countdown and countdown:IsA("TextLabel") then countdown else nil
	if timerFrame and not timerLabel then
		warn("[StockShop] Header.Timer has no Countdown label; the reset clock is off")
	end
	paintTimer() -- the placeholder digits must not survive the first frame

	-- Skip the wait: the clock beside it is the pressure, and this is the way out of it.
	local restock = header and header:FindFirstChild("Restock")
	if restock and restock:IsA("GuiButton") then
		restockButton = restock :: GuiButton
		;(restock :: GuiObject).Visible = false
		UIAnim.bindButton(restock :: GuiButton)
		;(restock :: GuiButton).Activated:Connect(function()
			-- The press reacts here and the SHELF reacts when the receipt lands, which is what stops an
			-- abandoned prompt from having already played the payoff.
			UIAnim.punch(restock :: GuiObject, 1.06)
			UiSound.play(UiSound.TICK, 0.5, 1.4)
			Monetization:PromptProduct(StockShopConfig.RestockProduct)
		end)
	end

	-- The close plate is drawn art with a full-bleed transparent hit area over it: binding the plate
	-- itself would do nothing (an ImageLabel takes no Activated), so the button drives and the plate is
	-- what reacts.
	local close = header and header:FindFirstChild("Close")
	local exit = close and close:FindFirstChildWhichIsA("GuiButton")
	if close and exit then
		closePlate = close :: GuiObject
		UIAnim.bindButton(exit, { target = close :: GuiObject })
		exit.Activated:Connect(function()
			MenuManager.close("StockShop")
		end)
	else
		warn("[StockShop] Header.Close has no button; the panel closes from outside only")
	end

	-- OPTIONAL second tab, for gift mode only: hands the same recipient to the backpack so an item can
	-- be sent instead of an ability. Bound by name and silent when absent -- the art belongs in Studio,
	-- and this lights it up the moment a "BagTab" button exists rather than inventing one here.
	local bagTab = header and header:FindFirstChild("BagTab", true)
	if bagTab and bagTab:IsA("GuiButton") then
		local tab = bagTab :: GuiButton
		bagTabNode = tab
		tab.Visible = false
		UIAnim.bindButton(tab)
		tab.Activated:Connect(function()
			local to = giftTo
			if not to then
				return
			end
			MenuManager.close("StockShop")
			BackpackController.OpenForGift(to.userId, to.name)
		end)
	end

	MenuManager.register("StockShop", {
		key = TOGGLE_KEY,
		group = "panel",
		roots = { panel :: Instance },
		label = "Stock Shop",
		modal = true,
		-- The shop IS the screen while it is up. MenuManager owns the context off the open-set (raised
		-- before this render, dropped once the panel has sunk), so it can't outlive the panel and blank
		-- whatever opens next.
		exclusive = "stockShop",
		freeze = false, -- a lobby overlay: keep walking while you browse
		setOpen = function(on)
			if on then
				Telemetry.step("Purchase", "ShopOpened")
				-- Before riseIn: it snapshots the tree to fade it in, so cards created afterwards miss the
				-- fade and snap in at full opacity over a fading panel.
				render()
				-- skipFade: the wall runs its own per-card stagger, and riseIn's tree fade would be a
				-- SECOND writer on the same transparencies every frame -- which is what left cards
				-- landing at whichever alpha the losing loop wrote. The panel still springs and zooms.
				UIAnim.riseIn(panel, nil, nil, { skipFade = true })
				-- The chrome fades as its own root, now that nothing above it is driving the subtree.
				if headerFrame then
					local header = headerFrame :: GuiObject
					UIAnim.fadeTree(header, 1, 0)
					UIAnim.fadeTree(header, 0, 0.2)
				end
				staggerCards()
			else
				UIAnim.sinkOut(panel)
				-- A gift errand ends with the panel, however it was closed: the next press of U is the
				-- shop again, not someone else's wall with their name still on it.
				giftTo = nil
				table.clear(giftOwned)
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

	-- The fitted size is in PIXELS, so it stops being the right one the moment the card's box changes
	-- (a resize, a phone rotating, the Menu Scale setting). Deferred: a resize lands over several
	-- frames and re-measuring inside that walks the search down.
	if scroll then
		(scroll :: ScrollingFrame):GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
			if StockShopController.IsOpen() then
				task.defer(fitDescriptions)
			end
		end)
	end

	Network.onClient("StockShelfUpdate", function(payload)
		if type(payload) == "table" then
			shelf = payload
			repaint()
		end
	end)

	Network.onClient("StockBuyResult", function(ok, abilityId, reason)
		if ok then
			if reason == "token" then
				-- The SECOND one of something is a spare in the backpack, not a card flipping to owned:
				-- say where it went, or the buy reads as having done nothing.
				local ability = AbilityConfigs.get(abilityId)
				Notice.ok(NoticeConfig.fill(NoticeConfig.Say.SpareStored, {
					item = if ability then ability.Name else abilityId,
				}), { icon = IconConfig.BACKPACK })
			else
				RewardNotice.one("Abilities", abilityId)
			end
			-- The card's own punch + flash rides on the OwnedFrame flip in paintCard, which the repaint
			-- below triggers once the profile lands.
			UiSound.play(BUY_CUE, 0.55)
		elseif reason == "not-enough-volts" then
			local offer = live[abilityId]
			RewardNotice.shortOnVolts(offer and offer.volts)
		else
			Notice.fail(REFUSAL[reason] or NoticeConfig.Text.PurchaseFailed, { icon = IconConfig.ABILITY })
			UiSound.play(DENY_CUE, 0.35, 0.9)
			warn(`[StockShop] {tostring(abilityId)} refused: {tostring(reason)}`)
		end
		repaint()
	end)

	-- Off the lifecycle thread: the shelf is a round trip, and no controller's Start should sit behind
	-- one. A press before it lands finds an empty panel, which the update fills.
	task.spawn(function()
		local ok, payload = Network.invoke("StockShelf")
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
	Loop.every(1, paintTimer, { active = StockShopController.IsOpen })
end

return StockShopController
