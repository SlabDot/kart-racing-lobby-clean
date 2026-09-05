--!nonstrict
--@title: GarageRefresh
--[[@description:
	Paints the garage HUD from GarageState: the right-hand info panel (kart / ability / locked-skin BUY
	views), the level card, the CTA cluster, and the rail + chooser highlighting. `refresh` is the single
	entry point every interaction calls after mutating state.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Controllers = script:FindFirstAncestor("Controllers")
local AbilityConfigs = require(Shared.Abilities)
local AbilityShopConfig = require(Config.AbilityShopConfig)
local AbilitySkinConfig = require(Config.AbilitySkinConfig)
local KartShopConfig = require(Config.KartShopConfig)
local ShopConfig = require(Config.ShopConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local IconConfig = require(Config.IconConfig)
local RarityConfig = require(Config.RarityConfig)
local StockText = require(Config.StockText)
local PriceConfig = require(Config.PriceConfig)
local Progression = require(Config.Progression)
local Rewards = require(Config.Rewards)
local DataController = require(Controllers.DataController)
local Monetization = require(Controllers:WaitForChild("Monetization"):WaitForChild("MonetizationController"))
local IconBadge = require(Controllers:WaitForChild("Shared"):WaitForChild("IconBadge"))
local RarityText = require(Controllers:WaitForChild("Shared"):WaitForChild("RarityText"))
local Money = require(Controllers:WaitForChild("Shared"):WaitForChild("Money"))
local StateArt = require(Controllers:WaitForChild("Shared"):WaitForChild("StateArt"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local NewBadge = require(Controllers:WaitForChild("Shared"):WaitForChild("NewBadge"))
local AbilityPreviews = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityPreviews"))
local LimitedStock = require(Controllers:WaitForChild("Shared"):WaitForChild("LimitedStock"))
local CurrencyHud = require(Controllers:WaitForChild("Lobby"):WaitForChild("Hud"):WaitForChild("CurrencyHudController"))
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local Data = require(script.Parent:WaitForChild("GarageData"))
local AbilitySkins = require(script.Parent:WaitForChild("GarageAbilitySkins"))
local GarageAudio = require(script.Parent:WaitForChild("GarageAudio"))
local GarageFocus = require(script.Parent:WaitForChild("GarageFocus"))
local GarageHud = require(script.Parent:WaitForChild("GarageHud"))
local GarageShowroom = require(script.Parent:WaitForChild("GarageShowroom"))
local SprayPreview = require(script.Parent:WaitForChild("SprayPreview"))
local GarageStock = require(script.Parent:WaitForChild("GarageStock"))
local GarageNew = require(script.Parent:WaitForChild("GarageNew"))
local GarageNewMap = require(script.Parent:WaitForChild("GarageNewMap"))
local S = require(script.Parent:WaitForChild("GarageState"))

local Sel = Cfg.TileIcon
local setDual = GarageHud.setDual

local GarageRefresh = {}

-- What the buy button reads when the item is not sold here. It names the DESTINATION rather than the
-- action ("Buy" over a button that opens another screen is a lie about what the press does).
-- What a locked item's one button says when the answer is "somewhere else in the shop". Plain words,
-- no mark: this button sits under a price everywhere else, and an icon here made it read as a currency.
local WHEELS_CTA = "Buy Wheel"
local BUNDLE_CTA = "Buy Bundle"
-- ...and when the answer is "not yet". A skin needs the thing it goes on, and it needs to be on
-- today's shelf; each says which, because "can't buy" on its own tells the player nothing to do.
local NEEDS_KART_CTA = "Buy Kart"
local NEEDS_ABILITY_CTA = "Buy Power"
-- A kart or ability SKIN off today's shelf. Both are one of a rotating few sold from the same shop, so
-- the button is the door to it — under the shop's own mark, which is what makes "Shop" read as a place
-- rather than a verb. A whole kart or ability comes back on its own rotation and reads noStock instead.
local SHOP_CTA = "Shop"

-- The buy plate carries TWO authored labels: Title is the PRICE, GarageInStock the WORD -- the same
-- split the stock shop's cards make between a price chip and their OwnedText. Each is styled for what
-- it holds, so a word CTA no longer has to resize the price label to fit letters into a plate authored
-- around four digits and a currency mark.
-- The space between the words is still made unbreakable. The label ships TextWrapped, which a two-word
-- CTA takes as licence to break onto a second line -- and TextScaled then sizes the text to fit BOTH
-- lines, so a two-word CTA came out half the height of the price it replaced.
local NBSP = utf8.char(0xA0)

local function buyLabel(name: string): TextLabel?
	local label = S.buyWidget and S.buyWidget:FindFirstChild(name)
	return if label and label:IsA("TextLabel") then label else nil
end

-- Falls back to the price label on art that ships no word twin, rather than leaving the plate blank.
-- `icon` marks the CTAs that LEAVE the garage; the ones that buy here stay bare, or the mark reads as
-- part of the price.
local function setWordCta(text: string, icon: string?)
	local price, word = buyLabel("Title"), buyLabel("GarageInStock")
	local target = word or price
	if not target then
		return
	end
	if word and price then
		price.Visible = false
	end
	target.Visible = true
	IconBadge.prefix(target, icon, nil, (string.gsub(text, " ", NBSP)))
end

-- Volts prices wear the real currency mark, the same art the shop cards and the lobby pill use, and
-- it trails the number the way the win card's rows read: the amount first, then what it is in.
local function setVolts(label: TextLabel?, amount: number)
	IconBadge.suffix(label, IconConfig.VOLTS, IconConfig.VOLTS_GLYPH, tostring(amount))
end

local function setBuyPrice(amount: number)
	local word = buyLabel("GarageInStock")
	if word then
		word.Visible = false
	end
	local price = buyLabel("Title")
	if price then
		price.Visible = true
		setVolts(price, amount)
	end
end

-- Tile art for a kart. `desc.Icon` is an EMOJI glyph ("🚗"), never an asset — passing it as the
-- image made IconBadge set label.Image = "🚗", so the slot rendered blank. Order: the equipped model
-- skin's icon, then the kart's own Image, else borrow an icon off one of its skins (most karts have a
-- rendered skin but no art of their own), else nil so the slot keeps the template's authored art.
function GarageRefresh.kartTileImage(desc): string?
	-- An equipped skin re-arts the kart, the same way GarageAbilitySkins.displayFor re-arts an
	-- ability: the roster shows what you actually race with, not the stock look.
	local equippedSkin = Data.equippedModelSkinOf(desc.Id)
	if equippedSkin ~= "" and equippedSkin ~= "Default" then
		local skin = KartSkinConfig.skinById(desc.Id, equippedSkin)
		if skin and type(skin.Icon) == "string" and #skin.Icon > 0 then
			return skin.Icon
		end
	end
	if type(desc.Image) == "string" and #desc.Image > 0 then
		return desc.Image
	end
	local userId = game:GetService("Players").LocalPlayer.UserId
	for _, s in KartSkinConfig.skinsFor(desc.Id) do
		-- Skip a personal skin you have no claim on: borrowing its icon would put a dev's kart on
		-- the tile of anyone who hasn't won it.
		if type(s.Icon) == "string" and #s.Icon > 0
			and (KartSkinConfig.isInnate(s, userId) or Data.ownsModelSkin(s.Id)) then
			return s.Icon
		end
	end
	return nil
end

-- One place to apply an item's accent, so the icon rim and the panel behind it can never disagree.
-- The panel BG is an authored image with no gradient, so it is TINTED (ImageColor3 multiplies) rather
-- than recoloured -- lerped from white so the art keeps its shading and only picks up the hue.
local function setAccent(color: Color3)
	if S.cardGlow then
		S.cardGlow.Color = color
	end
	if S.infoBg then
		S.infoBg.ImageColor3 = Color3.new(1, 1, 1):Lerp(color, 0.3)
	end
end

-- The rarity line wears its TIER'S GRADIENT, not a flat colour -- the same authored ramp the action
-- feed puts on the ability it names. The label ships one baked gold gradient, which multiplied every
-- TextColor3 written under it, so a Rare kart and a Legendary one both read gold.
--
-- And it MOVES: the colours travel through the ramp (UIAnim.shine), the same light the ability cards
-- and the stock shelf wear, so the tier reads as lit rather than printed.
local rarityShine: (() -> ())? = nil
local shineKey: string? = nil

-- Restarted only when the tier CHANGES -- a new tier is a new ramp to travel, and the key is what keeps
-- refresh() (which runs on every single interaction) from capturing a mid-scroll frame as the resting
-- colour on every click.
local function lightRarity(key: string)
	local label = S.rarityText
	if not label or shineKey == key then
		return
	end
	shineKey = key
	if rarityShine then
		rarityShine()
	end
	local gradient = label:FindFirstChildOfClass("UIGradient")
	rarityShine = if gradient then UIAnim.scroll({ gradient }) else nil
end

local function setRarityTier(rarity: string?)
	RarityText.paint(S.rarityText, rarity)
	lightRarity(rarity or "")
end

-- For a line naming something with no tier: a locked item, or a paint whose colour is the product.
local function setRarityAccent(color: Color3)
	RarityText.tint(S.rarityText, color)
	lightRarity(color:ToHex())
end

-- Two-state authored art (Customize/Back, InStock/NoStock, Equip/Equipped) switches through
-- Shared/StateArt — see there for why the pair names are passed in per call.
-- The authored CTA cluster (Buttons.Buttons): BUY + BUY-ROBUX while an item is locked, EQUIP once it
-- is yours, PREVIEW where looking at it IS the action (an owned ability isn't equipped from here --
-- that's the loadout's job -- so previewing is all the garage can offer).
--
-- Every caller passes its OWN answer for owned/equipped: a kart, an ability, a paint and an ability
-- skin each read a different table, and re-deriving that here would be a second copy of four rules to
-- drift from. The stock readout rides along, because "In stock!" is a shelf answer and the shelf has
-- nothing to say about something you already own.
local function setCta(opts: {
	owned: boolean,
	equipped: boolean?,
	preview: boolean?,
	equip: boolean?,
	labelOn: string?, -- what the button reads once it IS on; skins say Unequip, karts say Equipped
	labelOff: string?,
	-- Which authored gradient each state wears. One rule everywhere: green is the button that DOES
	-- something (Equip), grey is the state that is already true (Equipped, Unequip). The gradients
	-- are named for those states, so the defaults are the rule and nothing needs to override them.
	artOn: string?,
	artOff: string?,
	-- What the Robux half of the buy pair would buy, as a PriceConfig kind + id. Absent (or with no
	-- developer product made for it) hides that button rather than offering a price nothing can charge.
	robux: { kind: string, id: string }?,
	-- The VOLTS price, written onto the buy button. Must be the number the server will actually charge:
	-- the button shipped with a placeholder title ("$249") that nothing overwrote, so every locked item
	-- advertised the same made-up price and a purchase the player could not afford was refused with no
	-- explanation on screen.
	volts: number?,
	-- This item is not on sale here at all -- it comes out of a Wheel. The buy pair collapses to ONE
	-- button naming that shelf, which is where the press goes (GarageActions.spraysToWheels).
	wheels: boolean?,
	-- ...unless it is BUNDLE content, which no wheel and no shelf will ever carry. That button names
	-- the bundle instead, because sending someone to the Wheels for the VIP spray is directions to a
	-- place it cannot be found.
	bundle: string?,
	-- Why this skin cannot be bought yet, from GarageStock.skinBlocked: "parent" (you don't own the
	-- kart or ability it goes on) or "stock" (the hourly shelf isn't carrying it today). Collapses the
	-- pair to one button saying what to do about it.
	blocked: GarageStock.SkinBlock?,
	-- This ability SKIN is not on today's shelf. Only the VOLTS half changes -- it stops being a price
	-- and becomes the trip to the shelf; the Robux button stays, because off-shelf items still sell for
	-- Robux (the same split the stock shop's cards make).
	offShelf: boolean?,
	-- Off the rotating kart / ability shelf. Same split as offShelf, but the Volts half states the
	-- refusal rather than naming a screen: the rotation brings these back on its own.
	noStock: boolean?,
	-- A locked SKIN or SPRAY, as a CatalogKinds kind + id. Skins are bought in the shop now, so the whole
	-- CTA collapses to the authored "Go to shop" button and the press works out which section carries
	-- this one (GarageActions.toShop). Karts and abilities never pass it -- they are still sold here.
	shop: { kind: string, id: string }?,
})
	local forSale = not opts.owned
	local toBundle = forSale and opts.bundle ~= nil
	-- A block outranks a price but not a bundle: bundle content is blocked for a reason no shelf can
	-- lift, so naming the shelf over it would send the player somewhere it will never appear.
	local blocked = if forSale and not toBundle then opts.blocked else nil
	-- Bundle wins: an item can look wheel-ish (no shelf offer, no price) purely because it is bundle
	-- content, and that is exactly the case the Wheels CTA gets wrong.
	local toWheels = forSale and opts.wheels == true and not toBundle
	local function show(widget: GuiObject?, on: boolean)
		if widget then
			widget.Visible = on
		end
	end
	-- A locked skin is not sold here at all any more, so its CTA is ONE button and the rest of the
	-- cluster stands down -- a price beside a button that leaves the garage is two answers to the same
	-- question. No exceptions, not even a skin whose kart or ability you don't own: the shop is where
	-- every one of them is bought, and the panel already names what it goes on.
	--
	-- One exception, and it is the only one: a sold-out limited skin. The shop has nothing left to
	-- hand over, so sending the player there is a dead end -- it falls through to the block below and
	-- says SOLD OUT on the spot instead.
	local toShop = forSale and opts.shop ~= nil and not (blocked and blocked.reason == "soldout")
	S.shopTarget = if toShop then opts.shop else nil
	if toShop then
		S.robuxTarget = nil
		show(S.shopWidget, true)
		show(S.buyWidget, false)
		show(S.buyRobuxWidget, false)
		show(S.equipWidget, false)
		show(S.previewWidget, false)
		show(S.ownedWidget, false)
		show(S.stockLabel, true)
		return
	end
	show(S.shopWidget, false)
	-- nil = no developer product for it, in Studio and live alike, and the button hides rather than
	-- advertising a price nothing can charge. Never fall back to PriceConfig's converted number here:
	-- what the storefront returns is what the player is charged, and a number the prompt can't honour
	-- is a button that takes a press and does nothing.
	-- Nothing on this card is for sale when it routes to the Wheels: one item, one destination, and a
	-- Robux chip beside a button that leaves the garage is two answers to the same question.
	local robuxPrice = if forSale and not toWheels and not toBundle and not blocked and opts.robux
		then Monetization.robuxFor(opts.robux.kind, opts.robux.id)
		else nil
	S.robuxTarget = if robuxPrice then opts.robux else nil
	local toShelf = forSale and opts.offShelf == true and not toWheels and not toBundle and not blocked
	-- A price the shelf will not honour is worse than no price: the button is already greyed and the
	-- press already refuses (GarageActions), so it says so instead of advertising a number.
	local soldOut = forSale and opts.noStock == true and not toWheels and not toBundle and not blocked
		and not toShelf
	-- A Volts price of 0 (or none) means NOT SOLD for Volts, not "free": the button hides instead of
	-- advertising ⚡0 for something the server would hand over for nothing. Same rule the server-side
	-- Catalog uses -- "sellable means PRICED" -- which is what keeps crate-only items off the shelf.
	local voltsBuyable = forSale and not toWheels and not toBundle and not blocked and not toShelf
		and not soldOut and (opts.volts or 0) > 0
	S.buyVolts = if voltsBuyable then opts.volts else nil
	show(S.buyWidget, voltsBuyable or toWheels or toBundle or toShelf or soldOut or blocked ~= nil)
	-- Words only. These send the player somewhere, and the button says where; the SUBTITLE above
	-- already names the exact bundle, so repeating it here read as shouting.
	if toBundle then
		setWordCta(BUNDLE_CTA)
	elseif toWheels then
		setWordCta(WHEELS_CTA)
	elseif blocked and blocked.reason == "parent" then
		-- Each block names its own way out. "Can't buy" alone leaves the player with nothing to do.
		setWordCta(if blocked.parentKind == "Karts" then NEEDS_KART_CTA else NEEDS_ABILITY_CTA)
	elseif blocked and blocked.reason == "soldout" then
		-- The one block with no way out: there is no shelf to wait for and no shop to visit.
		setWordCta(StockText.SOLD_OUT)
	elseif blocked or toShelf then
		setWordCta(SHOP_CTA, IconConfig.SHOP)
	elseif soldOut then
		setWordCta(StockText.NO_STOCK_SHORT)
	elseif voltsBuyable and opts.volts then
		setBuyPrice(opts.volts)
	end
	show(S.buyRobuxWidget, robuxPrice ~= nil)
	if robuxPrice and S.buyRobuxWidget then
		local title = S.buyRobuxWidget:FindFirstChild("Title")
		if title and title:IsA("TextLabel") then
			title.Text = Money.robuxSpaced(robuxPrice)
		end
	end
	-- EQUIP stays on the KART strip and is gone on sprays / skins, which is why it is a per-call flag
	-- rather than a rule in here: those two strips equip on TAP and carry the tick on the tile itself
	-- (SlotHolder.Equipped), so a button describing whichever tile is focused would be a second, worse
	-- answer. The kart strip keeps the button and does not equip on tap.
	show(S.equipWidget, opts.owned and opts.equip ~= false)
	show(S.previewWidget, opts.owned and opts.preview == true)
	-- Retired: EQUIP standing where the buy pair was already says you own it, so the chip was a
	-- second button that did nothing. Hidden here rather than deleted so the art stays authored.
	show(S.ownedWidget, false)
	show(S.stockLabel, forSale)
	if opts.owned and S.equipWidget then
		local on = opts.equipped == true
		local title = S.equipWidget:FindFirstChild("Title")
		if title and title:IsA("TextLabel") then
			title.Text = if on then (opts.labelOn or "Equipped") else (opts.labelOff or "Equip")
		end
		-- Same two-state art convention as Customize/Back and InStock/NoStock: both looks ship as
		-- gradients named for the state, and only the matching half is enabled. No colour is written
		-- here, so both looks stay entirely editable in the design.
		local artOn = opts.artOn or "Equipped"
		local artOff = opts.artOff or "Equip"
		StateArt.toggle(S.equipWidget, on, artOn, artOff)
	end
end

-- What the info panel should be describing. The panel follows the FOCUS, and on a sub-mode strip the
-- focus is the skin, not the kart carrying it — so a paint shows the paint's line and only falls back
-- to the kart's when it has none of its own. "Default"/"None" describe themselves: they are the
-- absence of a skin, which is a real answer rather than a missing one.
local function skinDescription(kartId: string, kartDesc: any): string
	if S.subMode == "paint" then
		if S.selectedSkin == "Default" then
			return "The kart's own paint, exactly as it ships."
		end
		local skin = KartShopConfig.skinById(S.selectedSkin)
		return (skin and skin.Description) or (kartDesc and kartDesc.Description) or ""
	elseif S.subMode == "skins" then
		if S.selectedModelSkin == "Default" then
			return "The kart's own bodywork, no skin applied."
		end
		local skin = KartSkinConfig.skinById(kartId, S.selectedModelSkin)
		return (skin and skin.Description) or (kartDesc and kartDesc.Description) or ""
	end
	return (kartDesc and kartDesc.Description) or ""
end

-- Title + art for the same focus the description follows. Without this the panel named the KART while
-- describing the focused paint/skin, so an owned one read "Kart 5" over someone else's copy. "Default"
-- is the kart's own look, so it keeps the kart's name and art.
local function skinDisplay(kartId: string, kartDesc: any): (string, string?)
	local name = (kartDesc and kartDesc.Name) or kartId
	local image = if kartDesc then GarageRefresh.kartTileImage(kartDesc) else nil
	if S.subMode == "paint" and S.selectedSkin ~= "Default" then
		local skin = KartShopConfig.skinById(S.selectedSkin)
		if skin then
			name = skin.Name
		end
	elseif S.subMode == "skins" and S.selectedModelSkin ~= "Default" then
		local skin = KartSkinConfig.skinById(kartId, S.selectedModelSkin)
		if skin then
			name = skin.Name
			if type(skin.Icon) == "string" and #skin.Icon > 0 then
				image = skin.Icon
			end
		end
	end
	return name, image
end

-- Can't afford it. The balance is what's wrong, so the balance is what reacts, and the balance is the
-- lobby Volts pill now — the garage's own currency widget was retired, so the flash belongs to whoever
-- owns the pill. Paired with GarageAudio.denied.
function GarageRefresh.denyPurchase()
	GarageAudio.denied()
	CurrencyHud.deny()
end

-- Refused by the SHELF, not by the wallet. Same shape as denyPurchase, pointed at the thing that
-- actually said no. Nothing here writes a colour -- the widget carries authored InStock / NoStock
-- gradients that paintStock is already showing the right half of.
--
-- The WORDS hold still: the plate reacts and its labels are siblings of it, not children, so "No
-- Stock!" is read rather than animated. The readout above is left alone entirely -- it is a statement,
-- not a control, and popping it on every refused press reads as the text itself being pressed.
function GarageRefresh.denyStock()
	GarageAudio.denied()
	local plate = S.buyWidget and S.buyWidget:FindFirstChild("Main")
	if plate and plate:IsA("GuiObject") then
		UIAnim.punch(plate, 1.08)
	end
end

-- Light the button the player was just sent here to press. WHICH half comes off what is on the plate
-- rather than off the shelf a second time: the Volts button wears its price label only when it can be
-- bought (setBuyPrice), so a word CTA -- "No Stock!" -- hands the flash to Robux, which still sells.
function GarageRefresh.flashBuy()
	local price = buyLabel("Title")
	local sellsForVolts = S.buyWidget ~= nil and S.buyWidget.Visible and price ~= nil and price.Visible
	local target = if sellsForVolts then S.buyWidget else S.buyRobuxWidget
	if not (target and target.Visible) then
		return
	end
	-- The plate, not the frame: these sit in a UIListLayout, where scaling the frame shoves its
	-- neighbours sideways.
	local plate = target:FindFirstChild("Main")
	local lit = if plate and plate:IsA("GuiObject") then plate else target
	UIAnim.flash(lit)
	UIAnim.punch(lit, 1.12)
end

local function setStat(name: string, value: number)
	local row = S.statBars[name]
	if not row then
		return
	end
	setDual(row.value, row.shadow, tostring(math.floor(value)))
end

-- Cleared on every open (resetSwapMemory), so the chip is re-seated at the bar's left edge per visit
-- instead of springing out of wherever the last kart left it.
local badgeSeated = false

local function updateLevelCard(kartId: string)
	local lvl = Data.kartLevelOf(kartId)
	local xp = Data.kartXpOf(kartId)
	local need = Progression.xpToNext(lvl)
	-- The shadowed pair was a wide plate that had room for "LV 5"; the current badge is a narrow
	-- TextScaled chip authored as just "5", where the prefix only shrinks the number. The shadow twin
	-- existing is what tells the two apart.
	setDual(S.card.levelBadge, S.card.levelShadow, if S.card.levelShadow then "LV " .. lvl else tostring(lvl))
	local filled = math.clamp(if need > 0 then xp / need else 0, 0, 1)
	if S.card.xpFill then
		-- Size only, NOT UIAnim.fillBar: the authored Filler is left-anchored (0, 0.5) and fillBar also
		-- rewrites Position for a centre-anchored bar, which would walk this one off its track.
		UIAnim.springTo(S.card.xpFill, { Size = UDim2.new(filled, 0, 1, 0) })
	end
	-- The badge rides the head of the fill, so it travels on its own copy of the same spring. Its anchor
	-- slides with it (left-aligned at empty, right-aligned at full) so the chip stays on the track at both
	-- ends without the position itself being clamped away from 0 -- and it is SPRUNG rather than snapped,
	-- or the chip would land at its destination offset while the position was still travelling.
	-- Only the flat chip sitting IN the bar moves; the shadowed-pair design plates it elsewhere.
	local badge = S.card.levelBadge
	if badge and S.card.xpFill and badge.Parent == S.card.xpFill.Parent then
		local x = math.min(filled, 0.95)
		-- Every travel starts at the LEFT EDGE of BarHolder, the same place the fill grows from. The
		-- authored chip is centred on x=0 with half of it hanging off the track, and springing out of
		-- that (or out of wherever the last kart left it) read as the bar starting part-filled.
		if not badgeSeated then
			badgeSeated = true
			badge.AnchorPoint = Vector2.new(0, badge.AnchorPoint.Y)
			badge.Position = UDim2.new(0, 0, 0.5, 0)
			-- spr remembers its own position per property; without this the next target snaps back to
			-- whatever it last drove the chip to and starts from there instead of from 0.
			UIAnim.reseat(badge, "Position")
			UIAnim.reseat(badge, "AnchorPoint")
		end
		UIAnim.springTo(badge, {
			AnchorPoint = Vector2.new(x, badge.AnchorPoint.Y),
			Position = UDim2.new(x, 0, 0.5, 0),
		})
	end
	-- The label beside it ("Next Reward") is authored copy now that it names no level, so nothing here
	-- writes it. Asked of Rewards rather than multiplied out here: the rate is scaled by the level
	-- reached AND capped past a point, and a second copy of that maths is a promise the payout breaks.
	if S.card.rewardVolts then
		setVolts(S.card.rewardVolts, Rewards.kartLevelVolts(lvl + 1))
	end
end

local function refreshKart()
	local desc = S.currentKart()
	if not desc then
		return
	end
	local kartId = desc.Id
	local owned = Data.ownedKartSet()[kartId] == true
	local equipped = DataController:Get("EquippedKart") == kartId
	local shownRarity = GarageShowroom.shownRarity(kartId, S.selectedModelSkin, desc.Rarity or "Common")
	local rarity = RarityConfig.color(shownRarity)
	-- Take the stand back off whatever the ability tab left on it, onto the tier of the kart + skin it
	-- is actually showing. Cheap and unconditional: this runs per interaction, not per frame.
	local kartPad = GarageFocus.pad()
	if kartPad then
		GarageShowroom.applyRarity(kartPad, kartId, S.selectedModelSkin, desc.Rarity or "Common")
	end
	-- On the PAINT / SKINS strips the CTA is about the focused SKIN, not the kart underneath it: a
	-- locked one routes to refreshSkinBuy instead, so anything reaching here is owned and the only
	-- question left is whether it is the one currently worn. "Default" is the kart's own look — always
	-- owned, and equipped whenever no skin is on.
	if not owned then
		-- A skin is worthless without the kart under it, and the server says so on every path
		-- (buyModelSkin / equipSkin / equipModelSkin all refuse with "need-kart"). So an unowned kart
		-- keeps its OWN buy CTA even on the skin strips: the next purchase that makes sense is the kart,
		-- and offering Equip here would be a button whose request is refused with nothing on screen.
		setCta({
			owned = false,
			robux = { kind = "Karts", id = kartId },
			volts = KartShopConfig.priceOf(kartId),
			noStock = not GarageStock.inStock(kartId),
		})
	-- No EQUIP on these two: the tile IS the button here (tap equips) and the tick on it says which one
	-- is on. The buy half is untouched, so a locked wrap or skin still shows its price.
	elseif S.subMode == "paint" then
		setCta({
			owned = true,
			equip = false,
			equipped = Data.skinIsWorn(kartId, Data.equippedSkinOf(kartId), S.selectedSkin),
		})
	elseif S.subMode == "skins" then
		setCta({
			owned = true,
			equip = false,
			equipped = Data.skinIsWorn(kartId, Data.equippedModelSkinOf(kartId), S.selectedModelSkin),
		})
	else
		setCta({
			owned = owned,
			equipped = equipped,
			robux = { kind = "Karts", id = kartId },
			volts = KartShopConfig.priceOf(kartId), -- nil for a free kart, which is owned and never for sale
		})
	end

	local focusName, focusImage = skinDisplay(kartId, desc)
	setDual(S.nameLabel, S.nameShadow, focusName)
	setDual(S.descLabel, S.descShadow, skinDescription(kartId, desc))
	if S.iconLabel then
		-- Same split as the tiles: desc.Icon is an emoji, not an asset, so it must not go in the
		-- image slot. Falls back to a skin's icon when the kart has no art of its own.
		IconBadge.apply(S.iconLabel, focusImage, desc.Icon or "🏎️")
	end
	local paintSkin = if S.subMode == "paint" and S.selectedSkin ~= "Default"
		then KartShopConfig.skinById(S.selectedSkin) else nil
	if S.cardGlow then
		setAccent(if paintSkin then paintSkin.Color else rarity)
	end

	if paintSkin then
		-- A paint has no tier (KartSkinConfig gives Rarity to model skins only), so the line says what
		-- the panel is describing instead of borrowing the kart's tier, and the swatch colour is the accent.
		setDual(S.rarityText, S.rarityShadow, "Paint")
		setRarityAccent(paintSkin.Color)
	else
		-- THE TIER, OWNED OR NOT. This used to read "🔒 Locked" in a washed pink, which threw away the one
		-- thing the line exists to say — a locked Legendary and a locked Common read identically, and the
		-- panel went quiet about tier exactly where it matters most, on the item being sold.
		--
		-- Nothing is lost by dropping the word: the padlock on the tile, the silhouette on the podium and
		-- the BUY button all already say it isn't yours. Same reasoning the RAIL follows, where a locked
		-- tile keeps its tier colour and only dims (see GarageTiles.paintLock).
		setDual(S.rarityText, S.rarityShadow, shownRarity)
		setRarityTier(shownRarity)
	end

	setStat("Speed", desc.BaseTopSpeed)
	setStat("Accel", desc.BaseAccel)
	setStat("Brake", desc.BrakeAccel)
	setStat("Mass", desc.Mass or 0)

	updateLevelCard(kartId)

	-- The customise-rail highlight (PAINT / SKINS / ABILITIES) + the bottom strip's tile highlight and
	-- auto-scroll are applied by the shared styleRailButtons()/styleTiles()/scrollToSelected() in the
	-- refresh dispatcher, so they run for both the karts and abilities views.
end

-- ABILITIES tab: fill the SHARED InfoPanel + chooser with the focused ability instead of a kart.
local function refreshAbility()
	local id = S.currentAbility()
	if not id then
		return
	end
	local desc = AbilityConfigs.get(id)
	if not desc then
		return
	end
	-- The podium kart carries the skin the garage is SHOWING — the rail's selection while the skins
	-- sub-mode is open, the equipped one otherwise. Everything downstream (the worn showpiece, the
	-- preview's VFX and props) resolves art off this attribute, so it has to be re-stamped on every
	-- refresh. Stamping only when PREVIEW was pressed is what left the worn prop stuck on the
	-- equipped skin while the rail highlighted a different one.
	local showingSelection = S.subMode == "abilitySkins"
	local kart = GarageFocus.kart()
	if kart then
		kart:SetAttribute("Skin_" .. id, AbilitySkins.shownSkinOf(id, showingSelection))
	end
	-- Wear the selected ability's gear, so the roster shows what you get before anything is played.
	-- No-op for an ability that doesn't declare a ShowPiece, and it clears the previous one either
	-- way — so stepping through the roster can't leave props stacked up.
	AbilityPreviews.showpiece(id, kart, {
		setIdle = GarageShowroom.setIdleOffset,
		locked = AbilitySkins.lockedLookFor(id, showingSelection),
	})
	local owned = Data.ownedAbilitySet()[id] == true
	-- An owned ability is not equipped from the garage (the loadout panel owns slots), so PREVIEW is
	-- the action here and EQUIP would be a button with nowhere to go.
	setCta({
		owned = owned,
		preview = true,
		equip = false,
		robux = { kind = "Abilities", id = id },
		volts = AbilityShopConfig.priceOf(id),
		-- The refusal, not the destination: the ability itself comes back on the rotation, and a button
		-- naming the shop over a greyed plate read as an offer. The press still goes there.
		noStock = not owned and not GarageStock.abilityInStock(id),
	})
	local look = AbilitySkins.displayFor(id, showingSelection)
	setDual(S.nameLabel, S.nameShadow, look.name)
	-- The tier ALONE, matching the kart side and the card in the rail. The targeting shape and cooldown
	-- used to trail it, but "Self - 0s" is what most abilities resolve to: a line that says nothing,
	-- twice, beside the one word that carries the tier's gradient.
	local abilityRarity = AbilitySkins.rarityFor(id, showingSelection)
	local rarityColor = RarityConfig.color(abilityRarity)
	-- The stand under the demo wears the ABILITY's tier while this tab is up (its equipped/previewed
	-- skin included, same rule as the card above it), so a Mythic skin lights the podium Mythic. Only
	-- the focused pad: the rest of the ring is still showing karts. refreshKart puts it back.
	local abilityPad = GarageFocus.pad()
	if abilityPad then
		GarageShowroom.setRarity(abilityPad, abilityRarity)
	end
	setDual(S.rarityText, S.rarityShadow, abilityRarity)
	setRarityTier(abilityRarity)
	setAccent(rarityColor)
	if S.iconLabel then IconBadge.apply(S.iconLabel, look.image, look.emoji) end
	setDual(S.descLabel, S.descShadow, desc.Description or "")

end

-- ABILITY SKINS CTA: refreshAbility fills the info panel, then this re-states it for the focused SKIN
-- — EQUIP when it is yours, PREVIEW alongside it.
local function refreshAbilitySkinCTA()
	local id = S.currentAbility()
	local st = AbilitySkins.stateFor(id)
	-- The "None" tile is the ability's own look: nothing to sell here, so a locked one reads locked and
	-- sends you to the abilities tab to buy the ability itself.
	local skinId = AbilitySkins.shownSkinOf(id, true)
	-- Off the daily shelf the Volts half becomes the trip to it, exactly as an off-shelf ability does.
	-- Not owning the ability underneath is a different answer ("Buy Power"), and that one collapses the
	-- pair: there is nothing to sell here until you have the thing it goes on.
	local block = if skinId then GarageStock.skinBlocked("AbilitySkins", skinId) else nil
	local target = if skinId then { kind = "AbilitySkins", id = skinId } else nil
	setCta({
		owned = st.owned == true,
		equipped = st.equipped == true,
		preview = true,
		robux = target,
		shop = target,
		volts = if skinId then PriceConfig.voltsOr("AbilitySkins", skinId) else nil,
		blocked = if block and block.reason == "parent" then block else nil,
		offShelf = block ~= nil and block.reason == "stock",
	})
	-- The tier ALONE, same as the kart and ability views: the skin's name is already the title above it.
	setDual(S.rarityText, S.rarityShadow, st.rarity)
	-- refreshAbility ran first and left the ABILITY's description here, which describes the wrong thing
	-- once a skin is focused. A skin without its own line falls back to that same ability text.
	if not st.isNone and skinId then
		local skin = AbilitySkinConfig.skinById(id, skinId)
		local ability = id and AbilityConfigs.get(id)
		setDual(S.descLabel, S.descShadow,
			(skin and skin.Description) or (ability and ability.Description) or "")
	end
	local accent = RarityConfig.color(st.rarity)
	setRarityTier(st.rarity)
	setAccent(accent)
end

-- A locked skin is focused (tapped in the paint/skins strip): swap the right panel to a BUY view for
-- it — name + rarity/price + a currency BUY button — exactly like a locked kart or ability.
-- This view only exists for a LOCKED skin (an owned one is never focused into it), so the buy pair is
-- unconditionally on.
-- `rarity` is nil for a PAINT, which has no tier -- its swatch colour is the whole product, so the
-- rarity line is re-hued onto that instead of a tier ramp.
local function refreshSkinBuy(name: string, subtitle: string, rarity: string?, accent: Color3, price: number,
	robux: { kind: string, id: string }, wheels: boolean?, bundle: string?, blocked: GarageStock.SkinBlock?)
	setCta({ owned = false, robux = robux, volts = price, wheels = wheels, bundle = bundle, blocked = blocked,
		shop = robux })
	setDual(S.nameLabel, S.nameShadow, name)
	setDual(S.rarityText, S.rarityShadow, subtitle)
	-- A locked skin is the one you most need described: this is the view that asks for money, and the
	-- panel was leaving whatever the last item wrote sitting under the price.
	local desc = S.currentKart()
	setDual(S.descLabel, S.descShadow, skinDescription(desc and desc.Id or "", desc))
	if S.iconLabel then
		local _, image = skinDisplay(desc and desc.Id or "", desc)
		IconBadge.apply(S.iconLabel, image, (desc and desc.Icon) or "🏎️")
	end
	if rarity then
		setRarityTier(rarity)
	else
		setRarityAccent(accent)
	end
	setAccent(accent)
end

-- The focused paint is a locked one worth a BUY panel? (owned paints / Default stay on the kart view.)
--
-- A spray is only SOLD while the hourly shelf is carrying it. Off that shelf it is a Wheel drop and
-- nothing else, so the panel offers the trip there instead of a price -- which is what stops the
-- garage advertising a Volts number for something the shop is not currently selling.
local function lockedPaintFocus(): { name: string, color: Color3, price: number, wheels: boolean, from: string? }?
	-- Scoped to the kart on screen: a paint won for ONE kart is still locked on every other, and the
	-- BUY panel is how it gets unlocked everywhere.
	local onKart = S.currentKart()
	if S.subMode ~= "paint" or S.selectedSkin == "Default"
		or Data.ownsSkin(S.selectedSkin, onKart and onKart.Id) then
		return nil
	end
	local s = KartShopConfig.skinById(S.selectedSkin)
	if not s then
		return nil
	end
	local offer = GarageStock.sprayOffer(S.selectedSkin)
	-- A bundle spray (VIP, Slime) is deliberately kept off every shelf and out of the crates, so it has
	-- no price and no button -- the card has to name the bundle or it says nothing at all.
	local pass = ShopConfig.passGranting("Paints", S.selectedSkin)
	return {
		name = s.Name,
		color = s.Color,
		price = if offer then offer.volts else 0,
		wheels = offer == nil,
		from = pass and pass.title or nil,
	}
end

local function lockedModelSkinFocus(): { name: string, rarity: string, price: number, from: string? }?
	if S.subMode ~= "skins" or S.selectedModelSkin == "Default" or Data.ownsModelSkin(S.selectedModelSkin) then
		return nil
	end
	local desc = S.currentKart()
	local s = desc and KartSkinConfig.skinById(desc.Id, S.selectedModelSkin)
	return s and { name = s.Name, rarity = s.Rarity, price = s.Price, from = KartSkinConfig.obtainedFrom(s) }
end

-- The one bottom tile currently selected (kart index / ability index / chosen paint / chosen skin).
function GarageRefresh.selectedTileIndex(): number?
	for i, t in S.kartTiles do
		if t.isSelected and t.isSelected() then
			return i
		end
	end
	return nil
end

-- Highlight the selected tile with the authored OuterGlow; screen the rest with Halftone so the
-- focused kart reads cleanly (hovering a tile clears its overlay — wired in makeTile). refresh() calls
-- this on EVERY interaction, so the motion is edge-driven off t.animSel: without that, cycling would
-- restart the same fade on all ~20 tiles every frame of input and nothing would ever settle.
function GarageRefresh.styleTiles()
	for _, t in S.kartTiles do
		local sel = t.isSelected and t.isSelected() == true
		if t.animSel ~= sel then
			local first = t.animSel == nil
			t.animSel = sel
			if t.selectEffect then
				UIAnim.fadeTree(t.selectEffect, if sel then 0 else 1, if first then 0 else nil)
			end
			if t.hoverBlur then
				UIAnim.fadeTree(t.hoverBlur, if sel then 1 else 0, if first then 0 else nil)
			end
			-- The picked tile pops and its ICON kicks (the icon is the tile's art — the plate is a
			-- footnote), then the icon settles into a breathe so the rail always shows WHICH kart you
			-- are on without reading the panel.
			if sel and not first then
				UIAnim.punch(t.slot or t.btn, 1.1)
			end
			-- The icon settles at a STATIC scale and stays there — no breathing loop, no gradient sweep.
			-- Selection reads from the lit OuterGlow plus the size difference against its dimmed
			-- neighbours, so nothing moves under the art you are trying to look at.
			if t.icon and not t.iconHover then -- a pointer on it owns the scale; don't yank it
				UIAnim.scaleTo(t.icon, if sel then Sel.REST else Sel.DIM)
			end
			-- The picked paint's can turns; every other tile is a still. No-op on the strips whose
			-- tiles wear a flat icon.
			if t.icon then
				SprayPreview.setSpin(t.icon, sel)
			end
			if sel and not first and t.icon then
				UIAnim.punch(t.icon, Sel.PUNCH)
			end
		end
	end
end

-- Centre ONE tile in the chooser, without selecting it or touching anything else. Split out of
-- scrollToSelected for the lobby guide's spray beat: that beat stopped pointing at the tile, so the
-- strip has to be showing it -- an instruction to wear something off screen is not an instruction.
function GarageRefresh.scrollToTile(tile: GuiObject?)
	if not (tile and tile:IsA("GuiObject")) then
		return
	end
	task.defer(function()
		local scroll = S.kartScroll
		if not (scroll and tile.Parent) then
			return
		end
		local window = scroll.AbsoluteWindowSize.X
		local canvas = scroll.AbsoluteCanvasSize.X
		if window <= 0 or canvas <= window then
			return -- everything fits; nothing to scroll
		end
		local left = (tile.AbsolutePosition.X - scroll.AbsolutePosition.X) + scroll.CanvasPosition.X
		local target = math.clamp(left + tile.AbsoluteSize.X / 2 - window / 2, 0, canvas - window)
		-- Sprung rather than tweened so holding an arrow re-targets mid-glide instead of restarting a
		-- fixed 0.32s tween on every step (which is what made fast cycling feel like it was stuttering).
		UIAnim.springTo(scroll, { CanvasPosition = Vector2.new(target, 0) })
	end)
end

-- Slide the chooser so the selected tile is centred (arrows/selection shouldn't leave it off-screen).
local function scrollToSelected()
	if not S.kartScroll then
		return
	end
	-- Returning to a list you had already scrolled restores that offset instead (GarageNav). Checked,
	-- not consumed: this runs at the end of every refresh() and a navigation fires several, so a
	-- one-shot claim would be spent on the first and the next would snatch the rail to the selection.
	if S.railRestoring then
		return
	end
	local i = GarageRefresh.selectedTileIndex()
	local entry = i and S.kartTiles[i]
	GarageRefresh.scrollToTile(entry and entry.btn)
end

-- Active state for an authored tab / rail button. The art ships a real UIStroke toggled by .Enabled,
-- which is a hard on/off; instead keep it Enabled and spring its Transparency, and pop the button on
-- the frame it becomes active. Edge-driven off an attribute because refresh() re-asserts every
-- button's state on every interaction — springing unconditionally would re-punch the live tab forever.
local STROKE_SPRING = { 1, 9 }

-- Returns whether the state MOVED, and whether that was the first apply, so a caller can hang more of
-- the active look off the same edge instead of re-running it on every refresh.
local function setActiveStroke(b: GuiObject?, active: boolean, strokeName: string?): (boolean, boolean)
	if not b then
		return false, false
	end
	local stroke = b:FindFirstChild(strokeName or "OuterStroke")
	if not (stroke and stroke:IsA("UIStroke")) then
		return false, false
	end
	if b:GetAttribute("_garageActive") == active then
		return false, false
	end
	local first = b:GetAttribute("_garageActive") == nil
	b:SetAttribute("_garageActive", active)
	stroke.Enabled = true
	if first then
		stroke.Transparency = if active then 0 else 1
		return true, true
	end
	UIAnim.springTo(stroke, { Transparency = if active then 0 else 1 }, STROKE_SPRING)
	-- Pop the button's CONTENT (its label / icon), not the button: the tabs and the customise rail both
	-- sit under UIListLayouts, where scaling the button itself grows its footprint and nudges its
	-- neighbours sideways. These buttons ship no wrapper frame, so the label is the only safe node.
	if active then
		for _, c in b:GetChildren() do
			if c:IsA("GuiObject") then
				UIAnim.punch(c, 1.09)
				break
			end
		end
	end
	return true, false
end

-- Defined with the tab greying below (it is the same authored "this is off" look), but the customise
-- rail needs it first.
local setGreyed: (GuiObject, boolean) -> ()

-- Customise-rail highlight (Stage 2): PAINT / SKINS.
local function styleRailButtons()
	-- Do NOT write colours here. These are authored ImageButtons whose look comes from their gradient,
	-- strokes and text styling; overwriting TextColor3 / stroke Colour with the old palette wrecked them
	-- at runtime.
	--
	-- SELECTED IS A FILL, NOT AN OUTLINE. The open strip's button keeps its full-colour art; the other
	-- wears the authored "off" grey — the same ramp the unselected mode tab and the sold-out BUY already
	-- use, read live off the Equipped widget. A border bolted onto art that never drew one reads as a
	-- rendering fault, and value contrast is what a selected state is actually made of.
	--
	-- And the row is FIXED. Never hide, never reorder, never resize the option you are on: the whole
	-- point of a row like this is that all of it is scannable at once, and a button that moves between
	-- presses costs the player the muscle memory that made it fast. Both grey while the kart strip is up
	-- is correct rather than unfinished — you are in neither of them yet.
	local abilities = S.mode == "abilities"
	local customising = S.card.stage == "customise"
	-- SKINS and PAINTS are what CUSTOMIZE opens onto, so they exist only inside that stage: browse shows
	-- the toggle alone. Per BUTTON, never per holder — all three share one authored row, and hiding the
	-- row would take the way back out with it.
	--
	-- Abilities are the exception: skins are the ONLY thing to customise there, so a CUSTOMIZE press
	-- that can only ever land on skins is a wasted click. SKINS stands in for it in browse and hands the
	-- slot back to the toggle (now reading BACK) once the strip is open — one button, either way.
	-- THE ROW IS A SLOT SWAP. Pressing a door replaces THAT DOOR with BACK and leaves the other one
	-- standing, so karts read Skins·Sprays browsing, Back·Sprays inside skins, Skins·Back inside
	-- sprays. The other door stays because it is the way ACROSS -- switching strips is one press, not
	-- back-then-in.
	--
	-- Back lands in the right slot on its own: the row is a UIListLayout on SortOrder = LayoutOrder
	-- (Skins 0, Back 1, Sprays 2) and a list only lays out VISIBLE children, so hiding Skins puts Back
	-- first and hiding Sprays puts it second. Nothing here positions anything.
	--
	-- OWNERSHIP DOES NOT HIDE THEM. A locked kart keeps both doors on the row and the press REFUSES
	-- with a toast (GarageHud.refuseLocked) instead: a control that vanishes cannot tell you why it
	-- vanished, and "you don't own this, buy it first" is the one thing worth saying at that moment.
	-- It also stops a locked kart showing an empty row, which read as the UI being broken.
	if S.railSkins then
		S.railSkins.Visible = if customising then S.subMode ~= "skins" and S.subMode ~= "abilitySkins" else true
	end
	-- Paints are kart finishes and mean nothing on an ability, so the ability side customises with skins
	-- alone. They also mean nothing on a SKINNED kart: a model skin swaps the whole body for one wearing
	-- its own art, so there are no colour roles left for a wrap to repaint.
	--
	if S.railPaint then
		S.railPaint.Visible = not abilities and (if customising then S.subMode ~= "paint" else true)
	end
	-- NEITHER DOOR IS EVER GREYED. Sprays used to grey on a skinned kart because a wrap had no colour
	-- roles to repaint there; entering the strip now takes the skin off for the duration instead, so
	-- there is nothing left to refuse. Anything greyed by an earlier build is cleared once — a button
	-- styled before this change would otherwise keep a washed-out ramp no rule can take off again.
	for _, b in { S.railSkins, S.railPaint } do
		if b and b:GetAttribute("_garageGrey") ~= nil then
			setGreyed(b, false)
			b:SetAttribute("_garageGrey", nil)
		end
	end
	-- The outline the selected one used to wear is nobody's now: clear it once, or a button that was lit
	-- when this shipped keeps a border the row no longer has a use for.
	for _, b in { S.railSkins, S.railPaint } do
		local stroke = b and b:FindFirstChild("OuterStroke")
		if stroke and stroke:IsA("UIStroke") and stroke.Transparency < 1 then
			stroke.Transparency = 1
		end
	end
end

-- The unselected tab goes GREY, never see-through: fading it left the bar looking half-loaded, and a
-- tab you can read the podium through stops reading as a button at all.
--
-- The grey is BORROWED, not computed: the right panel already ships an authored "this is off" look in
-- the Equip/Equipped pair, and a second grey derived some other way reads as a second state. Matched
-- by ROLE because that look is three ramps, not one — the plate, its rim and the word each have their
-- own, and pasting the fill's ramp onto a UIStroke is how a grey tab ends up with a dark outline the
-- design never drew.
local authoredColour: { [UIGradient]: ColorSequence } = {}
local equippedRamps: { [string]: ColorSequence }? = nil

local function roleOf(g: UIGradient): string
	local p = g.Parent
	if p and p:IsA("UIStroke") then
		return "rim"
	elseif p and p:IsA("TextLabel") then
		return "label"
	end
	return "fill"
end

-- Read once off the live Equip widget rather than transcribed here, so retinting the Equipped state in
-- Studio retints the inactive tabs with it.
local function offRamps(): { [string]: ColorSequence }
	if equippedRamps then
		return equippedRamps
	end
	local art: { [string]: ColorSequence } = {}
	if S.equipWidget then
		for _, d in S.equipWidget:GetDescendants() do
			if d:IsA("UIGradient") and d.Name == "Equipped" then
				art[roleOf(d)] = d.Color
			end
		end
	end
	equippedRamps = art
	return art
end

-- Only for a role the Equipped pair doesn't ship (or a panel authored without it): pulled PART of the
-- way to its own luminance so the art keeps its shape and a trace of its hue.
local GREY_MIX = 0.6
local GREY_DIM = 0.95

local function greyOf(seq: ColorSequence): ColorSequence
	local keys = table.create(#seq.Keypoints)
	for i, k in seq.Keypoints do
		local c = k.Value
		local lum = 0.299 * c.R + 0.587 * c.G + 0.114 * c.B
		local mixed = c:Lerp(Color3.new(lum, lum, lum), GREY_MIX)
		keys[i] = ColorSequenceKeypoint.new(k.Time, Color3.new(mixed.R * GREY_DIM, mixed.G * GREY_DIM, mixed.B * GREY_DIM))
	end
	return ColorSequence.new(keys)
end

-- Every gradient in the button, fill and label alike: the label carries its own, and a coloured word on
-- a grey plate looks like a rendering bug rather than a state. Shared with the customise rail's blocked
-- PAINT slot, so "off" is one look across the panel.
function setGreyed(b: GuiObject, grey: boolean)
	local off = offRamps()
	for _, d in b:GetDescendants() do
		if d:IsA("UIGradient") then
			local authored = authoredColour[d]
			if not authored then
				authored = d.Color
				authoredColour[d] = authored
			end
			d.Color = if grey then (off[roleOf(d)] or greyOf(authored)) else authored
		end
	end
end

-- Top mode bar. ABILITIES stays lit across the whole ability browser, skins strip included — the strip
-- is a sub-mode of that browser, not a third place to be.
--
-- The art ships BOTH looks as named gradients (Selected / Unselected) on the tab AND on its Title, so
-- selection is a SWITCH, not a recolour: enable one pair, disable the other. The KARTS tab is magenta
-- selected and grey unselected, ABILITIES cyan and grey — none of which code has to know.
--
-- setGreyed is deliberately not used here any more. It WRITES UIGradient.Color, so it would repaint
-- the very ramps the art is switching between and the two would fight over the same pixels — the tab
-- would come back from a grey-out wearing a derived grey instead of the authored one.
--
-- Unlike the rail, BOTH tabs keep their authored black border: a tab that loses its outline entirely
-- stops reading as a button and the bar looks like one control beside an empty slot.
local function styleTabs()
	local abilities = S.mode == "abilities"
	local function st(b: ImageButton?, active: boolean)
		-- Unconditional, and BEFORE the stroke: gating it on the stroke having changed would skip the
		-- switch entirely on art that ships no InnerStroke to change.
		StateArt.toggle(b, active, "Selected", "Unselected")
		setActiveStroke(b, active, "InnerStroke")
		-- Both tabs stay fully hoverable, including the one you are on: the row keeps feeling alive
		-- under the cursor. Only the PRESS is dead on the active tab, and that is gated at the handler
		-- (GarageHud) rather than by making the button non-interactive here — Interactable = false
		-- would take the hover down with it, which is the thing we want to keep.
	end
	st(S.tabKarts, not abilities)
	st(S.tabAbilities, abilities)
end

-- THE TRAIL. A new cosmetic is usually two or three navigations deep — a spray behind SPRAYS, a model
-- skin behind a kart and then SKINS — so dotting only the tile it lives on tells the player nothing
-- until they have already found it. Every surface on the way wears the same dot instead, and each one
-- goes out as soon as what is behind it has been read.
--
-- Mounted lazily and re-asked on every refresh: the setters are cheap (NewBadge.mount is idempotent
-- and returns the same node), and the answer changes on a click, a grant and a tab switch alike.
local dotSetters: { [GuiObject]: (number) -> () } = {}

local function dot(host: GuiObject?, count: number)
	if not host then
		return
	end
	local set = dotSetters[host]
	if not set then
		set = NewBadge.mount(host)
		if not set then
			return -- no art to clone yet; the next refresh tries again
		end
		dotSetters[host] = set
	end
	set(count)
end

local function styleNewDots()
	dot(S.tabKarts, GarageNewMap.kartsTab(S.roster))
	dot(S.tabAbilities, GarageNewMap.abilitiesTab(S.abilityRoster))
	-- SKINS is context-sensitive (it opens kart skins on the KARTS tab and ability skins on the other),
	-- so it answers for whichever strip it would actually open — scoped to the FOCUSED item, since that
	-- is the only one its press can reach.
	dot(S.railSkins, if S.mode == "abilities"
		then GarageNewMap.abilitySkins(S.currentAbility())
		else GarageNewMap.kartSkins(S.currentKart() and S.currentKart().Id))
	-- Every kart's strip lists the same cans but owns them separately, so SPRAYS answers for the kart it
	-- would actually open onto.
	dot(S.railPaint, GarageNewMap.sprays(S.currentKart() and S.currentKart().Id))
end

-- A tile being clicked, or a crate landing with the garage already up, changes the trail without
-- changing anything a navigation would repaint — so the chrome subscribes for itself. Nil-guarded all
-- the way down, so binding before GarageHud has bound the nodes costs nothing.
GarageNew.onChanged(styleNewDots)

-- The current art ships a dedicated BACK button, so there is nothing to relabel: it only ever shows
-- inside a strip and only ever says one thing. The swap is kept for the older art, where ONE button
-- carried both faces — detected by the button's own name rather than by a flag, so a revert needs no
-- code change. Writing "Customize" onto a button called Back is exactly the bug this guards.
local function paintCustomiseToggle()
	local btn = S.card.customiseToggle
	if not btn or btn.Name == "Back" then
		return
	end
	local back = S.card.stage == "customise"
	StateArt.toggle(btn, back, "Back", "Customize")
	local title = btn:FindFirstChild("Title")
	if title and title:IsA("TextLabel") then
		title.Text = if back then "Back" else "Customize"
	end
end

-- The stock pair: the InfoHolder readout says it in words, the BUY widget goes grey when the answer
-- is no. Only the VOLTS widget is touched: Robux buys are never stock-gated, so BuyRobux keeps its
-- own art.
--
-- The two take DIFFERENT questions on purpose. The label answers "what is this to me", which owning
-- it settles; the widget answers "can this be bought", which owning it does not -- an owned kart's
-- CTA is EQUIP, and greying that would kill a button that works.
function GarageRefresh.paintStock(owned: boolean, inStock: boolean)
	local label = S.stockLabel
	if label then
		local positive = StockText.isPositive(owned, inStock)
		StateArt.toggle(label, positive, StateArt.IN_STOCK, StateArt.OUT_STOCK)
		label.Text = StockText.readout(owned, inStock)
	end
	local buy = S.buyWidget
	if buy then
		StateArt.toggle(buy, inStock, StateArt.IN_STOCK, StateArt.NO_STOCK)
	end
end

-- The same readout for a LIMITED item, whose stock is a real remainder counting down to nothing
-- rather than a rotation. Split from paintStock because the two answer different questions with the
-- same widget: "is it on the shelf this cycle" against "how many are left, ever".
function GarageRefresh.paintLimitedStock(left: number)
	local label = S.stockLabel
	if label then
		StateArt.toggle(label, left > 0, StateArt.IN_STOCK, StateArt.OUT_STOCK)
		label.Text = StockText.limitedReadout(left)
	end
	local buy = S.buyWidget
	if buy then
		StateArt.toggle(buy, left > 0, StateArt.IN_STOCK, StateArt.NO_STOCK)
	end
end

-- BACK shows in customise and nowhere else. Re-run on every refresh so cycling between karts (or
-- buying one) updates it live.
function GarageRefresh.updateStageButtons()
	local browse = S.card.stage ~= "customise"
	local toggle = S.card.customiseToggle
	if toggle then
		-- BACK is the way OUT and nothing else now, so it exists only inside a strip — on both tabs.
		-- The way IN is the Skins / Sprays pair itself (styleRailButtons), which is why this no longer
		-- has to show in browse on the kart side and no longer carries the ownership condition.
		toggle.Visible = not browse
		paintCustomiseToggle()
	end
end

-- INFO PANEL SWAP -----------------------------------------------------------
-- Stepping kart→kart or ability→ability rewrote every label in place, so the panel changed identity
-- with no motion at all — the one moment the garage most needed to feel like a swap. The paint below
-- still happens synchronously (so no state can desync); this replays an entrance over the FRESH
-- content right after, which reads as the new item arriving.
local lastFocusKey: string? = nil
local lastFocusOrdinal = 0

-- Called as the garage opens. Both of these persist across visits, so without a reset the first
-- refresh of a NEW visit compares against whatever was focused when we last closed and reports a
-- swap: a content cascade fired on top of the panels still flying in, and a UI cue landed on top of
-- the open sound. Clearing the key makes that first paint read as a first paint.
function GarageRefresh.resetSwapMemory()
	lastFocusKey = nil
	lastFocusOrdinal = 0
	badgeSeated = false
end

local function focusKey(): string
	if S.mode == "abilities" then
		local id = S.currentAbility() or "?"
		-- The skins strip swaps the panel's subject without changing the ability, so it keys in too.
		return if S.subMode == "abilitySkins" then `askin:{id}:{AbilitySkins.shownSkinOf(id, true)}` else `ability:{id}`
	end
	local desc = S.currentKart()
	local kart = if desc then desc.Id else "?"
	if S.subMode == "paint" then
		return `paint:{kart}:{S.selectedSkin}`
	elseif S.subMode == "skins" then
		return `skin:{kart}:{S.selectedModelSkin}`
	end
	return `kart:{kart}`
end

-- The panel's content, in the order it should cascade in. InfoHolder has no layout, so these are
-- absolutely positioned and safe to slide; BG is deliberately absent — it is the panel's backdrop and
-- should hold still while its contents change, or the whole card looks like it is sliding off.
local SWAP_ORDER = { "Name[Shadow]", "Rarity[Shadow]", "Desc[Shadow]" }

-- `dir` is the travel direction (+1 next / -1 previous), so content flies in from the side you came
-- from. `strong` is the karts <-> abilities tab change: a bigger, slower cascade, because that swaps
-- the whole subject of the panel rather than stepping within one list.
-- `silent` is set for a KART swap: the podium is already thudding for that one (GarageNav.show),
-- and layering a UI blip on top of it just muddies the landing.
local function playFocusSwap(dir: number, strong: boolean, silent: boolean)
	local info = S.infoHolder
	if not silent then
		if strong then GarageAudio.tab() else GarageAudio.tick() end
	end
	-- Deliberately small. Stepping the strip re-runs this on EVERY tile click, so travel that reads as
	-- characterful once a minute reads as the panel thrashing when you are picking through a roster.
	-- A tab switch (strong) still gets more than a step within one list.
	local push = if strong then 26 else 14
	local gap = if strong then 0.018 else 0.01
	if info then
		-- Scale-only re-seat, NOT riseIn: riseIn fades the whole subtree, and the cascade below fades
		-- these same children from its own loop — two RenderStepped writers on one transparency, with
		-- the panel fade winning often enough to wash the stagger out entirely. The card holds still and
		-- solid; the contents carry the swap.
		UIAnim.punch(info, if strong then 0.985 else 0.995)
		for i, name in SWAP_ORDER do
			local node = info:FindFirstChild(name)
			if node and node:IsA("GuiObject") then
				UIAnim.slideIn(node, Vector2.new(-dir * push, 0), { delay = gap * (i - 1) })
			end
		end
	end
	-- The icon carries the identity, so it spins in rather than just appearing.
	if S.iconLabel then
		S.iconLabel.Rotation = if strong then -40 else -22
		UIAnim.springTo(S.iconLabel, { Rotation = 0 }, { 0.45, 8 })
		UIAnim.punch(S.iconLabel, if strong then 1.4 else 1.25)
	end
	-- No rim-flash on the card: UIAnim.flash hangs a bright UIStroke on the panel, and the authored
	-- InfoHolder reads better without an outline appearing every time the focus moves. The swap already
	-- announces itself through the content cascade above.
	if S.card.levelBadge then
		UIAnim.punch(S.card.levelBadge, 1.05)
	end
end

-- Where the focus sits in whichever list is showing — the sign of its change is the direction the new
-- content should fly in from. Falls back to the selected tile so paint/skin strips get a direction too.
local function focusOrdinal(): number
	if S.mode == "abilities" and S.subMode ~= "abilitySkins" then
		return S.abilityIndex or 0
	elseif S.mode ~= "abilities" and S.subMode ~= "paint" and S.subMode ~= "skins" then
		return S.index or 0
	end
	return GarageRefresh.selectedTileIndex() or 0
end

function GarageRefresh.refresh()
	local key = focusKey()
	local ord = focusOrdinal()
	local swapped = lastFocusKey ~= nil and lastFocusKey ~= key
	-- A mode/sub-mode change (the bit before the first colon) is the "tab switch" case; stepping within
	-- one list keeps the same prefix and gets the lighter cascade.
	local strong = swapped and string.match(lastFocusKey or "", "^[^:]+") ~= string.match(key, "^[^:]+")
	local isKart = string.match(key, "^[^:]+") == "kart"
	local dir = if ord == lastFocusOrdinal then 1 else (if ord > lastFocusOrdinal then 1 else -1)
	lastFocusKey = key
	lastFocusOrdinal = ord
	if S.mode == "abilities" then
		-- NO EQUIP ON AN ABILITY ITSELF -- the loadout rack owns slots, so the garage has nothing to
		-- equip and the press can only preview. refreshAbility's setCta already says `equip = false`,
		-- but BOTH of its early returns (no ability focused, no config) skip that call entirely and
		-- leave the KART view's EQUIP standing from the last refresh: a live button, on the wrong item,
		-- that takes a press and does nothing. Hidden here, before anything can return.
		--
		-- The ability SKIN strip below re-shows it through refreshAbilitySkinCTA, which is the one
		-- place in this tab where there IS something to equip.
		if S.equipWidget then
			S.equipWidget.Visible = false
		end
		refreshAbility()
		if S.subMode == "abilitySkins" then
			refreshAbilitySkinCTA()
		end
	else
		local paint = lockedPaintFocus()
		local model = lockedModelSkinFocus()
		if paint then
			-- THE TIER ALONE. No padlock, and no "· VIP" source tag: this line answers "what tier is
			-- this", and anything else on it reads as part of the tier's name. Where a gamepass-only
			-- skin comes from is still carried by the CTA it hands to setCta (`bundle`), which is the
			-- half that can actually act on it.
			refreshSkinBuy(paint.name, "Paint", nil, paint.color, paint.price,
				{ kind = "Paints", id = S.selectedSkin }, paint.wheels, paint.from)
		elseif model then
			refreshSkinBuy(model.name, model.rarity, model.rarity, RarityConfig.color(model.rarity),
				model.price, { kind = "ModelSkins", id = S.selectedModelSkin }, nil,
				ShopConfig.passGranting("ModelSkins", S.selectedModelSkin) and model.from or nil,
				GarageStock.skinBlocked("ModelSkins", S.selectedModelSkin))
		else
			refreshKart()
		end
	end
	-- Karts and abilities each rotate on their OWN shelf (GarageStock); paints, model skins and ability
	-- skins have none, so they always read as available rather than borrowing the kart's answer. The
	-- readout only ever describes what the CTA would buy -- which is also why OWNERSHIP is read from the
	-- same item and not from the kart in the background.
	local stockKart = if S.mode ~= "abilities" and S.subMode ~= "paint" and S.subMode ~= "skins"
		then S.currentKart()
		else nil
	local stockAbility = if S.mode == "abilities" and S.subMode ~= "abilitySkins" then S.currentAbility() else nil
	local stockId = if stockKart then stockKart.Id else nil
	local owned = if stockKart
		then Data.ownedKartSet()[stockKart.Id] == true
		elseif stockAbility then Data.owns("Abilities", stockAbility)
		else false
	local available = if stockAbility
		then GarageStock.abilityInStock(stockAbility)
		else GarageStock.inStock(stockId)
	-- A limited skin overrides the shelf answer with its own: neither of the two above can say
	-- anything about a supply, and "In Stock!" over the last of 250 is the wrong sentence.
	local limitedLeft = if S.subMode == "skins" and not Data.ownsModelSkin(S.selectedModelSkin)
		then LimitedStock.remaining(S.selectedModelSkin)
		else nil
	if limitedLeft then
		GarageRefresh.paintLimitedStock(limitedLeft)
	else
		GarageRefresh.paintStock(owned, available)
	end
	-- The level card is the focused KART's progression — its level, its XP bar, its next Volts reward.
	-- It belongs to the kart view alone: over the ability browser or a paint/skin strip it reads as
	-- belonging to whatever is on screen, which is something else entirely. Owned here rather than in
	-- setMode, which only knew about the tab and so left it up across the sub-mode strips.
	local onKartView = S.mode ~= "abilities" and S.subMode ~= "paint" and S.subMode ~= "skins"
	for _, bit in S.card.bits do
		bit.Visible = onKartView
	end
	styleTabs()
	styleRailButtons()
	styleNewDots()
	GarageRefresh.updateStageButtons()
	GarageRefresh.styleTiles()
	-- The padlock and the EQUIPPED tick are per-TILE answers, and this is the only thing that runs
	-- after the profile replicates: equipping fires a remote and the new value arrives a round trip
	-- later, so repainting at press time would paint the OLD answer and the tick would sit on the
	-- previous item. Re-asking here is also what a purchase already relied on — it just never had a
	-- caller on the equip path, which is why the tick never moved.
	--
	-- Lazy require: GarageNav builds the tiles and requires this module, so taking GarageTiles at the
	-- top would close that loop.
	require(script.Parent:WaitForChild("GarageTiles")).repaintLocks()
	-- The LAST word on what is on screen: everything above paints the browsing chrome, and in preview-only
	-- mode none of it is meant to be there.
	GarageHud.applyPreviewChrome()
	scrollToSelected()
	if swapped then
		playFocusSwap(dir, strong, isKart)
	end
end

return GarageRefresh
