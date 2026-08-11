--@title: StockShopController
--[[@description:
	Drives the authored StarterGui.ModalUI.StockShop: the ability wall. There is a card for EVERY
	purchasable ability, cloned from one authored template PER TIER (UnitRare..UnitMythic) -- the tier
	art is drawn, not re-hued from RarityConfig, so nothing here paints a card's ramp, halo or rim.
	Registered with MenuManager as "StockShop" in the "panel" group. Layout lives in Studio.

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
local Money = require(SharedUI:WaitForChild("Money"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local RarityText = require(SharedUI:WaitForChild("RarityText"))
local StateArt = require(SharedUI:WaitForChild("StateArt"))
local AbilityCard = require(SharedUI:WaitForChild("AbilityCard"))
local IconBadge = require(SharedUI:WaitForChild("IconBadge"))
local ShadowText = require(SharedUI:WaitForChild("ShadowText"))

local StockShopController = {}

local TOGGLE_KEY = Enum.KeyCode.U

local BUY_CUE = "Purchase"
local DENY_CUE = "Ability Denied"
local CARD_STAGGER = 0.05 -- seconds between card fade-ins
-- Flat, not the sheet's raked rim angle: the card's tier line is one short word in a tight slot, and
-- the ramp read as a diagonal wash across it rather than as the tier. Colours are still the sheet's.
local RARITY_ROTATION = 0
local URGENT_RESET = 5 * 60 -- the clock icon starts breathing inside this many seconds of the reset

-- An owned card's body wears this over its tier art: the ramp, the rim and the halo all stay, just
-- dimmed, so the wall still reads as a rarity ladder while what you own steps back from what you
-- don't. The authored colour is pinned per card at clone time (BODY_BASE) and put back on the flip.
local OWNED_TINT = Color3.fromRGB(122, 123, 123)
local BODY_BASE = "BodyBaseColor"

-- Why the server refused, in words. A repaint alone made a refusal look like a success minus the
-- balance change.
local REFUSAL = {
	["not-enough-volts"] = "Not enough Volts",
	["already-owned"] = "You already own that ability",
	["not-on-shelf"] = "The shelf just changed. Take another look",
	["no-profile"] = "Still loading your data",
	["unavailable"] = "That ability isn't for sale",
}

local panel: Frame?
local scroll: ScrollingFrame?
local timerLabel: TextLabel?

-- Tier -> the authored card drawn for it (UnitRare..UnitMythic), lifted out of the ScrollingFrame at
-- Init. The tier art is the DESIGN here rather than one card re-hued per rarity, which is why nothing
-- in paintCard touches the body ramp, the halo or the rim any more.
local templates: { [string]: Frame } = {}

local shelf: any = nil
local builtOn: string? = nil
-- Keyed by ability, not by shelf slot: most cards on the wall have no slot at all now, and the ones
-- that do get a different one every rotation.
local entries: { any } = {}
local cards: { [string]: Frame } = {} -- abilityId -> the authored Unit clone
local ownedSeen: { [string]: boolean } = {} -- abilityId -> owned last paint, so only the FLIP celebrates
local shines: { [string]: { rarity: string?, stop: () -> () } } = {}
local stopClockPulse: (() -> ())? = nil
local clockIcon: GuiObject? = nil
local headerStars: { GuiObject } = {}

local setText = ShadowText.set

-- The buy button lays its mark and its price out as two children of one UIListLayout, so the Volts
-- bolt goes in the authored Icon SLOT rather than being parked over the digits (IconBadge.prefix,
-- which is for the price slots that ship as a single "⚡ 900" string). Painted from IconConfig all
-- the same, so the bolt on a card and the one in the lobby balance pill stay the same piece of art.
local function setVolts(button: GuiObject, text: string, showMark: boolean)
	setText(button:FindFirstChild("Price[Shadow]"), text) -- both halves of the shadow twin
	local mark = button:FindFirstChild("Icon")
	if mark and mark:IsA("ImageLabel") then
		IconBadge.apply(mark, IconConfig.VOLTS, IconConfig.VOLTS_GLYPH)
		mark.Visible = showMark
	end
end

-- An off-shelf card keeps its Volts button rather than dropping it: a button you can see you can't
-- press says more than one that vanished. It reads NO STOCK instead of a price nothing can charge
-- today (see setVolts at the call site). The button ships BOTH
-- looks as named gradients (green Stock / grey NoStock), so this switches rather than derives one.
-- Active is what actually blocks a GuiButton, and the hover binding is simply never attached to a
-- button that can't fire, because UIAnim.bindButton forces Active back on.
local function setBuyState(button: GuiButton, shelved: boolean)
	StateArt.toggle(button, shelved, "Stock", StateArt.NO_STOCK)
	button.Active = shelved
	button.AutoButtonColor = shelved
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
	-- Seconds stay on below the hour: the ability shelf runs a 10-minute cycle, so a minutes-only
	-- clock sits frozen on one number for a minute at a time.
	local seconds = secondsLeft % 60
	if minutes > 0 then
		return `Resets in {minutes}m {seconds}s`
	end
	return `Resets in {seconds}s`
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
	local owned = GarageData.owns("Abilities", offer.abilityId)
	local tier = offer.rarity

	if body:IsA("ImageLabel") then
		local base = card:GetAttribute(BODY_BASE)
		body.ImageColor3 = if owned then OWNED_TINT else (if typeof(base) == "Color3" then base else Color3.new(1, 1, 1))
	end
	-- The halo behind the card ships both looks on the newer tiers; the older ones carry a single
	-- unnamed gradient and simply have nothing to switch.
	StateArt.toggle(card:FindFirstChild("Glow"), owned, "Owned", "Normal")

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
	-- NOTHING here paints the tier any more. The wall ships one authored card per tier and this clone
	-- came off the right one, so the body ramp, the halo behind it and the rim are the design's own --
	-- overwriting them from RarityConfig would throw away the four cards the sheet was drawn for.
	--
	-- Lit the same way the in-race ability bar is (AbilityCard.dress): the tier ramp slides along its own
	-- angle, staggered per card. Restarted only when the tier changes -- a repaint for a coin change
	-- would otherwise reset every card's shimmer to the top of its cycle.
	local bodyGradient = body:FindFirstChildOfClass("UIGradient")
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
		rarityLabel.Text = tostring(tier or "")
		RarityText.paint(rarityLabel, tier, RARITY_ROTATION)
	end

	-- Owned is the OWNED plate's line to say now, so the badge stands down rather than printing the word
	-- a second time. Otherwise it answers the one question the wall has to: is this on today's shelf?
	-- Written on EVERY paint, hidden or not. Skipping the owned case left the badge holding whatever it
	-- was cloned with -- and the template ships its two halves disagreeing ("IN STOCK!" over
	-- "NO STOCK!"), which is one unpainted frame away from being a visible ghost.
	local badge = body:FindFirstChild("Stock[Shadow]")
	if badge and badge:IsA("GuiObject") then
		badge.Visible = not owned
		setText(badge, StockText.readout(owned, offer.shelved))
		-- The badge's own two-state pair, cloned from the garage's "No stock!" readout so the same answer
		-- is the same red in both places. Switched, never written: the colours live in the design.
		StateArt.toggle(badge, StockText.isPositive(owned, offer.shelved), StateArt.IN_STOCK, StateArt.OUT_STOCK)
	end

	local buttons = body:FindFirstChild("ButtonsHolder")
	if not buttons then
		return
	end

	-- The holder ships TWO authored rows sharing layout slots 0 and 1, and ownership picks which one the
	-- card wears: unowned is BUY + Robux + the icon-only gift button, owned is the grey OWNED plate +
	-- the wide worded gift button. Owning it is no longer written into the buy button -- OWNED is its
	-- own drawn plate, so nothing here recolours or relabels a price.
	local price = robuxFor(offer.abilityId)

	-- Volts buy ONLY what the rotation is offering today: that is the whole point of the shelf, and it
	-- is also the only half the server can honour -- StockBuyRequest is keyed by shelf slot, and an
	-- ability that isn't on it has none. Robux is unrotated, so the rest of the wall stays purchasable.
	-- Off-shelf the button stays on screen reading NO STOCK, greyed and inert.
	local volts = buttons:FindFirstChild("BuyButton")
	if volts and volts:IsA("GuiObject") then
		volts.Visible = not owned and offer.volts > 0
		setVolts(volts, if offer.shelved then tostring(offer.volts) else StockText.NO_STOCK_SHORT, offer.shelved)
		if volts:IsA("GuiButton") then
			setBuyState(volts, offer.shelved)
		end
	end
	local robux = buttons:FindFirstChild("Buy2Button")
	if robux and robux:IsA("GuiObject") then
		robux.Visible = not owned and price ~= nil
		if price then
			setText(robux:FindFirstChild("Price[Shadow]"), Money.robux(price))
		end
	end
	local plate = buttons:FindFirstChild("Owned")
	if plate and plate:IsA("GuiObject") then
		plate.Visible = owned
		setText(plate:FindFirstChild("Price[Shadow]"), StockText.OWNED)
	end
	-- A gift is a Robux purchase of the "Gift: <product>" twin, so BOTH gift buttons live and die with
	-- the Robux price: no product to buy, nothing to gift. Owning the ability changes only which one is
	-- on screen -- the gift is for someone else either way, and the owned row has the width to say so.
	local gift = buttons:FindFirstChild("GiftButton")
	if gift and gift:IsA("GuiObject") then
		gift.Visible = not owned and price ~= nil
	end
	local giftWide = buttons:FindFirstChild("GiftButtonSecond")
	if giftWide and giftWide:IsA("GuiObject") then
		giftWide.Visible = owned and price ~= nil
		if price then
			setText(giftWide:FindFirstChild("Price[Shadow]"), `Gift ({Money.robux(price)})`)
		end
	end

	-- The overlay stamps the icon column as yours instead of covering the card, which is what lets the
	-- price row underneath keep talking. The newer tiers hang it off Body so it can span the whole
	-- column; the older ones keep it inside the icon holder.
	local ownedFrame = body:FindFirstChild("OwnedFrame") or (iconHolder and iconHolder:FindFirstChild("OwnedFrame"))
	if ownedFrame and ownedFrame:IsA("GuiObject") then
		-- Celebrate the flip, not the state: a repaint for someone else's purchase must not re-punch
		-- every card the player already owns. The stamp POPS on (it is arriving, not already there --
		-- punching a check inside a frame that blinked into place read as a stutter), the button behind
		-- it kicks so the eye lands on the new word, and the card's rim flashes its tier.
		if owned and ownedSeen[offer.abilityId] == false then
			UIAnim.popIn(ownedFrame)
			if plate and plate:IsA("GuiObject") and plate.Visible then
				UIAnim.punch(plate, 1.12)
			end
			UIAnim.flash(card, rarityColor)
		else
			ownedFrame.Visible = owned
		end
	end
	ownedSeen[offer.abilityId] = owned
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

-- What the built wall is standing on. A cycle flip hands each card a different slot and moves which
-- BUY buttons are live -- and a live button is bound at CLONE time -- so that has to force a rebuild.
-- Nothing the player owns or wears is in here: the wall is the same for everyone.
local function signature(list: { any }): string
	local parts = table.create(#list)
	for i, offer in list do
		parts[i] = `{offer.abilityId}:{offer.rarity}:{offer.slot or 0}`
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
	table.clear(cards)
	table.clear(ownedSeen)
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
	local best, bestRank: Frame?, number = nil, -math.huge
	local floor, floorRank: Frame?, number = nil, math.huge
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
		ShadowText.pin(card) -- a shadow sized differently from its text wraps differently; see ShadowText
		card.Visible = true
		card.LayoutOrder = rank
		local body = card:FindFirstChild("Body")
		if body and body:IsA("ImageLabel") then
			card:SetAttribute(BODY_BASE, body.ImageColor3) -- what OWNED_TINT is put back to
		end
		local buttons = body and body:FindFirstChild("ButtonsHolder")
		local volts = buttons and buttons:FindFirstChild("BuyButton")
		local robux = buttons and buttons:FindFirstChild("Buy2Button")
		local function chooseRecipient()
			local ability = AbilityConfigs.get(offer.abilityId)
			UiSound.play(UiSound.TICK, 0.3, 1.35)
			GiftPickerController.Choose(`Gift {if ability then ability.Name else offer.abilityId}`, function(userId)
				Telemetry.step("Purchase", "ItemViewed", { itemId = offer.abilityId })
				Monetization:GiftProduct(userId, ShopConfig.giftName(CatalogKinds.productName("Abilities", offer.abilityId)))
			end)
		end
		local gift = buttons and buttons:FindFirstChild("GiftButton")
		if gift and gift:IsA("GuiButton") then
			-- The new cards ship a real icon slot (IconImage) for this button; older ones carried a 🎁
			-- glyph in the price label, where the image goes on as an overlay instead. Either way the
			-- mark comes from IconConfig, so the gift icon is the same art here as everywhere else.
			local giftLabel = gift:FindFirstChild("IconImage") or gift:FindFirstChild("Price[Shadow]")
			IconBadge.apply(giftLabel :: any, IconConfig.GIFT, "🎁")
			UIAnim.bindButton(gift)
			gift.Activated:Connect(chooseRecipient)
		end
		-- The owned row's wide twin. Same gift, no mark stamped on it: its label already says the word
		-- and the price, and the icon would land on top of them.
		local giftWide = buttons and buttons:FindFirstChild("GiftButtonSecond")
		if giftWide and giftWide:IsA("GuiButton") then
			UIAnim.bindButton(giftWide)
			giftWide.Activated:Connect(chooseRecipient)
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
				-- The button no longer disappears when you own the ability, it turns into the OWNED plate --
				-- and setBuyState's Active false doesn't hold, because the hover binding above forces Active
				-- back on. So ownership is checked here, where it can't be undone.
				if GarageData.owns("Abilities", offer.abilityId) then
					return
				end
				Telemetry.step("Purchase", "ItemViewed", { itemId = offer.abilityId })
				if GarageData.coins() < offer.volts then
					UiSound.play(DENY_CUE, 0.35, 0.9)
					return Notice.fail(REFUSAL["not-enough-volts"])
				end
				UiSound.play(UiSound.TICK, 0.3, 1.35)
				Network:FireServer("StockBuyRequest", offer.slot)
			end)
		end
		if robux and robux:IsA("GuiButton") then
			UIAnim.bindButton(robux)
			robux.Activated:Connect(function()
				-- bindButton forces Active back on at the first hover, so an owned ability is refused
				-- here rather than by the Active false paintCard writes.
				if GarageData.owns("Abilities", offer.abilityId) then
					return
				end
				Telemetry.step("Purchase", "ItemViewed", { itemId = offer.abilityId })
				UiSound.play(UiSound.TICK, 0.3, 1.35)
				Monetization:PromptCatalog("Abilities", offer.abilityId)
			end)
		end
		card.Parent = scroll
		cards[offer.abilityId] = card
	end
	builtOn = signature(entries)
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

-- ONE description size for the whole wall. TextScaled sizes each card to its OWN string, so a
-- one-line ability sat half again as big as a three-line one and the column read as ransom-note text.
-- The size is the largest at which EVERY description still fits its box, and the engine is what
-- measures it (TextFits, which is answered by the renderer a frame after the write) -- wrapping does
-- not follow character counts, so a guess from string length is wrong on exactly the long ones.
local DESC_MIN, DESC_MAX = 8, 42
local fitToken = 0

local function descLabels(): { TextLabel }
	local labels: { TextLabel } = {}
	for _, card in cards do
		local body = card:FindFirstChild("Body")
		local shadow = body and body:FindFirstChild("Desc[Shadow]")
		if shadow and shadow:IsA("TextLabel") then
			table.insert(labels, shadow)
			-- Both halves, at the same size: the twin only reads as a shadow while it wears the same
			-- metrics as its text.
			local inner = shadow:FindFirstChild("Desc[Text]")
			if inner and inner:IsA("TextLabel") then
				table.insert(labels, inner)
			end
		end
	end
	return labels
end

local function fitDescriptions()
	local labels = descLabels()
	-- A closed panel measures nothing (every box is zero-sized and NOTHING fits), which would drive the
	-- search to its floor and leave the wall in 8pt when it opened.
	if #labels == 0 or labels[1].AbsoluteSize.Y <= 0 then
		return
	end
	fitToken += 1
	local token = fitToken
	task.spawn(function()
		for _, label in labels do
			label.TextScaled = false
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
	end)
end

-- Rebuilt only when the wall itself changed (see `signature`); a purchase merely flips this player's
-- OWNED overlay, and re-cloning the whole catalogue for that would throw away the scroll position.
local function render()
	if not panel then
		return
	end
	local fresh = displayOrder(catalogue())
	if builtOn ~= signature(fresh) or #entries == 0 then
		build(fresh)
	end
	for _, offer in entries do
		paintCard(offer)
	end
	paintTimer()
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
	if not (list and list:IsA("ScrollingFrame")) then
		warn("[StockShop] layout incomplete (ContentHolder.ScrollingFrame); the stock shop is disabled")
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
		warn("[StockShop] no Unit<Tier> card in ContentHolder.ScrollingFrame; the stock shop is disabled")
		panel = nil
		return
	end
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
		roots = { panel :: GuiObject },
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
			Notice.fail(REFUSAL[reason] or `Purchase failed ({tostring(reason)})`)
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
