--!nonstrict
--@title: GarageRefresh
--[[@description:
	Paints the garage HUD from GarageState: the right-hand info panel (kart / ability / locked-skin BUY
	views), the level card, the CTA slots, and the rail + chooser highlighting. `refresh` is the single
	entry point every interaction calls after mutating state.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Controllers = script:FindFirstAncestor("Controllers")
local AbilityConfigs = require(Shared.Abilities)
local AbilityShopConfig = require(Config.AbilityShopConfig)
local KartShopConfig = require(Config.KartShopConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local RarityConfig = require(Config.RarityConfig)
local Progression = require(Config.Progression)
local Rewards = require(Config.Rewards)
local DataController = require(Controllers.DataController)
local IconBadge = require(Controllers:WaitForChild("Shared"):WaitForChild("IconBadge"))
local AbilityPreviews = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityPreviews"))
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local Data = require(script.Parent:WaitForChild("GarageData"))
local AbilitySkins = require(script.Parent:WaitForChild("GarageAbilitySkins"))
local GarageFocus = require(script.Parent:WaitForChild("GarageFocus"))
local GarageHud = require(script.Parent:WaitForChild("GarageHud"))
local S = require(script.Parent:WaitForChild("GarageState"))
local W = require(script.Parent:WaitForChild("GarageWidgets"))

local INK, INK2, TEXT, SUBTLE = W.INK, W.INK2, W.TEXT, W.SUBTLE
local GOLD, GREEN, BLUE = W.GOLD, W.GREEN, W.BLUE
local setDual = GarageHud.setDual

local GarageRefresh = {}

-- Tile art for a base kart. `desc.Icon` is an EMOJI glyph ("🚗"), never an asset — passing it as the
-- image made IconBadge set label.Image = "🚗", so the slot rendered blank. So: the kart's own Image
-- if it has one, else borrow an icon off one of its skins (most karts have a rendered skin but no art
-- of their own), else nil so the slot keeps the template's authored art.
function GarageRefresh.kartTileImage(desc): string?
	if type(desc.Image) == "string" and #desc.Image > 0 then
		return desc.Image
	end
	for _, s in KartSkinConfig.skinsFor(desc.Id) do
		if type(s.Icon) == "string" and #s.Icon > 0 then
			return s.Icon
		end
	end
	return nil
end

local function setStat(name: string, value: number)
	local row = S.statBars[name]
	if not row then
		return
	end
	setDual(row.value, row.shadow, tostring(math.floor(value)))
end

local function updateLevelCard(kartId: string)
	local lvl = Data.kartLevelOf(kartId)
	local xp = Data.kartXpOf(kartId)
	local need = Progression.xpToNext(lvl)
	setDual(S.card.levelBadge, S.card.levelShadow, "LV " .. lvl)
	if S.card.xpFill then
		S.card.xpFill.Size = UDim2.new(math.clamp(if need > 0 then xp / need else 0, 0, 1), 0, 1, 0)
	end
	if S.card.rewardLine then
		S.card.rewardLine.Text = `Next: LV {lvl + 1} · +{Rewards.KartLevelUpVolts or 0} Volts`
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
	local rarity = RarityConfig.color(desc.Rarity)

	setDual(S.nameLabel, S.nameShadow, desc.Name)
	setDual(S.coinsLabel, S.coinsShadow, tostring(Data.coins()))
	setDual(S.descLabel, S.descShadow, desc.Description or "")
	if S.iconLabel then
		-- Same split as the tiles: desc.Icon is an emoji, not an asset, so it must not go in the
		-- image slot. Falls back to a skin's icon when the kart has no art of its own.
		IconBadge.apply(S.iconLabel, GarageRefresh.kartTileImage(desc), desc.Icon or "🏎️")
	end
	if S.cardGlow then
		S.cardGlow.Color = rarity
	end

	if owned then
		setDual(S.rarityText, S.rarityShadow, string.upper(desc.Rarity))
		S.rarityText.TextColor3 = rarity
	else
		setDual(S.rarityText, S.rarityShadow, "🔒 LOCKED")
		S.rarityText.TextColor3 = Color3.fromRGB(230, 180, 180)
	end

	setStat("Speed", desc.BaseTopSpeed)
	setStat("Accel", desc.BaseAccel)
	setStat("Brake", desc.BrakeAccel)
	setStat("Mass", desc.Mass or 0)

	-- Locked karts show BUY + price; owned karts show EQUIP. One slot, toggled by ownership.
	if not owned then
		local price = KartShopConfig.priceOf(kartId) or 0
		local can = Data.coins() >= price
		if S.priceLabel then S.priceLabel.Text = `⚡ {price}` end
		S.actionBtn.Visible = false
		if S.buyBtn then
			S.buyBtn.Visible = true
			S.buyBtn.Text = "BUY"
			S.buyBtn.BackgroundColor3 = if can then GOLD else Color3.fromRGB(70, 64, 46)
			S.buyBtn.TextColor3 = if can then INK else SUBTLE
		end
	else
		if S.buyBtn then S.buyBtn.Visible = false end
		S.actionBtn.Visible = true
		if equipped then
			if S.priceLabel then S.priceLabel.Text = "EQUIPPED ✓" end
			S.actionBtn.Text = "EQUIPPED ✓"
			S.actionBtn.BackgroundColor3 = GREEN
			S.actionBtn.TextColor3 = INK
		else
			if S.priceLabel then S.priceLabel.Text = "OWNED" end
			S.actionBtn.Text = "EQUIP"
			S.actionBtn.BackgroundColor3 = BLUE
			S.actionBtn.TextColor3 = INK
		end
	end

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
	AbilityPreviews.showpiece(id, kart)
	local owned = Data.ownedAbilitySet()[id] == true
	local shape = desc.Shape or "self"
	local shapeColor = Cfg.SHAPE_COLOR[shape] or SUBTLE

	local look = AbilitySkins.displayFor(id, showingSelection)
	setDual(S.nameLabel, S.nameShadow, look.name)
	setDual(S.rarityText, S.rarityShadow, `{Cfg.SHAPE_LABEL[shape] or string.upper(shape)} · {math.floor(desc.Cooldown or 0)}s`)
	S.rarityText.TextColor3 = shapeColor
	if S.cardGlow then S.cardGlow.Color = shapeColor end
	setDual(S.coinsLabel, S.coinsShadow, tostring(Data.coins()))
	if S.iconLabel then IconBadge.apply(S.iconLabel, look.image, look.emoji) end
	setDual(S.descLabel, S.descShadow, desc.Description or "")

	if not owned then
		local price = AbilityShopConfig.Prices[id] or AbilityShopConfig.DefaultPrice
		local can = Data.coins() >= price
		if S.priceLabel then S.priceLabel.Text = `⚡ {price}` end
		S.actionBtn.Visible = false
		if S.buyBtn then
			S.buyBtn.Visible = true
			S.buyBtn.Text = "BUY"
			S.buyBtn.BackgroundColor3 = if can then GOLD else Color3.fromRGB(70, 64, 46)
			S.buyBtn.TextColor3 = if can then INK else SUBTLE
		end
	else
		if S.buyBtn then S.buyBtn.Visible = false end
		S.actionBtn.Visible = true
		if S.priceLabel then S.priceLabel.Text = "OWNED" end
		S.actionBtn.Text = "▶ PREVIEW"
		S.actionBtn.BackgroundColor3 = BLUE
		S.actionBtn.TextColor3 = INK
	end
end

-- The authored CTA has TWO slots, each holding a mutually-exclusive pair at equal ZIndex: EQUIP/BUY
-- share the left one, CUSTOMISE/BACK the right. Ability skins are the only mode needing two actions
-- at once, and BACK owns the right slot in customise — so EQUIP and PREVIEW split the left slot in
-- half here, and every other mode restores the authored full-slot geometry via resetCtaSlots.
local function resetCtaSlots()
	if not S.ctaSlot.size then
		return
	end
	if S.actionBtn then
		S.actionBtn.Size, S.actionBtn.Position = S.ctaSlot.size, S.ctaSlot.equipPos
	end
	if S.buyBtn then
		S.buyBtn.Size, S.buyBtn.Position = S.ctaSlot.size, S.ctaSlot.buyPos
	end
end

-- ABILITY SKINS CTA: refreshAbility fills the info panel, then this claims both halves of the left
-- slot — EQUIP on the outer half, PREVIEW on the inner.
local function refreshAbilitySkinCTA()
	local id = S.currentAbility()
	local st = AbilitySkins.stateFor(id)
	setDual(S.rarityText, S.rarityShadow, if st.isNone then "NO SKIN" else `{string.upper(st.rarity)} SKIN · {st.name}`)
	local accent = if st.isNone then SUBTLE else RarityConfig.color(st.rarity)
	S.rarityText.TextColor3 = accent
	if S.cardGlow then S.cardGlow.Color = accent end
	if S.priceLabel then
		S.priceLabel.Text = if not st.owned then "🔒 LOCKED" elseif st.equipped then "EQUIPPED" else "OWNED"
	end

	-- Split the left slot so both fit side by side instead of stacking on top of each other.
	local half = if S.ctaSlot.size then S.ctaSlot.size.X.Scale * 0.48 else 0.23
	local gap = if S.ctaSlot.size then S.ctaSlot.size.X.Scale * 0.04 else 0.02

	S.actionBtn.Visible = true
	S.actionBtn.Size = UDim2.new(half, 0, S.ctaSlot.size and S.ctaSlot.size.Y.Scale or 0.62, 0)
	S.actionBtn.Position = S.ctaSlot.equipPos or S.actionBtn.Position
	if not st.owned then
		S.actionBtn.Text = "🔒 LOCKED"
		S.actionBtn.BackgroundColor3 = Color3.fromRGB(58, 60, 72)
		S.actionBtn.TextColor3 = SUBTLE
	elseif st.equipped then
		S.actionBtn.Text = "EQUIPPED ✓"
		S.actionBtn.BackgroundColor3 = GREEN
		S.actionBtn.TextColor3 = INK
	else
		S.actionBtn.Text = "EQUIP"
		S.actionBtn.BackgroundColor3 = BLUE
		S.actionBtn.TextColor3 = INK
	end

	if S.buyBtn then
		S.buyBtn.Visible = true
		S.buyBtn.Size = S.actionBtn.Size
		S.buyBtn.Position = UDim2.new(
			(S.ctaSlot.equipPos and S.ctaSlot.equipPos.X.Scale or 0) + half + gap, 0,
			(S.ctaSlot.equipPos and S.ctaSlot.equipPos.Y.Scale or 1), 0
		)
		S.buyBtn.Text = "▶ PREVIEW"
		S.buyBtn.BackgroundColor3 = INK2
		S.buyBtn.TextColor3 = TEXT
	end
end

-- A locked skin is focused (tapped in the paint/skins strip): swap the right panel to a BUY view for
-- it — name + rarity/price + a currency BUY button — exactly like a locked kart or ability.
local function refreshSkinBuy(name: string, subtitle: string, accent: Color3, price: number)
	setDual(S.nameLabel, S.nameShadow, name)
	setDual(S.coinsLabel, S.coinsShadow, tostring(Data.coins()))
	setDual(S.rarityText, S.rarityShadow, subtitle)
	S.rarityText.TextColor3 = accent
	if S.cardGlow then S.cardGlow.Color = accent end
	local can = Data.coins() >= price
	if S.priceLabel then S.priceLabel.Text = `⚡ {price}` end
	S.actionBtn.Visible = false
	if S.buyBtn then
		S.buyBtn.Visible = true
		S.buyBtn.Text = "BUY"
		S.buyBtn.BackgroundColor3 = if can then GOLD else Color3.fromRGB(70, 64, 46)
		S.buyBtn.TextColor3 = if can then INK else SUBTLE
	end
end

-- The focused paint is a locked one worth a BUY panel? (owned paints / Default stay on the kart view.)
local function lockedPaintFocus(): { name: string, color: Color3, price: number }?
	if S.subMode ~= "paint" or S.selectedSkin == "Default" or Data.ownsSkin(S.selectedSkin) then
		return nil
	end
	local s = KartShopConfig.skinById(S.selectedSkin)
	return s and { name = s.Name, color = s.Color, price = s.Price }
end

local function lockedModelSkinFocus(): { name: string, rarity: string, price: number }?
	if S.subMode ~= "skins" or S.selectedModelSkin == "Default" or Data.ownsModelSkin(S.selectedModelSkin) then
		return nil
	end
	local desc = S.currentKart()
	local s = desc and KartSkinConfig.skinById(desc.Id, S.selectedModelSkin)
	return s and { name = s.Name, rarity = s.Rarity, price = s.Price }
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
-- focused kart reads cleanly (hovering a tile clears its overlay — wired in makeTile).
function GarageRefresh.styleTiles()
	for _, t in S.kartTiles do
		local sel = t.isSelected and t.isSelected() == true
		if t.selectEffect then
			t.selectEffect.Visible = sel
		end
		if t.hoverBlur then
			t.hoverBlur.Visible = not sel
		end
	end
end

-- Slide the chooser so the selected tile is centred (arrows/selection shouldn't leave it off-screen).
local function scrollToSelected()
	if not S.kartScroll then
		return
	end
	local i = GarageRefresh.selectedTileIndex()
	local entry = i and S.kartTiles[i]
	local tile = entry and entry.btn
	if not (tile and tile:IsA("GuiObject")) then
		return
	end
	task.defer(function()
		local kartScroll = S.kartScroll
		if not kartScroll then
			return
		end
		local window = kartScroll.AbsoluteWindowSize.X
		local canvas = kartScroll.AbsoluteCanvasSize.X
		if window <= 0 or canvas <= window then
			return -- everything fits; nothing to scroll
		end
		local left = (tile.AbsolutePosition.X - kartScroll.AbsolutePosition.X) + kartScroll.CanvasPosition.X
		local target = math.clamp(left + tile.AbsoluteSize.X / 2 - window / 2, 0, canvas - window)
		TweenService:Create(kartScroll, Cfg.UI_TWEEN, { CanvasPosition = Vector2.new(target, 0) }):Play()
	end)
end

-- Customise-rail highlight (Stage 2): PAINT / SKINS / ABILITIES. railKart is the Statistics row's
-- forward arrow, so it lights up in abilities mode rather than on a "stats" sub-mode.
local function styleRailButtons()
	-- Do NOT write colours here. These are authored ImageButtons whose look comes from their gradient,
	-- strokes and text styling; overwriting TextColor3 / stroke Colour with the old palette wrecked
	-- them at runtime. Active state toggles the art's own OuterStroke and nothing else.
	local function sr(b: ImageButton?, active: boolean)
		if not b then
			return
		end
		local stroke = b:FindFirstChild("OuterStroke")
		if stroke and stroke:IsA("UIStroke") then
			stroke.Enabled = active
		end
	end
	local abilities = S.mode == "abilities"
	-- SKINS is the ability-skin entry, and the top tabs can reach the browser straight from the browse
	-- stage — so its holder has to come up in abilities mode even though the customise rail is
	-- otherwise stage-gated. This function owns that holder's visibility (applyStageUI owns the rest).
	local holder = S.railSkins and S.railSkins.Parent
	if holder and holder:IsA("GuiObject") then
		holder.Visible = abilities or S.card.stage == "customise"
	end
	-- PAINT is kart-only; in the ability browser its slot would do nothing, so it stands down and
	-- SKINS takes over as the ability-skin entry.
	if S.railPaint then
		S.railPaint.Visible = not abilities
	end
	sr(S.railPaint, not abilities and S.subMode == "paint")
	sr(S.railSkins, if abilities then S.subMode == "abilitySkins" else S.subMode == "skins")
	sr(S.railKart, abilities and S.subMode ~= "abilitySkins")
end

-- Top mode bar. ABILITIES stays lit across the whole ability browser, skins strip included — the strip
-- is a sub-mode of that browser, not a third place to be.
local function styleTabs()
	local abilities = S.mode == "abilities"
	-- Same contract as styleRailButtons: these are authored buttons, so toggle the art's own OuterStroke
	-- and write NOTHING else. Overwriting colours here wrecks their gradient/stroke styling.
	local function st(b: ImageButton?, active: boolean)
		if not b then
			return
		end
		local stroke = b:FindFirstChild("OuterStroke")
		if stroke and stroke:IsA("UIStroke") then
			stroke.Enabled = active
		end
	end
	st(S.tabKarts, not abilities)
	st(S.tabAbilities, abilities)
end

-- CUSTOMISE only makes sense on an OWNED kart (you can't customise a locked one), so it shows in the
-- browse stage AND only when the focused kart is unlocked; BACK shows in customise. Re-run on every
-- refresh so cycling to a locked/owned kart (or buying one) updates it live.
function GarageRefresh.updateStageButtons()
	local browse = S.card.stage ~= "customise"
	local desc = S.currentKart()
	local owned = desc ~= nil and Data.ownedKartSet()[desc.Id] == true
	if S.card.customiseBtn then
		-- CUSTOMISE targets the focused KART, so it stands down in the ability browser (which the top
		-- tabs can now reach straight from the browse stage).
		S.card.customiseBtn.Visible = browse and owned and S.mode ~= "abilities"
	end
	if S.card.backBtn then
		S.card.backBtn.Visible = not browse
	end
end

function GarageRefresh.refresh()
	resetCtaSlots() -- ability skins halve the left CTA slot; every other mode wants it whole again
	if S.mode == "abilities" then
		refreshAbility()
		if S.subMode == "abilitySkins" then
			refreshAbilitySkinCTA()
		end
	else
		local paint = lockedPaintFocus()
		local model = lockedModelSkinFocus()
		if paint then
			refreshSkinBuy(paint.name, "🔒 PAINT", paint.color, paint.price)
		elseif model then
			refreshSkinBuy(model.name, "🔒 " .. string.upper(model.rarity), RarityConfig.color(model.rarity), model.price)
		else
			refreshKart()
		end
	end
	styleTabs()
	styleRailButtons()
	GarageRefresh.updateStageButtons()
	GarageRefresh.styleTiles()
	scrollToSelected()
end

return GarageRefresh
