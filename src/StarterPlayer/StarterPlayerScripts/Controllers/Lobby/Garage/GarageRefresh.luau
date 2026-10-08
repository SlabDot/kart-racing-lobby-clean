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

-- Names the DESTINATION: "Buy" over a button that opens another screen lies about what the press does.
local WHEELS_CTA = "Buy Wheel"
local BUNDLE_CTA = "Buy Bundle"
-- Each says WHICH is missing: "can't buy" on its own tells the player nothing to do.
local NEEDS_KART_CTA = "Buy Kart"
local NEEDS_ABILITY_CTA = "Buy Power"
-- A SKIN off today's shelf: the button is the door to the shop; a whole kart or ability reads noStock.
local SHOP_CTA = "Shop"

-- The word label ships TextWrapped, so a two-word CTA breaks to a second line and TextScaled then halves it.
local NBSP = utf8.char(0xA0)

local function buyLabel(name: string): TextLabel?
	local label = S.buyWidget and S.buyWidget:FindFirstChild(name)
	return if label and label:IsA("TextLabel") then label else nil
end

-- `icon` marks the CTAs that LEAVE the garage; on one that buys here the mark reads as part of the price.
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

-- Amount first, then the mark, the way the win card's rows read.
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

-- `desc.Icon` is an EMOJI glyph, never an asset: passing it as the image rendered the slot blank.
function GarageRefresh.kartTileImage(desc): string?
	-- The roster shows what you actually race with, not the stock look.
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
			-- A personal skin you have no claim on would put a dev's kart on everyone's tile.
		if type(s.Icon) == "string" and #s.Icon > 0
			and (KartSkinConfig.isInnate(s, userId) or Data.ownsModelSkin(s.Id)) then
			return s.Icon
		end
	end
	return nil
end

-- Same rule as the tile art: the equipped model skin names the tile and sets its tier.
function GarageRefresh.kartTileLook(desc): (string, string)
	local id = Data.equippedModelSkinOf(desc.Id)
	local skin = if id and id ~= "" and id ~= "Default" then KartSkinConfig.skinById(desc.Id, id) else nil
	local rarity = if skin and type(skin.Rarity) == "string" and skin.Rarity ~= "" then skin.Rarity else desc.Rarity
	return (skin and skin.Name) or desc.Name, rarity
end

-- The BG is an authored image with no gradient, so it is TINTED from white and keeps its shading.
local function setAccent(color: Color3)
	if S.cardGlow then
		S.cardGlow.Color = color
	end
	if S.infoBg then
		S.infoBg.ImageColor3 = Color3.new(1, 1, 1):Lerp(color, 0.3)
	end
end

-- The tier's own ramp: the label ships one baked gold gradient that made Rare and Legendary both read gold.
local rarityShine: (() -> ())? = nil
local shineKey: string? = nil

-- Keyed on the tier: refresh() runs on every interaction and would freeze a mid-scroll frame as the rest colour.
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

-- Every caller passes its OWN owned/equipped answer: four tables read four ways, and re-deriving drifts.
local function setCta(opts: {
	owned: boolean,
	equipped: boolean?,
	preview: boolean?,
	equip: boolean?,
	labelOn: string?, -- what the button reads once it IS on; skins say Unequip, karts say Equipped
	labelOff: string?,
		-- Green DOES something, grey is already true; the gradients are named for those states.
	artOn: string?,
	artOff: string?,
		-- No developer product made for it hides that button rather than offering a price nothing can charge.
	robux: { kind: string, id: string }?,
		-- Must be what the server will charge: a placeholder title once advertised "$249" on every locked item.
	volts: number?,
		-- Not sold here at all: the pair collapses to ONE button naming the Wheels shelf.
	wheels: boolean?,
		-- Bundle content no wheel will ever carry: naming the Wheels would be directions to the wrong place.
	bundle: string?,
		-- GarageStock.skinBlocked: "parent" (you lack the kart or ability) or "stock" (not on today's shelf).
	blocked: GarageStock.SkinBlock?,
		-- Only the VOLTS half changes: off-shelf items still sell for Robux.
	offShelf: boolean?,
		-- The rotation brings these back on its own, so the Volts half states the refusal rather than a screen.
	noStock: boolean?,
	-- Skins are bought in the shop now; karts and abilities never pass it, they are still sold here.
	shop: { kind: string, id: string }?,
})
	local forSale = not opts.owned
	local toBundle = forSale and opts.bundle ~= nil
	-- A block outranks a price but not a bundle: no shelf can lift bundle content, so naming one misdirects.
	local blocked = if forSale and not toBundle then opts.blocked else nil
	-- Bundle wins: bundle content looks wheel-ish (no offer, no price), which is what the Wheels CTA gets wrong.
	local toWheels = forSale and opts.wheels == true and not toBundle
	local function show(widget: GuiObject?, on: boolean)
		if widget then
			widget.Visible = on
		end
	end
	-- Never fall back to PriceConfig's number: a price the prompt cannot honour takes a press and stalls.
	local robuxPrice = if forSale and not toWheels and not toBundle and not blocked and opts.robux
		then Monetization.robuxFor(opts.robux.kind, opts.robux.id)
		else nil
	-- One button, the rest stands down -- except a SOLD-OUT limited skin, where the shop is a dead end.
	-- A LIVE PRODUCT OUTRANKS THE SHOP CTA. The fullscreen shop has no catalogue shelf (ShopController,
	-- which had one, stands down for it), so a skin sent there landed on the Wheels crates instead of
	-- anything selling it -- every skin off the hourly shelf was unbuyable. The CTA is now the fallback
	-- for a skin with nothing to prompt: crate-only, bundle-only, unpriced.
	local toShop = forSale and opts.shop ~= nil and robuxPrice == nil
		and not (blocked and blocked.reason == "soldout")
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
	S.robuxTarget = if robuxPrice then opts.robux else nil
	local toShelf = forSale and opts.offShelf == true and not toWheels and not toBundle and not blocked
	-- A price the shelf will not honour is worse than none: the press already refuses (GarageActions).
	local soldOut = forSale and opts.noStock == true and not toWheels and not toBundle and not blocked
		and not toShelf
	-- 0 or none means NOT SOLD for Volts, not "free" -- the same "sellable means PRICED" rule the server uses.
	local voltsBuyable = forSale and not toWheels and not toBundle and not blocked and not toShelf
		and not soldOut and (opts.volts or 0) > 0
	S.buyVolts = if voltsBuyable then opts.volts else nil
	show(S.buyWidget, voltsBuyable or toWheels or toBundle or toShelf or soldOut or blocked ~= nil)
	-- Words only: the SUBTITLE above already names the exact bundle, so repeating it read as shouting.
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
	-- Per-call rather than a rule here: the spray and skin strips equip on TAP and carry the tick on the tile.
	show(S.equipWidget, opts.owned and opts.equip ~= false)
	show(S.previewWidget, opts.owned and opts.preview == true)
	-- Retired: EQUIP already says you own it. Hidden rather than deleted, so the art stays authored.
	show(S.ownedWidget, false)
	show(S.stockLabel, forSale)
	if opts.owned and S.equipWidget then
		local on = opts.equipped == true
		local title = S.equipWidget:FindFirstChild("Title")
		if title and title:IsA("TextLabel") then
			title.Text = if on then (opts.labelOn or "Equipped") else (opts.labelOff or "Equip")
		end
		-- Both looks ship as gradients named for the state, so no colour is written and both stay editable.
		local artOn = opts.artOn or "Equipped"
		local artOff = opts.artOff or "Equip"
		StateArt.toggle(S.equipWidget, on, artOn, artOff)
	end
end

-- Off the strips the panel describes what you race with, same as the tile art.
local function wornSkin(kartId: string): any
	local id = Data.equippedModelSkinOf(kartId)
	if id == nil or id == "" or id == "Default" then
		return nil
	end
	return KartSkinConfig.skinById(kartId, id)
end

-- The panel follows the FOCUS, which on a sub-mode strip is the skin, not the kart carrying it.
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
	local worn = wornSkin(kartId)
	return (worn and worn.Description) or (kartDesc and kartDesc.Description) or ""
end

-- Without this the panel named the KART while describing the focused skin: "Kart 5" over someone else's.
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
	elseif S.subMode ~= "paint" and S.subMode ~= "skins" then
		local worn = wornSkin(kartId)
		if worn then
			name = worn.Name
		end
	end
	return name, image
end

-- The balance is what's wrong, so the balance reacts -- and that is the lobby Volts pill now, not a garage widget.
function GarageRefresh.denyPurchase()
	GarageAudio.denied()
	CurrencyHud.deny()
end

-- The plate reacts but its labels are siblings, so "No Stock!" is read rather than animated.
function GarageRefresh.denyStock()
	GarageAudio.denied()
	local plate = S.buyWidget and S.buyWidget:FindFirstChild("Main")
	if plate and plate:IsA("GuiObject") then
		UIAnim.punch(plate, 1.08)
	end
end

-- WHICH half comes off what is on the plate: a word CTA means Volts cannot sell, so the flash goes to Robux.
function GarageRefresh.flashBuy()
	local price = buyLabel("Title")
	local sellsForVolts = S.buyWidget ~= nil and S.buyWidget.Visible and price ~= nil and price.Visible
	local target = if sellsForVolts then S.buyWidget else S.buyRobuxWidget
	if not (target and target.Visible) then
		return
	end
	-- The plate, not the frame: these sit in a UIListLayout, where scaling the frame shoves its neighbours.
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

-- Cleared on every open, so the chip re-seats at the bar's left edge instead of where the last kart left it.
local badgeSeated = false

local function updateLevelCard(kartId: string)
	local lvl = Data.kartLevelOf(kartId)
	local xp = Data.kartXpOf(kartId)
	local need = Progression.xpToNext(lvl)
	-- The shadow twin is what tells the wide "LV 5" plate from the narrow chip authored as just "5".
	setDual(S.card.levelBadge, S.card.levelShadow, if S.card.levelShadow then "LV " .. lvl else tostring(lvl))
	local filled = math.clamp(if need > 0 then xp / need else 0, 0, 1)
	if S.card.xpFill then
		-- Size only, NOT fillBar: fillBar also rewrites Position and would walk this left-anchored Filler off track.
		UIAnim.springTo(S.card.xpFill, { Size = UDim2.new(filled, 0, 1, 0) })
	end
	-- The badge rides the head of the fill on its own spring. Only Position travels: the authored 0.5
	-- anchor is what makes the chip straddle the bar's left edge on an empty bar, which is the drawn look.
	local badge = S.card.levelBadge
	if badge and S.card.xpFill and badge.Parent == S.card.xpFill.Parent then
		local x = math.min(filled, 0.95)
		-- Every travel starts at BarHolder's LEFT EDGE: springing out of the authored centre read as a part-filled bar.
		if not badgeSeated then
			badgeSeated = true
			badge.Position = UDim2.new(0, 0, 0.5, 0)
			-- spr remembers its position per property; without this the next target starts from where it last drove.
			UIAnim.reseat(badge, "Position")
		end
		UIAnim.springTo(badge, { Position = UDim2.new(x, 0, 0.5, 0) })
	end
	-- Asked of Rewards, never multiplied out here: the rate is level-scaled and capped, and a copy would lie.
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
	-- Cheap and unconditional: this runs per interaction, not per frame.
	local kartPad = GarageFocus.pad()
	if kartPad then
		GarageShowroom.applyRarity(kartPad, kartId, S.selectedModelSkin, desc.Rarity or "Common")
	end
	-- A locked skin routes to refreshSkinBuy, so anything here is owned: the only question left is if it is worn.
	if not owned then
		-- The server refuses every skin path with "need-kart", so an unowned kart keeps its own buy CTA here.
		setCta({
			owned = false,
			robux = { kind = "Karts", id = kartId },
			volts = KartShopConfig.priceOf(kartId),
			noStock = not GarageStock.inStock(kartId),
		})
	-- No EQUIP on these two: the tile IS the button (tap equips) and its tick says which one is on.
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
		-- desc.Icon is an emoji, not an asset, so it must not go in the image slot.
		IconBadge.apply(S.iconLabel, focusImage, desc.Icon or "🏎️")
	end
	local paintSkin = if S.subMode == "paint" and S.selectedSkin ~= "Default"
		then KartShopConfig.skinById(S.selectedSkin) else nil
	if S.cardGlow then
		setAccent(if paintSkin then paintSkin.Color else rarity)
	end

	if paintSkin then
		-- A paint has no tier, so the line says what the panel is describing and the swatch colour is the accent.
		setDual(S.rarityText, S.rarityShadow, "Paint")
		setRarityAccent(paintSkin.Color)
	else
		-- THE TIER, OWNED OR NOT: the padlock, the silhouette and the BUY button already say it isn't yours.
		setDual(S.rarityText, S.rarityShadow, shownRarity)
		setRarityTier(shownRarity)
	end

	setStat("Speed", desc.BaseTopSpeed)
	setStat("Accel", desc.BaseAccel)
	setStat("Brake", desc.BrakeAccel)
	setStat("Mass", desc.Mass or 0)

	updateLevelCard(kartId)

	-- The rail highlight and auto-scroll run for both views, from the refresh dispatcher.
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
	-- Everything downstream resolves art off this attribute, so it is re-stamped every refresh, not on PREVIEW.
	local showingSelection = S.subMode == "abilitySkins"
	local kart = GarageFocus.kart()
	if kart then
		kart:SetAttribute("Skin_" .. id, AbilitySkins.shownSkinOf(id, showingSelection))
	end
	-- No-op for an ability with no ShowPiece, and it clears the previous one either way, so props cannot stack.
	AbilityPreviews.showpiece(id, kart, {
		setIdle = GarageShowroom.setIdleOffset,
		locked = AbilitySkins.lockedLookFor(id, showingSelection),
	})
	local owned = Data.ownedAbilitySet()[id] == true
	-- An owned ability is not equipped from the garage (the loadout owns slots), so PREVIEW is the action.
	setCta({
		owned = owned,
		preview = true,
		equip = false,
		robux = { kind = "Abilities", id = id },
		volts = AbilityShopConfig.priceOf(id),
		-- The refusal, not the destination: naming the shop over a greyed plate read as an offer. The press still goes.
		noStock = not owned and not GarageStock.abilityInStock(id),
	})
	local look = AbilitySkins.displayFor(id, showingSelection)
	setDual(S.nameLabel, S.nameShadow, look.name)
	-- The tier alone: the targeting shape and cooldown that used to trail it read "Self - 0s" for most abilities.
	local abilityRarity = AbilitySkins.rarityFor(id, showingSelection)
	local rarityColor = RarityConfig.color(abilityRarity)
	-- Only the focused pad -- the rest of the ring is still showing karts, and refreshKart puts it back.
	local abilityPad = GarageFocus.pad()
	if abilityPad then
		GarageShowroom.setRarity(abilityPad, abilityRarity)
	end
	setDual(S.rarityText, S.rarityShadow, abilityRarity)
	setRarityTier(abilityRarity)
	setAccent(rarityColor)
	if S.iconLabel then IconBadge.apply(S.iconLabel, look.image, look.emoji) end
	setDual(S.descLabel, S.descShadow, look.description)

end

-- refreshAbility fills the panel, then this re-states it for the focused SKIN.
local function refreshAbilitySkinCTA()
	local id = S.currentAbility()
	local st = AbilitySkins.stateFor(id)
	-- The "None" tile is the ability's own look: a locked one sends you to the abilities tab to buy the ability.
	local skinId = AbilitySkins.shownSkinOf(id, true)
	-- Not owning the ability underneath is a different answer ("Buy Power"), and that one collapses the pair.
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
	-- refreshAbility left the ABILITY's description here, which is the wrong thing once a skin is focused.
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

-- `rarity` is nil for a PAINT, whose swatch colour is the whole product, so the line is re-hued instead.
local function refreshSkinBuy(name: string, subtitle: string, rarity: string?, accent: Color3, price: number,
	robux: { kind: string, id: string }, wheels: boolean?, bundle: string?, blocked: GarageStock.SkinBlock?)
	setCta({ owned = false, robux = robux, volts = price, wheels = wheels, bundle = bundle, blocked = blocked,
		shop = robux })
	setDual(S.nameLabel, S.nameShadow, name)
	setDual(S.rarityText, S.rarityShadow, subtitle)
	-- A locked skin is the one you most need described: this is the view that asks for money.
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

-- A spray is only SOLD while the hourly shelf carries it; off it, it is a Wheel drop and nothing else.
local function lockedPaintFocus(): { name: string, color: Color3, price: number, wheels: boolean, from: string? }?
	-- Scoped to the kart on screen: a paint won for ONE kart is still locked on every other.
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
	-- A bundle spray is off every shelf and out of the crates, so the card has to name the bundle or say nothing.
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

-- Edge-driven off t.animSel: refresh() runs on every interaction, and an unguarded fade never settles.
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
			if sel and not first then
				UIAnim.punch(t.slot or t.btn, 1.1)
			end
			-- Static: selection reads off the lit OuterGlow and the size difference, so nothing moves under the art.
			if t.icon and not t.iconHover then -- a pointer on it owns the scale; don't yank it
				UIAnim.scaleTo(t.icon, if sel then Sel.REST else Sel.DIM)
			end
			-- The picked paint's can turns; no-op on the strips whose tiles wear a flat icon.
			if t.icon then
				SprayPreview.setSpin(t.icon, sel)
			end
			if sel and not first and t.icon then
				UIAnim.punch(t.icon, Sel.PUNCH)
			end
		end
	end
end

-- Centre a tile without selecting it: the lobby guide's spray beat needs the strip to be showing it.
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
		-- Sprung, not tweened, so holding an arrow re-targets mid-glide instead of restarting a fixed tween.
		UIAnim.springTo(scroll, { CanvasPosition = Vector2.new(target, 0) })
	end)
end

-- Slide the chooser so the selected tile is centred (arrows/selection shouldn't leave it off-screen).
local function scrollToSelected()
	if not S.kartScroll then
		return
	end
	-- Checked, not consumed: one navigation fires several refreshes, and a claim would be spent on the first.
	if S.railRestoring then
		return
	end
	local i = GarageRefresh.selectedTileIndex()
	local entry = i and S.kartTiles[i]
	GarageRefresh.scrollToTile(entry and entry.btn)
end

-- The authored UIStroke is a hard on/off, so spring its Transparency instead; edge-driven or it re-punches.
local STROKE_SPRING = { 1, 9 }

-- Returns whether the state MOVED and whether it was the first apply, so a caller can hang more off that edge.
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
	-- Pop the CONTENT: under a UIListLayout, scaling the button itself nudges its neighbours sideways.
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

-- Defined with the tab greying below (same authored "off" look), but the customise rail needs it first.
local setGreyed: (GuiObject, boolean) -> ()

-- Customise-rail highlight (Stage 2): PAINT / SKINS.
local function styleRailButtons()
	-- Never write colours here: selected is a FILL read live off the Equipped widget, never an outline.
	local abilities = S.mode == "abilities"
	local customising = S.card.stage == "customise"
	-- Per BUTTON, never per holder: hiding the row takes the way back out, and ownership never hides a door.
	if S.railSkins then
		S.railSkins.Visible = if customising then S.subMode ~= "skins" and S.subMode ~= "abilitySkins" else true
	end
	-- Paints mean nothing on an ability, nor on a skinned kart: a model skin leaves no colour roles to repaint.
	if S.railPaint then
		S.railPaint.Visible = not abilities and (if customising then S.subMode ~= "paint" else true)
	end
	-- Entering the strip takes the skin off for the duration, so nothing refuses. The clear-once is for old art.
	for _, b in { S.railSkins, S.railPaint } do
		if b and b:GetAttribute("_garageGrey") ~= nil then
			setGreyed(b, false)
			b:SetAttribute("_garageGrey", nil)
		end
	end
	-- The outline the selected one used to wear is nobody's now: cleared once, or old buttons keep a border.
	for _, b in { S.railSkins, S.railPaint } do
		local stroke = b and b:FindFirstChild("OuterStroke")
		if stroke and stroke:IsA("UIStroke") and stroke.Transparency < 1 then
			stroke.Transparency = 1
		end
	end
end

-- Grey, never see-through, and BORROWED off the Equip/Equipped pair -- by ROLE, since that look is three ramps.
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

-- Read off the live Equip widget rather than transcribed, so retinting Equipped in Studio retints the tabs.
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

-- Only for a role the Equipped pair doesn't ship: pulled part-way to its luminance, keeping a trace of hue.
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

-- The label carries its own gradient: a coloured word on a grey plate reads as a rendering bug.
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

-- Selection is a SWITCH between authored gradients: setGreyed WRITES Color and would repaint them.
local function styleTabs()
	local abilities = S.mode == "abilities"
	local function st(b: ImageButton?, active: boolean)
		-- Before the stroke and unconditional: gating on it would skip art that ships no InnerStroke to change.
		StateArt.toggle(b, active, "Selected", "Unselected")
		setActiveStroke(b, active, "InnerStroke")
		-- Only the PRESS is dead on the active tab, gated at the handler: Interactable = false kills hover too.
	end
	st(S.tabKarts, not abilities)
	st(S.tabAbilities, abilities)
end

-- A new cosmetic is navigations deep, so every surface on the way wears the dot until what is behind is read.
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
	-- SKINS opens kart skins on one tab and ability skins on the other, so it answers for the FOCUSED item.
	dot(S.railSkins, if S.mode == "abilities"
		then GarageNewMap.abilitySkins(S.currentAbility())
		else GarageNewMap.kartSkins(S.currentKart() and S.currentKart().Id))
	-- Every kart lists the same cans but owns them separately, so SPRAYS answers for the kart it would open.
	dot(S.railPaint, GarageNewMap.sprays(S.currentKart() and S.currentKart().Id))
end

-- A tile click or a crate landing changes the trail with no navigation, so the chrome subscribes itself.
GarageNew.onChanged(styleNewDots)

-- Kept for older art where ONE button carried both faces; writing "Customize" onto a Back button is the bug.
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

-- Volts only -- Robux is never stock-gated -- and an owned kart's CTA is EQUIP, which greying would kill.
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

-- "On the shelf this cycle" and "how many are left, ever" are different questions.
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

-- Re-run on every refresh, so cycling between karts (or buying one) updates it live.
function GarageRefresh.updateStageButtons()
	local browse = S.card.stage ~= "customise"
	local toggle = S.card.customiseToggle
	if toggle then
		toggle.Visible = not browse
		paintCustomiseToggle()
	end
end

-- Rewriting labels in place changed the panel identity with no motion; this replays an entrance over it.
local lastFocusKey: string? = nil
local lastFocusOrdinal = 0

-- Both persist across visits, so without this the first refresh of a new visit reports a swap.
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

-- BG is absent on purpose: it is the backdrop and must hold still, or the card looks like it slides off.
local SWAP_ORDER = { "Name[Shadow]", "Rarity[Shadow]", "Desc[Shadow]" }

-- `strong` is the tab change (the whole subject swaps); `silent` is a kart swap, where the podium thuds.
local function playFocusSwap(dir: number, strong: boolean, silent: boolean)
	local info = S.infoHolder
	if not silent then
		if strong then GarageAudio.tab() else GarageAudio.tick() end
	end
	-- Small on purpose: this re-runs on every tile click, where characterful travel reads as thrashing.
	local push = if strong then 26 else 14
	local gap = if strong then 0.018 else 0.01
	if info then
		-- Scale-only, NOT riseIn: riseIn fades the same children the cascade does, and the two writers fight.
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
	-- No rim-flash: UIAnim.flash hangs a bright UIStroke on the panel, and the cascade already announces the swap.
	if S.card.levelBadge then
		UIAnim.punch(S.card.levelBadge, 1.05)
	end
end

-- The sign of the change is the direction new content flies in from; falls back to the selected tile.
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
	-- A mode change (the bit before the colon) is the tab-switch case; stepping in one list keeps the prefix.
	local strong = swapped and string.match(lastFocusKey or "", "^[^:]+") ~= string.match(key, "^[^:]+")
	local isKart = string.match(key, "^[^:]+") == "kart"
	local dir = if ord == lastFocusOrdinal then 1 else (if ord > lastFocusOrdinal then 1 else -1)
	lastFocusKey = key
	lastFocusOrdinal = ord
	if S.mode == "abilities" then
		-- Both of refreshAbility's early returns skip its `equip = false`, leaving EQUIP live on the wrong item.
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
			-- The tier alone: a source tag on this line reads as part of the tier's name. `bundle` carries it to the CTA.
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
	-- Paints and skins have no shelf, so they read as available rather than borrowing the kart's answer.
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
	-- A limited skin overrides the shelf answer: "In Stock!" over the last of 250 is the wrong sentence.
	local limitedLeft = if S.subMode == "skins" and not Data.ownsModelSkin(S.selectedModelSkin)
		then LimitedStock.remaining(S.selectedModelSkin)
		else nil
	if limitedLeft then
		GarageRefresh.paintLimitedStock(limitedLeft)
	else
		GarageRefresh.paintStock(owned, available)
	end
	-- The level card is the focused KART's: over an ability or a skin strip it reads as belonging to something else.
	local onKartView = S.mode ~= "abilities" and S.subMode ~= "paint" and S.subMode ~= "skins"
	for _, bit in S.card.bits do
		bit.Visible = onKartView
	end
	styleTabs()
	styleRailButtons()
	styleNewDots()
	GarageRefresh.updateStageButtons()
	GarageRefresh.styleTiles()
	-- Runs after the profile replicates: equipping is a round trip, so painting at press time shows the old answer.
	require(script.Parent:WaitForChild("GarageTiles")).repaintLocks()
	-- The LAST word on what is on screen: in preview-only mode none of the browsing chrome belongs there.
	GarageHud.applyPreviewChrome()
	scrollToSelected()
	if swapped then
		playFocusSwap(dir, strong, isKart)
	end
end

return GarageRefresh
