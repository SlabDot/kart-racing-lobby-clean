--!strict
--@title: ShopHourly
--[[@description:
	The Hourly section of the shop: two authored rows of five cards -- paid skins and abilities on top,
	sprays below -- over a countdown and a paid "Refresh Now".

	Bound by ExclusiveShopController; not a lifecycle module. The shelf is the server's
	(HourlyShopService); nothing here decides what is on sale, only how it reads.

	Two currencies share one row. A skin is a dashboard product and prompts through Monetization; an
	ability or a spray is Volts and goes over the buy remote. The card says which by what its price
	wears -- Robux rides its own inline glyph, Volts wears the Volt mark.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage.Config
local NoticeConfig = require(Config.NoticeConfig)
local CatalogKinds = require(Config.CatalogKinds)
local IconConfig = require(Config.IconConfig)
local HourlyShopConfig = require(Config.HourlyShopConfig)
local RarityConfig = require(Config.RarityConfig)
local KartConfigs = require(ReplicatedStorage.Scripts.Kart.Config.KartConfigs)
local Network = require(ReplicatedStorage.Scripts.Network)
local Log = require(ReplicatedStorage.Scripts.Log)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Money = require(SharedUI:WaitForChild("Money"))
local AbilityCard = require(SharedUI:WaitForChild("AbilityCard"))
local RarityPaint = require(SharedUI:WaitForChild("RarityPaint"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local RewardNotice = require(SharedUI:WaitForChild("RewardNotice"))
local Telemetry = require(SharedUI:WaitForChild("Telemetry"))
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local PrizeModel = require(Controllers:WaitForChild("Rewards"):WaitForChild("PrizeModel"))
local SprayPreview = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("SprayPreview"))
local DataController = require(Controllers:WaitForChild("DataController"))
local ShopAudio = require(script.Parent:WaitForChild("ShopAudio"))
local ShopGift = require(script.Parent:WaitForChild("ShopGift"))

local ShopHourly = {}

-- The authored rows, and which shelf each one paints. Named from the art rather than renamed in
-- Studio: the layout is the designer's, and a row this code cannot find is a shelf that silently
-- never binds.
local ROWS = {
	{ frame = "Kart Ability Skins", shelf = HourlyShopConfig.PAID },
	{ frame = "Kart Spray", shelf = HourlyShopConfig.SPRAYS },
}

-- What SprayPreview names the viewport it builds, so a card switching off a spray can clear it.
local SPRAY_VIEWPORT = "SprayViewport"
-- Spray cans are mounted on the first OPEN, not at bind: SprayPreview frames the can off the host's
-- AbsoluteSize, and the shop binds while the panel is hidden -- where every card measures zero and
-- every can would be framed against nothing. After that the row is laid out and repaints mount their
-- own, so this queue drains once and stays empty.
local pendingSprays: { { host: GuiObject, skinId: string } } = {}
local laidOut = false

-- Ambient motion on the buy plate: its ramp drifts, and nothing touches the price. Slower and shallower
-- than the wheels' chips -- there are ten of these on screen at once where the wheel shelf has six.
local PLATE_SHINE = { amount = 0.18, period = 3.6 }

local CARD_MOTION = { hover = 1.05, press = 0.95, wobble = 5 }
-- The Restock chip grows LESS than the cards do (1.05): it sits under the shelf next to that row, and a
-- second thing swelling as hard down there pulls the eye off the shelf every time the pointer crosses
-- it. Scale, not a rise -- the chip is its own hit surface, so lifting it would slide the target out
-- from under a pointer resting on its bottom edge and flicker enter/leave forever.
local REFRESH_MOTION = { hover = 1.04, press = 0.96, wobble = 0 }
-- The crossfade a turnover plays. `DEAL_STAGGER` is the gap between neighbouring cards, so the row
-- reads as a wave travelling along it rather than ten things blinking together; `DEAL_FADE` is how long
-- one card takes to go. Ten cards at 0.05 gives a ~0.5s sweep each way -- long enough to follow, short
-- enough that a player rerolling repeatedly isn't waiting on it.
local DEAL_STAGGER = 0.05
local DEAL_FADE = 0.16
-- The way back is slower and unstaggered: one shelf arriving, not ten cards.
local SHOW_FADE = 0.28

-- The server answers with a CODE. A player reading "not-for-volts" learns nothing, so each one gets a
-- sentence -- and anything unmapped falls through as the raw code rather than a blank toast, which is
-- what makes a new refusal visible instead of silent.
local REFUSALS = NoticeConfig.Reason.Hourly

type Card = {
	frame: GuiObject,
	name: TextLabel?,
	rarity: TextLabel?,
	icon: ImageLabel?,
	glyph: TextLabel?,
	price: TextLabel?,
	priceIcon: GuiObject?, -- the authored Volts mark; hidden when the price is Robux
	buy: GuiObject?, -- the whole buy chip, which an owned card hides
	kartChip: GuiObject?, -- "KartType": which kart a spray unlocks on. Absent on the skin cards.
	ownedPlate: GuiObject?, -- the authored "Owned" stamp that takes its place
	button: GuiButton?,
	glow: GuiObject?, -- the card's own halo, behind the body
	buyGlow: GuiObject?, -- the light on the buy plate, which is what hover drives
	buyPlate: UIGradient?, -- the plate's own green ramp, which the ambient shine slides
	gradients: { UIGradient },
	offer: any,
	owned: boolean,
}
type Row = { shelf: string, cards: { Card } }

local rows: { Row } = {}
local countdown: TextLabel? = nil
local refreshButton: GuiButton? = nil
local refreshPrice: TextLabel? = nil
local refreshIcon: GuiObject? = nil
local refreshRoot: GuiObject? = nil
local shelf: any = nil
local resetsAt = 0
local clockStop: (() -> ())? = nil
local bound = false

local function guiChildren(parent: Instance): { GuiObject }
	local out: { GuiObject } = {}
	for _, c in parent:GetChildren() do
		if c:IsA("GuiObject") then
			table.insert(out, c)
		end
	end
	return out
end

-- Whether the local player already has it. Read off the same owned-field the server writes, so an
-- OWNED card and a refused buy can never disagree.
-- `live` skips the server's stamp and re-reads the profile. The stamp is the truth when a shelf
-- ARRIVES; it is stale the moment something is bought, and a purchase is exactly when this gets asked
-- again -- so the flip has to be able to see past it.
local function ownsOffer(offer: any, live: boolean?): boolean
	-- Otherwise the SERVER'S answer wins. It stamps `owned` on every offer, and it is the same code
	-- that decides whether the buy lands -- so the card and the purchase can never disagree. Working it
	-- out here as well meant two implementations of one rule, and a spray is the hard case: it is held
	-- per kart, so whether a card is owned depends on the kart the server chose for it.
	if not live and type(offer.owned) == "boolean" then
		return offer.owned
	end
	local kind = CatalogKinds.Kinds[offer.kind]
	if not kind then
		return false
	end
	local owned = DataController:Get(kind.ownedField)
	if type(owned) ~= "table" then
		return false
	end
	-- A spray is owned PER KART, stored as "<kartId>:<skinId>" alongside the bare id that means the
	-- whole garage. So this offer counts as owned when the player has it outright, or has it on the
	-- one kart this card is selling it for -- matching KartShopService.ownsSkin, which is what the
	-- server checks when the buy lands. Comparing the bare id alone would read OWNED for a spray they
	-- hold on some other kart entirely.
	local scoped = if offer.kart then `{offer.kart}:{offer.id}` else nil
	for _, id in owned do
		if id == offer.id or (scoped and id == scoped) then
			return true
		end
	end
	return false
end

-- Hours only appear when there are any, so a one-hour shelf reads "42:07" rather than "00:42:07". The
-- hour arm exists at all because the reset period is a config knob, not a promise.
local function clockText(seconds: number): string
	local s = math.max(0, math.floor(seconds))
	if s >= 3600 then
		return string.format("%d:%02d:%02d", s // 3600, (s % 3600) // 60, s % 60)
	end
	return string.format("%02d:%02d", s // 60, s % 60)
end

-- Written every tick, but only once the shelf has said when it resets. `resetsAt` starts at 0, and
-- counting down to an epoch in 1970 shows 00:00 -- which reads as "the shelf just changed" instead of
-- "we haven't heard yet", so the authored text is left alone until the server answers.
local function paintClock()
	if countdown and resetsAt > 0 then
		local label = countdown :: TextLabel
		label.Text = clockText(resetsAt - os.time())
		-- Owned, not assumed. The label was shipped Visible = false and the clock spent the whole
		-- session correctly counting down inside a hidden label -- the text was right the entire time.
		-- Whatever state the art is saved in, the panel that fills a label is the thing that shows it.
		label.Visible = true
	end
end

-- WHICH KART a spray unlocks on. A shop spray is scoped to one kart, the same as one out of a crate,
-- so the card has to name it before you press -- "Studs" alone does not tell you what you are buying.
-- The chip is only on the spray cards, and only a spray offer carries a kart, so it hides on the rest.
local function paintKart(card: Card)
	local chip = card.kartChip
	if not chip then
		return
	end
	local kart = card.offer and card.offer.kart
	;(chip :: GuiObject).Visible = kart ~= nil
	if not kart then
		return
	end
	local desc = KartConfigs.descriptorOf(kart)
	local label = chip:FindFirstChild("Name")
	if label and label:IsA("TextLabel") then
		label.Text = if desc then desc.Name else kart
	end
	local icon = chip:FindFirstChild("Icon")
	if icon and icon:IsA("ImageLabel") and desc and desc.Image then
		icon.Image = desc.Image
	end
end

-- OWNING it is not a state that closes the card any more: the chip stays, and the second buy is a spare
-- TOKEN in the backpack to gift or sell. So the authored Owned plate stands down -- a stamp over a live
-- price chip is two answers -- and the TINT is what says you already have this one.
--
-- A TINT, not a fade: transparency makes the card look like it is on its way out or half-loaded, where
-- desaturating it reads as spent -- still there, still legible.
local OWNED_TINT = Color3.fromRGB(122, 123, 123)
local WHITE = Color3.new(1, 1, 1)

-- Robux only: a Volts price is a thing you buy for yourself out of your own balance, and the server
-- has no way to charge it to a gift.
local function giftable(offer: any): boolean
	return offer ~= nil and offer.volts <= 0
end

-- A SPRAY IS NOT A SPARE. An ability's second copy is a token to gift or trade, so those cards keep
-- selling forever -- but a paint unlocks PER KART and this card is selling it for one named kart, so
-- buying the one already on that kart pays for nothing. Those cards stop: the plate says Owned and the
-- chip goes with it. Gift mode is exempt, because then the card is about the recipient.
local function soldOut(card: Card): boolean
	return card.owned and card.offer ~= nil and card.offer.kind == "Paints" and not ShopGift.active()
end

local function paintOwned(card: Card)
	-- In gift mode the card answers about the ITEM, not about you: one you already own is still one you
	-- can send, and one priced in Volts is not sendable at any price.
	local gifting = ShopGift.active()
	local stamped = soldOut(card)
	if card.buy then
		(card.buy :: GuiObject).Visible = if gifting then giftable(card.offer) else not stamped
	end
	if card.ownedPlate then
		(card.ownedPlate :: GuiObject).Visible = stamped
	end
	-- ONLY what is actually spent goes grey. Everything but a spray sells forever -- the second copy is
	-- a spare token in the backpack, same as a wheel drop -- so greying an owned ability or skin told
	-- the player a card was done when it was still the thing to press.
	local tint = if stamped then OWNED_TINT else WHITE
	if card.icon then
		(card.icon :: ImageLabel).ImageColor3 = tint
	end
	-- A spray card's picture is a VIEWPORT, not the icon image, so tinting the ImageLabel behind it
	-- greys nothing. ViewportFrame has its own ImageColor3, which multiplies the whole rendered scene
	-- -- one property, and nothing has to remember each part's real colour to put it back.
	local viewport = card.icon and (card.icon :: Instance):FindFirstChild(SPRAY_VIEWPORT)
	if viewport and viewport:IsA("ViewportFrame") then
		viewport.ImageColor3 = tint
	end
end

-- The Volts mark is the AUTHORED Buy.Icon, shown or hidden -- not a badge parked beside the text. Robux
-- hides it and rides Roblox's own inline glyph instead, which is part of the string.
local function paintPrice(card: Card)
	local label = card.price
	if not label then
		return
	end
	local offer = card.offer
	local volts = offer ~= nil and offer.volts > 0
	if card.priceIcon then
		(card.priceIcon :: GuiObject).Visible = volts
	end
	if not offer then
		label.Text = "—"
	elseif volts then
		label.Text = Money.comma(offer.volts)
	else
		-- The storefront's price is what the prompt will actually charge; the offer carries
		-- PriceConfig's authored guess, which stands in only until the storefront lands.
		label.Text = Money.robux(Monetization.robuxFor(offer.kind, offer.id) or offer.robux)
	end
end

-- Subscribed at module scope, not in bind(): bind runs again on every rebind and a per-bind connection
-- would stack. A republish only moves the digits, so this repaints rather than rebuilds.
Monetization.onStorefront(function()
	for _, row in rows do
		for _, card in row.cards do
			paintPrice(card)
		end
	end
end)

-- Through the SHARED painter (RarityPaint), so a Legendary here is the same Legendary as on a garage
-- tile and in the ability bar: a dark body with the tier blooming through it, the ramp on the rim and
-- the gloss, and the tier word scrolling its ramp. This card used to take RarityConfig.tierRamp
-- straight, which put the palette at full brightness on the body and made the shelf the one surface
-- where a tier looked louder than everywhere else.
--
-- The roles are pinned rather than name-resolved for the rim, because `Outline` also has to reach the
-- stroke nested inside it; body and gloss the painter finds on its own.
--
-- Rotation included, which is what makes the plate behind a shelf card the SAME plate as the in-race
-- ability card: the art shipped the body at 74 and the rim at 55, so a Legendary here raked two ways
-- and neither of them the way the card the player already knows does.
local function paintTier(card: Card, rarity: string)
	card.gradients = RarityPaint.card(card.frame, rarity, {
		rim = card.frame:FindFirstChild("Outline") or {},
		rotation = RarityConfig.CARD_ROTATION,
		word = true,
	})
	-- The plate then takes the OUTLINE's ramp over the sheet's dark body. That body exists to sit UNDER a
	-- readable icon, which is the ability card's problem and not this card's -- its icon has a plate of
	-- its own -- and next to a tier-ramped outline it read as a second, duller tier. Not scrolled: the
	-- card's own shine already travels these gradients, and a cycle underneath it fights that.
	RarityPaint.ramp(card.frame:FindFirstChild("Background"), rarity, {
		rotation = RarityConfig.CARD_ROTATION,
		scroll = false,
	})
end

-- `fading` means a crossfade owns this card's transparency right now, so the resting alpha is left to
-- the wave rather than written here -- two writers on one transparency park it wherever they collide.
local function paintCard(card: Card, offer: any, fading: boolean)
	card.offer = offer
	if not offer then
		-- A card is only HIDDEN once a shelf has actually arrived and turned out to be short. Before
		-- that it keeps whatever the art shipped: blanking the row while the server is still answering
		-- leaves the section empty with nothing to explain it, and if the answer never comes -- the
		-- service down, the remote missing -- the shelf is invisible rather than obviously unfinished.
		card.frame.Visible = shelf == nil
		return
	end
	card.frame.Visible = true
	card.owned = ownsOffer(offer)

	local look = CatalogKinds.look({ kind = offer.kind, id = offer.id })
	if card.name then
		card.name.Text = look.name -- sprays carry their noun from CatalogKinds.look now
	end
	if card.rarity then
		card.rarity.Text = offer.rarity
	end
	if card.icon then
		local icon = card.icon :: ImageLabel
		local can = icon:FindFirstChild(SPRAY_VIEWPORT)
		if offer.kind == "Paints" then
			-- A spray is SOLD as a can. Its Pattern is the tiling wrap meant to be seen stretched over a
			-- kart panel, so at card size it reads as anonymous noise -- the can is the only picture of a
			-- spray that says which spray it is. Same viewport the garage tiles and the wheel pips show.
			icon.ImageTransparency = 1
			if card.glyph then
				(card.glyph :: TextLabel).Visible = false
			end
			-- Rebuilt only when the CAN would actually be different. mount() destroys its viewport and
			-- clones a fresh model, so calling it on every repaint made each spray card visibly blink
			-- for a purchase, a Volts tick, or the shop simply being reopened.
			if can and (card :: any).mountedSpray == offer.id then
				-- already showing this exact spray
			elseif laidOut then
				SprayPreview.mount(icon, offer.id)
				;(card :: any).mountedSpray = offer.id
			else
				table.insert(pendingSprays, { host = icon, skinId = offer.id })
				;(card :: any).mountedSpray = offer.id
			end
		else
			if can then
				can:Destroy()
			end
			;(card :: any).mountedSpray = nil
			local image = PrizeModel.icon({ kind = offer.kind, id = offer.id })
			icon.Image = image or ""
			icon.ImageTransparency = if image then 0 else 1
			if card.glyph then
				(card.glyph :: TextLabel).Text = look.icon or "❔"
				;(card.glyph :: TextLabel).Visible = image == nil
			end
		end
	end
	paintPrice(card)
	paintKart(card)
	paintOwned(card)
	paintTier(card, offer.rarity)

	if not fading then
		UIAnim.fadeTree(card.frame, 0, 0.12)
	end
end

-- Ambient motion is REBOUND after every paint, not started once when the panel opens. A gradient only
-- exists on a card once that card has been given an offer, and the shelf arrives from the server after
-- the shop is already on screen -- so a shine started at open found `gradients` empty on every card and
-- silently animated nothing. Anything that repaints has to re-bind, because the ramps it was holding
-- belong to a shelf that is gone.
local motionStops: { () -> () } = {}
local active = false

local function stopMotion()
	for _, stop in motionStops do
		stop()
	end
	table.clear(motionStops)
end

local function restartMotion()
	if not active then
		return
	end
	stopMotion()
	-- Phased on a running index across BOTH rows, not per row: two rows staggered identically shimmer
	-- in lockstep down the columns, which reads as the whole grid pulsing rather than as light moving.
	local seat = 0
	for _, row in rows do
		for _, card in row.cards do
			seat += 1
			local phase = AbilityCard.phaseFor(seat)
			if #card.gradients > 0 then
				-- The card carries a TIER, so it takes the rarity scroll -- unphased, on the shared clock,
				-- like every other tier art in the game. Only the buy plate below keeps the offset slide.
				table.insert(motionStops, UIAnim.scroll(card.gradients))
			end
			-- The buy plate gets its own light, on its OWN ramp -- the green that says "buy" is not the
			-- tier and must not drift with it.
			--
			-- Owned or not, the chip is live and takes the same light: the card is still something to press.
			do
				local plate = card.buyPlate
				if plate then
					local opts = table.clone(PLATE_SHINE) :: any
					opts.phase = phase
					table.insert(motionStops, UIAnim.shine({ plate :: UIGradient }, opts))
				end
				-- Nothing on the price itself -- see the wheels' chips: a band crossing a number reads as
				-- the text glitching, not as light. The plate above carries it.
			end
		end
	end
	-- The Restock chip carries no idle at all now. Its icon and price sit under a UIListLayout INSIDE
	-- the button, so anything that scales reflows it; and the streak that used to cross its price is
	-- the same text-glitch look the cards' prices just lost. It reacts on press and otherwise sits.
end

-- Every card on the shelf, in the order the wave travels: along the paid row, then along the sprays.
local function seats(): { Card }
	local out: { Card } = {}
	for _, row in rows do
		for _, card in row.cards do
			table.insert(out, card)
		end
	end
	return out
end

local function writeCards(fading: boolean)
	for _, row in rows do
		local list = if shelf then shelf[if row.shelf == HourlyShopConfig.SPRAYS then "sprays" else "paid"] else nil
		for i, card in row.cards do
			paintCard(card, if list then list[i] else nil, fading)
		end
	end
	if refreshPrice and shelf then
		-- Just the number: the Restock chip carries its own authored Volts icon beside the label.
		(refreshPrice :: TextLabel).Text = Money.comma(shelf.rerollCost)
	end
end

-- A shelf turning over is a CROSSFADE, not a re-entrance: the row dims away in a wave, the contents
-- change while nobody can see them, and the wave comes back. Nothing moves and nothing scales -- these
-- cards sit under a UIListLayout, so anything that changes their size reflows the row and the whole
-- shelf shivers. The old version swapped the contents FIRST and then animated, which is why a refresh
-- read as ten cards jumping rather than as a shelf changing.
--
-- `dealToken` is what makes a second reroll mid-wave safe: the tail of an abandoned wave sees a token
-- that has moved on and stops, instead of painting stale offers over the new ones.
local dealToken = 0

-- What the row is showing, as one string. A shelf is a pure function of the cycle, so re-opening the
-- shop inside the same hour hands back exactly what was there before -- and dealing it in again made
-- the shop look like it re-rolled itself every time it was opened, which is what "the hourly keeps
-- changing" actually was. The kart is in the key because a spray card is only the same card if it is
-- still for the same kart.
local lastSignature: string? = nil

local function signatureOf(payload: any): string
	if type(payload) ~= "table" then
		return ""
	end
	local parts = {}
	for _, key in { "paid", "sprays" } do
		for _, offer in payload[key] or {} do
			table.insert(parts, `{offer.kind}:{offer.id}:{offer.kart or "-"}`)
		end
		table.insert(parts, "|")
	end
	return table.concat(parts, ",")
end

local function paintShelf(deal: boolean)
	if not deal then
		writeCards(false)
		restartMotion() -- new ramps on the cards; the old loops were holding the previous shelf's
		return
	end
	dealToken += 1
	local token = dealToken
	local cards = seats()
	for i, card in cards do
		task.delay((i - 1) * DEAL_STAGGER, function()
			if dealToken == token and card.frame.Parent then
				UIAnim.fadeTree(card.frame, 1, DEAL_FADE)
			end
		end)
	end
	task.delay((#cards - 1) * DEAL_STAGGER + DEAL_FADE, function()
		if dealToken ~= token then
			return
		end
		writeCards(true)
		-- Out in a wave, back ALL AT ONCE and slower. A staggered return reads as the row being dealt a
		-- card at a time -- ten separate arrivals, the last one landing half a second after you have
		-- already started reading the first. The shelf is one thing, so it comes back as one thing; the
		-- wave on the way out is what carries the sense of it turning over.
		for _, card in cards do
			if card.frame.Parent then
				UIAnim.fadeTree(card.frame, 0, SHOW_FADE)
			end
		end
		-- The ramps only exist once the new contents are painted, so the shimmer is re-bound to them
		-- here rather than left pointing at the gradients of a shelf that is gone.
		restartMotion()
	end)
end

-- The payoff for a paid refresh, played only once the SERVER has taken the Volts.
--
-- The BUTTON barely moves. What the player bought is a new shelf, so the shelf is what performs -- the
-- cards deal back in off the HourlyShelfUpdate that follows. A spinning icon over a button that has
-- already done its job draws the eye to the wrong half of the screen and outlasts the thing it is
-- announcing.
local function playRefresh()
	ShopAudio.restocked()
	if refreshRoot then
		UIAnim.punch(refreshRoot :: GuiObject, 1.04)
	end
end

-- A buy changes ONE card, so one card is what moves. The shelf still holds the same five things --
-- re-sending it would crossfade the whole row to report a single purchase, which reads as the shelf
-- having rerolled itself for free.
--
-- The card is stamped from the reply rather than from the owned-field replicating back: the reply is
-- the moment the player's press was answered, and waiting on a round trip through DataController puts
-- an unexplained pause between the click and the word OWNED.
local OWNED_POP = 1.08

-- Flip ONE card to owned and celebrate it. Split from the loops below so both routes in -- the Volts
-- reply and the owned-list replicating after a Robux purchase -- land on the same animation.
local function celebrateOwned(card: Card)
	card.owned = true
	if card.offer then
		card.offer.owned = true -- keep the stamp honest, or the next repaint undoes this
	end
	paintOwned(card)
	UIAnim.punch(card.frame, OWNED_POP)
	UIAnim.flash(card.frame, RarityConfig.color(card.offer.rarity))
	-- Both routes in land here -- the Volts reply and the owned-list replicating after a Robux buy --
	-- so the buy chime is fired once, at the moment the card actually flips.
	ShopAudio.bought()
	restartMotion() -- an owned card animates differently; the loops were bound to the live one
end

local function offerById(id: string)
	for _, row in rows do
		for _, card in row.cards do
			if card.offer and card.offer.id == id then
				return card.offer
			end
		end
	end
	return nil
end

local function markOwned(id: string)
	for _, row in rows do
		for _, card in row.cards do
			if card.offer and card.offer.id == id and not card.owned then
				celebrateOwned(card)
				return
			end
		end
	end
end

-- What the MODE changes, and only that: which chip is live and what it says. The shelf itself is the
-- same either way, so this repaints rather than rebuilding it.
function ShopHourly.repaintOffers()
	for _, row in rows do
		for _, card in row.cards do
			paintOwned(card)
			paintPrice(card)
		end
	end
end

-- Re-ask the profile for every card. The Volts buy answers on its own remote, but a ROBUX one is a
-- dashboard product: the server grants it and the owned-list simply replicates back, with nothing to
-- tell this panel it happened. Without this a skin bought for Robux kept its buy chip until the shop
-- was closed and reopened.
function ShopHourly.refreshOwned()
	for _, row in rows do
		for _, card in row.cards do
			if card.offer and not card.owned and ownsOffer(card.offer, true) then
				celebrateOwned(card)
			end
		end
	end
end

local function pressCard(card: Card)
	local offer = card.offer
	if not offer then
		return
	end
	UIAnim.punch(card.frame, 1.08)
	UiSound.play(UiSound.TICK, 0.45, 1.6)
	local giftTo = ShopGift.to()
	if giftTo then
		if not giftable(offer) then
			return -- the chip is already hidden; this is the frame before that paint lands
		end
		Telemetry.step("Purchase", "ItemViewed", { itemId = offer.id })
		-- Whether they can receive it (already owns it, not for sale) is the server's answer and it
		-- words that refusal itself.
		Monetization:GiftCatalog(giftTo.userId, offer.kind, offer.id)
		return
	end
	-- A spray on a kart that already wears it is not for sale at any price (soldOut). Owning anything
	-- ELSE is not a refusal in either currency: the second copy is a spare token, which is what the
	-- prompt gate already allows (Catalog.canBuy `spareOk`) and what the receipt mints. Refusing the
	-- Robux half here is what made an owned ability unbuyable while the Volts one beside it sold.
	if soldOut(card) then
		return Notice.ok(NoticeConfig.fill(NoticeConfig.Say.AlreadyOwn, { name = CatalogKinds.look({ kind = offer.kind, id = offer.id }).name }), {
			icon = PrizeModel.icon({ kind = offer.kind, id = offer.id }) or IconConfig.SHOP,
		})
	end
	if offer.volts > 0 then
		Network:FireServer("HourlyBuyRequest", (card :: any).row, (card :: any).slot)
		return
	end
	-- Robux: a dashboard product, prompted straight rather than round-tripped through a remote that
	-- could only tell the client to prompt it anyway.
	Telemetry.step("Purchase", "ItemViewed", { itemId = offer.id })
	Monetization:PromptCatalog(offer.kind, offer.id)
end

-- Pressing the tile SHOWS you the thing: the garage opens on it, stripped to its name, tier and
-- description (KartShowcaseController.PreviewItem). Buying stayed on the chip, which is why the chip is
-- lifted back above the card overlay below.
local function previewCard(card: Card)
	local offer = card.offer
	if not offer then
		return
	end
	local _, parentId = HourlyShopConfig.parentOf({ kind = offer.kind, id = offer.id } :: any)
	-- A spray's kart comes off the OFFER (it is sold per kart); anything else goes on the parent the
	-- config names. Neither is required -- the garage falls back to whatever kart is focused.
	local parent = if offer.kind == "Paints" then (offer.kart or parentId) else parentId
	Telemetry.step("Purchase", "ItemViewed", { itemId = offer.id })
	-- Lazy, the same way the garage reaches the shop: its controller pulls in GarageActions, which opens
	-- this panel, so a top-level require here would close the loop.
	local Showcase = require(Controllers:WaitForChild("Lobby"):WaitForChild("Garage"):WaitForChild("KartShowcaseController"))
	Showcase.PreviewItem(offer.kind, offer.id, parent)
end

local function bindCard(frame: GuiObject, rowShelf: string, slot: number): Card
	local buy = frame:FindFirstChild("Buy")
	local icon = frame:FindFirstChild("Icon")
	-- THE WHOLE CARD IS THE BUTTON, as it is on the bundles. A card is one offer told over the entire
	-- tile — the art, the name, the rarity — so pointing anywhere on it and getting nothing back reads
	-- as a dead tile. The overlay carries the PREVIEW; the chip is lifted back over it below and keeps
	-- the purchase, which is the one press on a card that spends money.
	-- An OWNED card still answers (its chip is hidden — see paint): pressing it previews what you own.
	local hit = UIAnim.cardHit(frame)
	local plate = buy and (buy:FindFirstChild("Background", true) or buy)
	local card: Card = {
		frame = frame,
		glow = frame:FindFirstChild("Glow") :: GuiObject?,
		name = frame:FindFirstChild("Name") :: TextLabel?,
		rarity = frame:FindFirstChild("Rarity") :: TextLabel?,
		icon = icon :: ImageLabel?,
		glyph = icon and icon:FindFirstChild("Glyph") :: TextLabel?,
		buy = buy :: GuiObject?,
		kartChip = frame:FindFirstChild("KartType") :: GuiObject?,
		ownedPlate = frame:FindFirstChild("Owned") :: GuiObject?,
		price = buy and buy:FindFirstChild("Price") :: TextLabel?,
		priceIcon = buy and buy:FindFirstChild("Icon") :: GuiObject?,
		button = hit :: GuiButton?,
		buyGlow = buy and buy:FindFirstChild("Glow", true) :: GuiObject?,
		buyPlate = plate and plate:FindFirstChildOfClass("UIGradient") or nil,
		gradients = {},
		offer = nil,
		owned = false,
	} :: any
	;(card :: any).row = rowShelf
	;(card :: any).slot = slot

	-- Everything the card owns reacts at once, the way a bundle does: the tile scales, the chip pops with
	-- it, and any glow it ships flares — the chip's, and the card-level halo where the art has one.
	local lights: { GuiObject } = {}
	if card.glow then
		table.insert(lights, card.glow)
	end
	if card.buyGlow then
		table.insert(lights, card.buyGlow)
	end
	UIAnim.bindButton(hit, {
		target = frame,
		hover = CARD_MOTION.hover,
		press = CARD_MOTION.press,
		wobble = CARD_MOTION.wobble,
		card = card.buy,
		lights = if #lights > 0 then lights else nil,
	})
	hit.Activated:Connect(function()
		previewCard(card)
	end)
	-- The overlay above covers every authored descendant, the chip included, so the chip has to be
	-- lifted back over it or the only thing a card could do would be preview.
	if buy and buy:IsA("GuiButton") then
		buy.ZIndex = hit.ZIndex + 1
		buy.Active = true
		UIAnim.bindButton(buy, { press = CARD_MOTION.press })
		buy.Activated:Connect(function()
			pressCard(card)
		end)
	end
	if not buy then
		-- Said out loud, because the failure is quiet otherwise: the card is still pressable, but there
		-- is nowhere to draw what it costs.
		warn(`[ShopHourly] {frame:GetFullName()} has no Buy chip; that card shows no price`)
	end
	return card
end

function ShopHourly.bind(section: GuiObject)
	table.clear(rows)
	table.clear(pendingSprays)
	laidOut = false
	-- The cards are rebuilt from here, so nothing is mounted and nothing is painted: both caches have
	-- to forget, or the first paint after a rebind would skip work the fresh cards still need.
	lastSignature = nil
	local main = section:FindFirstChild("Main")
	if not main then
		warn("[ShopHourly] the Hourly section has no Main; the shelf will not bind")
		return
	end
	for _, spec in ROWS do
		local frame = main:FindFirstChild(spec.frame)
		if not frame then
			warn(`[ShopHourly] row "{spec.frame}" is missing from the art; that shelf stays empty`)
			continue
		end
		local cards: { Card } = {}
		for slot, child in guiChildren(frame) do
			table.insert(cards, bindCard(child, spec.shelf, slot))
		end
		table.insert(rows, { shelf = spec.shelf, cards = cards })
	end

	local timer = section:FindFirstChild("Timer")
	countdown = timer and timer:FindFirstChild("Countdown") :: TextLabel?
	refreshRoot = section:FindFirstChild("RefreshNow") :: GuiObject?
	local restock = refreshRoot and refreshRoot:FindFirstChild("Restock")
	if restock then
		refreshButton = restock :: GuiButton
		refreshPrice = restock:FindFirstChild("Price") :: TextLabel?
		refreshIcon = restock:FindFirstChild("Icon") :: GuiObject?
		UIAnim.bindButton(refreshButton :: GuiButton, {
			target = restock :: GuiObject,
			hover = REFRESH_MOTION.hover,
			press = REFRESH_MOTION.press,
			wobble = REFRESH_MOTION.wobble,
			lift = REFRESH_MOTION.lift,
		})
		;(refreshButton :: GuiButton).Activated:Connect(function()
			-- The press reacts immediately and the SHELF reacts when the server answers. Splitting them
			-- is what stops a refused reroll (not enough Volts) from having already played the payoff.
			UIAnim.punch(restock :: GuiObject, 1.06)
			UiSound.play(UiSound.TICK, 0.5, 1.4)
			Network:FireServer("HourlyRerollRequest")
		end)
	end

	if not bound then
		bound = true
		Network.onClient("HourlyShelfUpdate", function(payload)
			local changed = signatureOf(payload) ~= lastSignature
			shelf = payload
			lastSignature = signatureOf(payload)
			resetsAt = payload.resetsAt
			paintClock() -- straight away: the cycle boundary is the one tick the clock must not miss
			paintShelf(changed)
		end)
		Network.onClient("HourlyShopResult", function(ok, action, id, reason)
			if ok then
				if action == "reroll" then
					playRefresh()
				elseif action == "buy" then
					-- The KIND comes off the shelf rather than the reply: this remote answers with an id
					-- alone, and the same id can be a spray on one shelf and a skin on another.
					local offer = offerById(id)
					if reason == "token" then
						-- A SECOND copy is a spare in the backpack, not a card flipping to owned: say where
						-- it went, or the buy reads as having done nothing.
						Notice.ok(NoticeConfig.fill(NoticeConfig.Say.SpareStored, {
							item = if offer then CatalogKinds.look({ kind = offer.kind, id = offer.id }).name else id,
						}), { icon = IconConfig.BACKPACK })
						ShopAudio.bought()
					else
						markOwned(id)
						if offer then
							RewardNotice.granted({ { kind = offer.kind, id = offer.id, kart = offer.kart } })
						end
					end
				end
				return
			end
			-- The server logs the same refusal with its own detail; this is the client half, so a
			-- refusal is visible from either end without having to reproduce it.
			Log.print(`[ShopHourly] {action} refused: {reason} ({id ~= "" and id or "no item"})`)
			ShopAudio.denied()
			if action == "reroll" then
				-- The button squashes rather than swells: a rejected press has to read differently from
				-- an accepted one, and the toast alone arrives after the eye has left the button.
				if refreshRoot then
					UIAnim.punch(refreshRoot :: GuiObject, 0.94)
				end
				if reason == "not-enough-volts" then
					return RewardNotice.shortOnVolts(shelf and shelf.rerollCost)
				end
				return Notice.fail(REFUSALS[reason] or NoticeConfig.Text.CantRefresh, { icon = IconConfig.SHOP })
			end
			if reason == "not-enough-volts" then
				local priced = offerById(id)
				return RewardNotice.shortOnVolts(priced and priced.volts)
			end
			local refused = offerById(id)
			Notice.fail(REFUSALS[reason] or NoticeConfig.Text.CantBuy, {
				icon = (refused and PrizeModel.icon({ kind = refused.kind, id = refused.id })) or IconConfig.SHOP,
			})
		end)
	end
	paintShelf(false)
end

-- Called once the section is on screen and laid out, so the queued cans can be framed against a card
-- that actually has a size. mount() replaces its own viewport, so a second open re-frames rather than
-- stacking another set.
function ShopHourly.mountSprays()
	laidOut = true
	for _, pending in pendingSprays do
		if pending.host.Parent then
			SprayPreview.mount(pending.host, pending.skinId)
		end
	end
	table.clear(pendingSprays)
end

-- Asked for on OPEN rather than at bind: the shelf is per player and can have moved on while the shop
-- was closed, and a stale row is worse than a blank one for the frame it takes to answer.
function ShopHourly.refresh()
	task.spawn(function()
		-- The one call that fails LOUDLY when the service is not up: silence here leaves the section
		-- sitting on its authored placeholder cards with nothing said about why.
		local ok, answer = Network.invoke("HourlyShelf")
		if not ok then
			warn(`[ShopHourly] the shelf did not answer ({answer}); HourlyShopService may not be running`)
			return
		end
		if type(answer) == "table" then
			-- Dealt only when it is genuinely a different shelf. Re-opening the shop inside the same
			-- hour is the common case, and animating a turnover that did not happen is what made the
			-- rotation look broken.
			local changed = signatureOf(answer) ~= lastSignature
			shelf = answer
			lastSignature = signatureOf(answer)
			resetsAt = answer.resetsAt
			paintClock()
			paintShelf(changed)
		end
	end)
end

-- The countdown and the card shimmer, held to the frames the section is on screen. Same contract as
-- ShopWheels.setActive: safe to call twice with the same state.
function ShopHourly.setActive(on: boolean)
	active = on
	stopMotion()
	if clockStop then
		clockStop()
		clockStop = nil
	end
	if not on then
		return
	end
	restartMotion()

	local alive = true
	task.spawn(function()
		while alive do
			paintClock()
			task.wait(1)
		end
	end)
	clockStop = function()
		alive = false
	end
end

return ShopHourly
