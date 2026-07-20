--@title: KartShowcaseController
--[[@description:
	In-world kart showroom. Pressing Karts flies the camera into Workspace.Garage.Podium — a ring of
	podiums (Podium1..N) with the single top-rarity "legendary" kart on the centre piece
	(Podium Legendary). One kart sits per podium in rarity order; the camera orbits from the ring
	centre and looks OUTWARD at the focused podium, and the ‹ › arrows spin it podium-to-podium. Any
	neon on a podium is tinted to its kart's rarity — Mythic cycles a rainbow. Only the focused kart
	is shown (neighbours ghosted) so the hero podium reads cleanly, and the kart can be drag-rotated
	with the cursor / finger. The 3D scene shows through the empty centre of the authored 2D design
	StarterGui.KartsGarage (Title header + a Holder kart picker + a Right panel: name/description, a
	level card, and stat rows). buildHUD reparents those three art frames under one CarFrame, BINDS the
	name/desc/level/stat/picker nodes, and code-builds the chrome the art lacks (currency, close, side
	rail, arrows, Buy/Equip CTA). Everything is client-side (each player sees their own).

	Reads the replicated profile via DataController; talks to KartShopService and KartService
	(KartEquipRequest). Opened by LobbyUIController's Karts button; closed by its own ✕. This
	controller fully owns KartsGarage's visibility (it is intentionally NOT in UI.Huds chrome).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)
local KartShopConfig = require(Config.KartShopConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local RarityConfig = require(Config.RarityConfig)
local Progression = require(Config.Progression)
local Rewards = require(Config.Rewards)
local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local MenuManager = require(Controllers:WaitForChild("Shared"):WaitForChild("MenuManager"))
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))
local ScreenFade = require(Controllers:WaitForChild("Shared"):WaitForChild("ScreenFade"))
local AbilityConfigs = require(Shared.Abilities)
local AbilityShopConfig = require(Config.AbilityShopConfig)
local AbilityPreviews = require(Controllers:WaitForChild("Shared"):WaitForChild("AbilityPreviews"))
local IconBadge = require(Controllers:WaitForChild("Shared"):WaitForChild("IconBadge"))

local KartShowcaseController = {}

local player = Players.LocalPlayer

-- PALETTE -------------------------------------------------------------------
local INK = Color3.fromRGB(14, 16, 24) -- glass base
local INK2 = Color3.fromRGB(26, 30, 44)
local LINE = Color3.fromRGB(70, 80, 112)
local TEXT = Color3.fromRGB(236, 240, 250)
local SUBTLE = Color3.fromRGB(150, 158, 180)
local GOLD = Color3.fromRGB(245, 205, 90)
local GREEN = Color3.fromRGB(100, 215, 140)
local BLUE = Color3.fromRGB(90, 150, 250)
local CYAN = Color3.fromRGB(120, 220, 235)
local RED = Color3.fromRGB(225, 95, 95)
-- Tuning constants + shape maps live in KartShowcaseConfig, and the scripted camera (hero shot,
-- dolly-in, idle drift) lives in GarageCamera — both split out to keep this file focused and under
-- Luau's 200-local cap. Referenced as Cfg.FOO / GarageCamera.foo throughout.
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local GarageCamera = require(script.Parent:WaitForChild("GarageCamera"))
local Data = require(script.Parent:WaitForChild("GarageData"))
local GarageShowroom = require(script.Parent:WaitForChild("GarageShowroom"))
local AbilitySkins = require(script.Parent:WaitForChild("GarageAbilitySkins"))

type Pad = {
	model: Model,
	rarity: string,
	rainbow: boolean,
	center: Vector3, -- world point the kart sits on (Kart Spawn X/Z, Upper Part top Y) at rest
	baseHalfHeight: number, -- S=1 half-height of the placed kart (re-ground on scale)
	centerOffXZ: Vector3?, -- pivot→bbox-centre offset in the pivot's frame; keeps the VISIBLE kart centred as it spins
	faceYaw: number, -- base yaw so the kart faces this pad's camera (spin is added on top)
	yawFix: number, -- per-template correction: the Body's forward yaw within the model's baked pivot frame

	outward: Vector3, -- flat unit dir from ring centre to this pad (drives the hero-shot framing per stage)
	back: number, -- base camera distance for this pad; the stage adds OVERVIEW_ADD / CUSTOMISE_ADD
	camCF: CFrame, -- hero shot framing this pad (recomputed for the active stage)
	neon: { BasePart }, -- LED parts tinted to the kart's rarity
	decals: { [Instance]: number }, -- platform car-image decals hidden while open
	kart: Model?,
	upper: Model?, -- the podium's "Upper Part" (the disc that rises on the reveal)
	upperOrigCF: CFrame?, -- Upper Part's resting pivot (restored after the reveal)
	riseOffset: number, -- current reveal Y offset (Cfg.RISE_DROP..0), applied to kart + Upper Part
	riseYaw: number, -- current reveal yaw, eased to 0
	riseStart: number?, -- os.clock() this pad's rise began (nil = at rest); staggered on open, refired on switch
	riseDur: number?, -- seconds for this pad's current rise (open cascade uses Cfg.RISE_TIME, a switch is faster)
}

local roster: { any } = {}
local abilityRoster: { string } = {} -- player-facing ability ids (the ABILITIES tab browses these)
local abilityIndex = 1
local previewToken = 0 -- cancels a stale "restore chrome after preview" when a newer preview supersedes it
local statMax = { Speed = 1, Accel = 1, Brake = 1 }

local index = 1
local mode = "karts" -- "karts" | "abilities"
local setMode -- forward decl: buildHUD/Open call it; it's defined above refresh/rebuildChooser
local refresh -- forward decl: setMode() calls it before its definition
local rebuildChooser -- forward decl: setMode() calls it before its definition
local selectedSkin = "Default" -- focused kart's previewed PAINT
local selectedModelSkin = "Default" -- focused kart's previewed MODEL skin
local subMode = "karts" -- lower pane on the KARTS tab: "karts" (stats) | "paint" (colours) | "skins" (model swaps)
local open = false

-- The 3D scene (podium ring, kart placement, turntable, rise-reveal) + its state live in
-- GarageShowroom; this controller owns `index` and feeds it in. focusedPad/focusedKart are thin
-- queries over the focused pad so the rest of the file reads unchanged.
local function focusedPad(): Pad?
	return GarageShowroom.pad(index)
end
local function focusedKart(): Model?
	return GarageShowroom.kart(index)
end

-- Hero-shot CFrame for a pad at the active stage's distance: browse pulls back, customise moves in.
-- (card.stage holds the stage; bundled in `card` to stay under Luau's 200-local cap.)
-- Distance multiplier from the footprint of the kart ACTUALLY on the pad — measured off the placed
-- model, so a model skin that's a different size re-frames without knowing skin ids. Length dominates
-- a 3/4 shot, so this is the XZ diagonal, not the full 3D one. 1.0 (no change) until a kart is placed.
local function padFit(pad: Pad): number
	local kart = pad.kart
	if not kart or not kart.Parent then
		return 1
	end
	local _, size = kart:GetBoundingBox()
	local footprint = Vector3.new(size.X, 0, size.Z).Magnitude
	if footprint < 1e-3 then
		return 1
	end
	-- Damp toward 1.0 so the framing tracks size without matching it stud-for-stud.
	local raw = footprint / Cfg.CAM_FIT_REFERENCE
	return math.clamp(1 + (raw - 1) * Cfg.CAM_FIT_STRENGTH, Cfg.CAM_FIT_MIN, Cfg.CAM_FIT_MAX)
end

local function padCamCF(pad: Pad, closeUp: boolean): CFrame
	local fit = padFit(pad)
	-- Hand the same fit to the camera so ability-preview lens moves scale too (cam.push/pull/kick
	-- are authored in absolute studs). Done here because EVERY re-frame path goes through padCamCF,
	-- so the two can't drift apart.
	GarageCamera.setFit(fit)
	local back = (pad.back + (if closeUp then Cfg.CUSTOMISE_ADD else Cfg.OVERVIEW_ADD)) * fit
	return GarageCamera.podiumCamera(pad.center, pad.outward, back)
end

-- UI refs (bound to the authored StarterGui.KartsGarage in buildHUD)
local screen: ScreenGui -- the authored KartsGarage ScreenGui
local group: CanvasGroup -- wraps CarFrame so open/close + cinematic dim the whole HUD at once
local carFrame: Frame
local kartParts: { GuiObject } = {} -- KARTS-tab-only regions, hidden while the ABILITIES codex shows
local tabKarts: TextButton
local tabAbilities: TextButton
local nameLabel: TextLabel
local nameShadow: TextLabel?
local rarityText: TextLabel
local rarityShadow: TextLabel?
local cardGlow: UIStroke?
local statBars: { [string]: { value: TextLabel?, shadow: TextLabel? } } = {} -- stat key -> its row's value labels
local actionBtn: TextButton -- EQUIP CTA (owned karts)
local buyBtn: TextButton? -- BUY CTA (locked karts / abilities)
local priceLabel: TextLabel? -- price / OWNED / EQUIPPED readout
local descLabel: TextLabel? -- kart / ability description (Right.Top)
local descShadow: TextLabel?
local iconLabel: ImageLabel? -- ability icon (abilities tab only)
local chooserTemplate: Instance? -- authored KartUnLocked tile, cloned per owned-kart / ability / paint / skin tile
local chooserTemplateLocked: Instance? -- authored KartLocked tile (has LockedIcon), cloned per locked kart
-- Kart level card + Overview/Statistics popups (KARTS tab). Bundled into ONE table to stay under
-- Luau's 200-local module limit; fields are created-if-missing in buildLevelUI. `bits` = card nodes.
local card: { [string]: any } = { bits = {} }
local coinsLabel: TextLabel
local coinsShadow: TextLabel?
local kartScroll: ScrollingFrame -- KartList's inner scroll: the SHARED chooser (karts/abilities/paint/skins)
local kartListPanel: Frame?
local skinStripPanel: Frame?
local railKart: TextButton
local railPaint: TextButton
local railSkins: TextButton
local railAbilitySkins: TextButton? -- cloned from the authored SkinButton; the design ships no 4th rail slot
local kartTiles: { [number]: any } = {} -- bottom chooser rail (per-tile: btn, selectEffect, hoverBlur, isSelected, …)

-- DATA HELPERS --------------------------------------------------------------

local function currentAbility(): string?
	return abilityRoster[abilityIndex]
end

-- Paint the level badge + XP bar + next-reward line for the focused kart (KARTS tab).
local function updateLevelCard(kartId: string)
	local lvl = Data.kartLevelOf(kartId)
	local xp = Data.kartXpOf(kartId)
	local need = Progression.xpToNext(lvl)
	if card.levelBadge then
		card.levelBadge.Text = "LV " .. lvl
	end
	if card.xpFill then
		card.xpFill.Size = UDim2.new(math.clamp(if need > 0 then xp / need else 0, 0, 1), 0, 1, 0)
	end
	if card.xpText then
		card.xpText.Text = `{xp} / {need}`
	end
	if card.rewardLine then
		card.rewardLine.Text = `Next: LV {lvl + 1} · +{Rewards.KartLevelUpVolts or 0} Volts`
	end
end

local function wrap(i: number): number
	-- Only the first #roster pads hold a kart; cycling stays within those.
	local n = math.max(math.min(GarageShowroom.count(), #roster), 1)
	return ((i - 1) % n) + 1
end

local function currentKart()
	return roster[index]
end

-- First unlocked kart in ring order, so the garage opens on a kart the player can actually drive
-- instead of a locked silhouette they'd have to scroll past. Falls back to pad 1 if none are owned.
local function firstOwnedIndex(): number
	local owned = Data.ownedKartSet()
	for i, desc in roster do
		if owned[desc.Id] == true then
			return i
		end
	end
	return 1
end

-- What the garage focuses on open: the kart you're actually driving, so it matches the lobby and
-- the loadout you'd race with. Falls back to the first owned kart when the equipped one isn't in
-- the roster (a skin-only model, or data drift).
local function defaultIndex(): number
	local equipped = Data.equippedKart()
	if equipped then
		local owned = Data.ownedKartSet()
		for i, desc in roster do
			if desc.Id == equipped and owned[desc.Id] == true then
				return i
			end
		end
	end
	return firstOwnedIndex()
end

-- The ability section is gated behind owning the focused kart: a locked kart has no ABILITIES tab
-- until it's bought.
-- SHOWROOM ------------------------------------------------------------------

local function replaceFocusedSkin(skinId: string)
	local pad = focusedPad()
	if not pad then
		return
	end
	if pad.kart then
		pad.kart:Destroy()
	end
	pad.kart, pad.baseHalfHeight = GarageShowroom.placeKart(currentKart().Id, pad, skinId, Data.equippedModelSkinOf(currentKart().Id))
end

-- Re-place the focused kart on a different MODEL skin (preview or equip); keeps the current paint.
-- A model skin swaps the whole body, so the footprint changes and the hero shot has to re-frame —
-- glide there rather than cut, since the player is mid-browse. (Paint skins don't resize, so
-- replaceFocusedSkin above needs none of this.)
local function replaceFocusedModelSkin(modelSkinId: string)
	local pad = focusedPad()
	if not pad then
		return
	end
	if pad.kart then
		pad.kart:Destroy()
	end
	pad.kart, pad.baseHalfHeight = GarageShowroom.placeKart(currentKart().Id, pad, selectedSkin, modelSkinId)
	pad.camCF = padCamCF(pad, card.stage == "customise")
	GarageCamera.moveTo(pad.camCF)
end

-- Camera moves are owned by GarageCamera; these thin wrappers just feed it the focused pad's hero
-- shot. enterRoom = dolly-in on open, moveCameraToFocus = glide on arrow/selection change, exitRoom
-- = snap back to the lobby (hidden under Close's fade).
local function enterRoom()
	local pad = focusedPad()
	if pad then
		GarageCamera.enter(pad.camCF)
	end
end

local function moveCameraToFocus()
	local pad = focusedPad()
	if pad then
		GarageCamera.moveTo(pad.camCF)
	end
end

local function exitRoom()
	GarageCamera.exit()
end

-- UI BUILD HELPERS ----------------------------------------------------------

local function corner(inst: Instance, r: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, r)
	c.Parent = inst
	return c
end

local function stroke(inst: Instance, color: Color3, thickness: number, transparency: number?): UIStroke
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.Transparency = transparency or 0
	s.Parent = inst
	return s
end

local function gradient(inst: Instance, a: Color3, b: Color3, rot: number): UIGradient
	local g = Instance.new("UIGradient")
	g.Color = ColorSequence.new(a, b)
	g.Rotation = rot
	g.Parent = inst
	return g
end

local function pad(inst: Instance, p: number)
	local u = Instance.new("UIPadding")
	u.PaddingLeft = UDim.new(0, p)
	u.PaddingRight = UDim.new(0, p)
	u.PaddingTop = UDim.new(0, p)
	u.PaddingBottom = UDim.new(0, p)
	u.Parent = inst
end

local function label(parent: Instance, text: string, size: UDim2, pos: UDim2, font: Enum.Font, color: Color3): TextLabel
	local l = Instance.new("TextLabel")
	l.Size = size
	l.Position = pos
	l.BackgroundTransparency = 1
	l.Text = text
	l.TextColor3 = color
	l.TextScaled = true
	l.Font = font
	l.Parent = parent
	return l
end

-- A frosted glass panel.
local function glass(parent: Instance, size: UDim2, pos: UDim2, anchor: Vector2): Frame
	local f = Instance.new("Frame")
	f.Size = size
	f.Position = pos
	f.AnchorPoint = anchor
	f.BackgroundColor3 = INK
	f.BackgroundTransparency = 0.12
	corner(f, 16)
	gradient(f, Color3.fromRGB(40, 46, 66), INK, 90)
	stroke(f, LINE, 1.5, 0.2)
	f.Parent = parent
	return f
end

-- A circular glass icon button with hover/press feel.
local function iconButton(parent: Instance, glyph: string, size: UDim2, pos: UDim2, anchor: Vector2, onClick: () -> ()): TextButton
	local b = Instance.new("TextButton")
	b.Size = size
	b.Position = pos
	b.AnchorPoint = anchor
	b.BackgroundColor3 = INK
	b.BackgroundTransparency = 0.12
	b.Text = glyph
	b.TextScaled = true
	b.Font = Enum.Font.GothamBlack
	b.TextColor3 = TEXT
	b.AutoButtonColor = false
	corner(b, 200)
	stroke(b, LINE, 1.5, 0.2)
	pad(b, 8)
	b.Parent = parent
	UIAnim.bindButton(b)
	b.Activated:Connect(onClick)
	return b
end

-- INTERACTION ---------------------------------------------------------------

-- Focus a pad: glide the camera to it, reveal only its kart, reset the turntable, refresh HUD. `rise`
-- re-plays the down→up pop for the newly-focused kart (every switch); the open cascade drives its own.
local function show(i: number, rise: boolean?)
	if GarageShowroom.count() == 0 then
		return
	end
	index = wrap(i)
	local pad = focusedPad()
	if pad then
		selectedSkin = Data.equippedSkinOf(currentKart().Id)
		selectedModelSkin = Data.equippedModelSkinOf(currentKart().Id)
		pad.camCF = padCamCF(pad, card.stage == "customise") -- frame at the active stage's distance
	end
	GarageShowroom.resetTurntable()
	GarageShowroom.applyFocusVisibility()
	moveCameraToFocus()
	if rise and pad then
		GarageShowroom.triggerRise(pad, Cfg.SWITCH_RISE_TIME)
	end
	KartShowcaseController._refresh()
end

-- Style the ABILITIES tab per ownership of the focused kart: a padlock + dimmed text when it's locked.
local function styleAbilitiesTabLock()
	if not tabAbilities then
		return
	end
	-- Abilities are a self-contained browser now (buy/preview), not gated on kart ownership.
	tabAbilities.Text = "ABILITIES"
	tabAbilities.TextTransparency = 0
end

function setMode(m: string)
	mode = m
	subMode = "karts" -- a tab switch always lands on STATS; the PAINT/SKINS sub-modes are opt-in per open
	KartShowcaseController.setCinematic(false) -- a tab switch cancels any in-progress preview clean-view
	local abilities = m == "abilities"
	if not abilities then
		GarageShowroom.setPreviewOffset(nil) -- clear any leftover ability-preview pose so the kart sits flat
	end
	-- The kart-only sub-mode rail hides on ABILITIES; the InfoPanel + bottom chooser are SHARED and swap content.
	for _, part in kartParts do
		part.Visible = not abilities
	end
	local statHolder = carFrame and carFrame:FindFirstChild("StatHolder", true)
	if statHolder and statHolder:IsA("GuiObject") then
		statHolder.Visible = false -- replaced by the level card + Overview popup
	end
	for _, bit in card.bits do
		bit.Visible = not abilities -- level badge / xp bar / reward line / Overview + Statistics buttons
	end
	if abilities then
		if card.overviewPopup then
			card.overviewPopup.Visible = false
		end
		if card.statsPopup then
			card.statsPopup.Visible = false
		end
	end
	-- Right.Top (name/desc/icon) is shared by both modes; keep it visible and let refresh fill it.
	if descLabel then descLabel.Visible = true end
	if iconLabel then iconLabel.Visible = true end
	rebuildChooser()
	if tabKarts and tabAbilities then
		tabKarts.BackgroundColor3 = if abilities then INK2 else BLUE
		tabKarts.TextColor3 = if abilities then SUBTLE else INK
		tabAbilities.BackgroundColor3 = if abilities then BLUE else INK2
		tabAbilities.TextColor3 = if abilities then INK else SUBTLE
	end
	refresh()
end

-- Preview the ability's real effect on the focused kart (reuses the AbilityPreviews engine that
-- AbilityLoadoutPanel used). `cinematic` clears the HUD chrome for the duration.
local function previewAbilityLocal(id: string, cinematic: boolean?)
	local kart = focusedKart()
	if not kart then
		return
	end
	local desc = AbilityConfigs.get(id)
	AbilityPreviews.play(id, kart, {
		color = (desc and Cfg.SHAPE_COLOR[desc.Shape or "self"]) or BLUE,
		shape = desc and desc.Shape,
		setOffset = function(cf: CFrame?)
			GarageShowroom.setPreviewOffset(cf)
		end,
		hold = GarageShowroom.holdFacing,
		cam = GarageCamera.setPreview,
		aim = GarageCamera.setPreviewAim,
		preview = desc and (desc :: any).Preview,
	})
	if cinematic then
		KartShowcaseController.setCinematic(true)
		previewToken += 1
		local token = previewToken
		-- Same skin the preview will resolve its shot from, so the clean-view holds for the variant's
		-- length rather than the base ability's.
		task.delay(AbilityPreviews.duration(id, AbilityPreviews.skinOf(kart, id)), function()
			if previewToken == token then
				KartShowcaseController.setCinematic(false)
			end
		end)
	end
end

-- Preview the focused ability wearing the SELECTED skin rather than the equipped one, so a skin can
-- be looked at before committing. Ability VFX read the skin off the kart's Skin_<abilityId> attribute
-- (KartService spawn stamps it from saved data); the podium kart is display-only, so stamping the
-- selection here is safe and needs no restore — every refresh re-stamps.
local function previewAbilitySkin()
	local id = currentAbility()
	if not id then
		return
	end
	local kart = focusedKart()
	if kart then
		local sel = AbilitySkins.selected
		kart:SetAttribute("Skin_" .. id, if sel == "Default" then nil else sel)
	end
	previewAbilityLocal(id, true)
end

local function onAction()
	if mode == "abilities" and subMode == "abilitySkins" then
		AbilitySkins.equip(currentAbility()) -- equip only; PREVIEW is its own button
		return
	end
	if mode == "abilities" then
		local id = currentAbility()
		if not id then
			return
		end
		if Data.ownedAbilitySet()[id] then
			previewAbilityLocal(id, true) -- owned → preview the effect
		else
			local price = AbilityShopConfig.Prices[id] or AbilityShopConfig.DefaultPrice
			if Data.coins() >= price then
				Network:FireServer("AbilityBuyRequest", id)
			end
		end
		return
	end
	-- On the PAINT/SKINS sub-tabs, a focused locked skin owns the BUY button: spend currency to unlock
	-- it (global unlock), mirroring the kart/ability buy. Equipping stays a separate tap on the tile.
	if subMode == "paint" and selectedSkin ~= "Default" and not Data.ownsSkin(selectedSkin) then
		local s = KartShopConfig.skinById(selectedSkin)
		if s and Data.coins() >= s.Price then
			Network:FireServer("KartSkinBuyRequest", selectedSkin)
		end
		return
	elseif subMode == "skins" and selectedModelSkin ~= "Default" and not Data.ownsModelSkin(selectedModelSkin) then
		local d = currentKart()
		local s = d and KartSkinConfig.skinById(d.Id, selectedModelSkin)
		if s and Data.coins() >= s.Price then
			Network:FireServer("KartModelSkinBuyRequest", d.Id, selectedModelSkin)
		end
		return
	end
	local desc = currentKart()
	if not desc then
		return
	end
	local kartId = desc.Id
	local owned = Data.ownedKartSet()[kartId] == true
	if not owned then
		if Data.coins() >= (KartShopConfig.priceOf(kartId) or math.huge) then
			Network:FireServer("KartBuyRequest", kartId)
		end
	elseif DataController:Get("EquippedKart") ~= kartId then
		Network:FireServer("KartEquipRequest", kartId)
	end
end

-- SKIN / PAINT SELECT --------------------------------------------------------
-- Paint (colour) and model-skin (full model) both preview on the podium and equip if owned. The
-- cells are cloned from the shared CarTemplate in buildPaintTiles/buildSkinTiles (same strip as karts).
local function selectPaint(kartId: string, skinId: string, ownedKart: boolean, owned: boolean)
	if owned and ownedKart then
		-- Owned: equip, and re-tapping the equipped paint takes it back OFF (Default). One per kart.
		local target = if skinId ~= "Default" and Data.equippedSkinOf(kartId) == skinId then "Default" else skinId
		selectedSkin = target
		replaceFocusedSkin(target)
		GarageShowroom.applyFocusVisibility()
		Network:FireServer("KartSkinEquipRequest", kartId, target)
	else
		-- Locked (or kart not owned): just preview + focus it so the right panel offers BUY.
		selectedSkin = skinId
		replaceFocusedSkin(skinId)
		GarageShowroom.applyFocusVisibility()
	end
	KartShowcaseController._refresh()
end

local function selectModelSkin(kartId: string, skinId: string, ownedKart: boolean, owned: boolean)
	if owned and ownedKart then
		-- Owned: equip, and re-tapping the equipped skin dequips it back to the kart's own model.
		local target = if skinId ~= "Default" and Data.equippedModelSkinOf(kartId) == skinId then "Default" else skinId
		selectedModelSkin = target
		replaceFocusedModelSkin(target)
		GarageShowroom.applyFocusVisibility()
		Network:FireServer("KartModelSkinEquipRequest", kartId, target)
	else
		-- Locked: preview the model swap + focus it so the right panel offers BUY.
		selectedModelSkin = skinId
		replaceFocusedModelSkin(skinId)
		GarageShowroom.applyFocusVisibility()
	end
	KartShowcaseController._refresh()
end

-- REFRESH -------------------------------------------------------------------

local function setDual(labelInst: TextLabel?, shadowInst: TextLabel?, text: string)
	if labelInst then labelInst.Text = text end
	if shadowInst then shadowInst.Text = text end
end

-- Tile art for a base kart. `desc.Icon` is an EMOJI glyph ("🚗"), never an asset — passing it as the
-- image made IconBadge set label.Image = "🚗", so the slot rendered blank. So: the kart's own Image
-- if it has one, else borrow an icon off one of its skins (most karts have a rendered skin but no art
-- of their own), else nil so the slot keeps the template's authored art.
local function kartTileImage(desc): string?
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

-- Authored art nests a visible label beside a "Shadow" twin; grab the visible one to bind values to.
local function firstLabelExcept(parent: Instance?, exceptName: string): TextLabel?
	if not parent then
		return nil
	end
	for _, c in parent:GetChildren() do
		if c:IsA("TextLabel") and c.Name ~= exceptName then
			return c :: TextLabel
		end
	end
	return nil
end

local function setStat(name: string, value: number)
	local row = statBars[name]
	if not row then
		return
	end
	setDual(row.value, row.shadow, tostring(math.floor(value)))
end

local function refreshKart()
	local desc = currentKart()
	if not desc then
		return
	end
	local kartId = desc.Id
	local owned = Data.ownedKartSet()[kartId] == true
	local equipped = DataController:Get("EquippedKart") == kartId
	local rarity = RarityConfig.color(desc.Rarity)

	setDual(nameLabel, nameShadow, desc.Name)
	setDual(coinsLabel, coinsShadow, tostring(Data.coins()))
	setDual(descLabel, descShadow, desc.Description or "")
	if iconLabel then
		-- Same split as the tiles: desc.Icon is an emoji, not an asset, so it must not go in the
		-- image slot. Falls back to a skin's icon when the kart has no art of its own.
		IconBadge.apply(iconLabel, kartTileImage(desc), desc.Icon or "🏎️")
	end
	if cardGlow then
		cardGlow.Color = rarity
	end

	if owned then
		setDual(rarityText, rarityShadow, string.upper(desc.Rarity))
		rarityText.TextColor3 = rarity
	else
		setDual(rarityText, rarityShadow, "🔒 LOCKED")
		rarityText.TextColor3 = Color3.fromRGB(230, 180, 180)
	end

	setStat("Speed", desc.BaseTopSpeed)
	setStat("Accel", desc.BaseAccel)
	setStat("Brake", desc.BrakeAccel)
	setStat("Mass", desc.Mass or 0)

	-- Locked karts show BUY + price; owned karts show EQUIP. One slot, toggled by ownership.
	if not owned then
		local price = KartShopConfig.priceOf(kartId) or 0
		local can = Data.coins() >= price
		if priceLabel then priceLabel.Text = `⚡ {price}` end
		actionBtn.Visible = false
		if buyBtn then
			buyBtn.Visible = true
			buyBtn.Text = "BUY"
			buyBtn.BackgroundColor3 = if can then GOLD else Color3.fromRGB(70, 64, 46)
			buyBtn.TextColor3 = if can then INK else SUBTLE
		end
	else
		if buyBtn then buyBtn.Visible = false end
		actionBtn.Visible = true
		if equipped then
			if priceLabel then priceLabel.Text = "EQUIPPED ✓" end
			actionBtn.Text = "EQUIPPED ✓"
			actionBtn.BackgroundColor3 = GREEN
			actionBtn.TextColor3 = INK
		else
			if priceLabel then priceLabel.Text = "OWNED" end
			actionBtn.Text = "EQUIP"
			actionBtn.BackgroundColor3 = BLUE
			actionBtn.TextColor3 = INK
		end
	end

	updateLevelCard(kartId) -- level badge / XP bar / next-reward line

	-- The customise-rail highlight (PAINT / SKINS / ABILITIES) + the bottom strip's tile highlight and
	-- auto-scroll are applied by the shared styleRailButtons()/styleTiles()/scrollToSelected() in the
	-- refresh dispatcher, so they run for both the karts and abilities views.
	styleAbilitiesTabLock()
end

-- ABILITIES tab: fill the SHARED InfoPanel + chooser with the focused ability instead of a kart.
local function refreshAbility()
	local id = currentAbility()
	if not id then
		return
	end
	local desc = AbilityConfigs.get(id)
	if not desc then
		return
	end
	local owned = Data.ownedAbilitySet()[id] == true
	local shape = desc.Shape or "self"
	local shapeColor = Cfg.SHAPE_COLOR[shape] or SUBTLE

	setDual(nameLabel, nameShadow, desc.Name)
	setDual(rarityText, rarityShadow, `{Cfg.SHAPE_LABEL[shape] or string.upper(shape)} · {math.floor(desc.Cooldown or 0)}s`)
	rarityText.TextColor3 = shapeColor
	if cardGlow then cardGlow.Color = shapeColor end
	setDual(coinsLabel, coinsShadow, tostring(Data.coins()))
	if iconLabel then IconBadge.apply(iconLabel, desc.Image, desc.Icon or "❓") end
	setDual(descLabel, descShadow, desc.Description or "")

	if not owned then
		local price = AbilityShopConfig.Prices[id] or AbilityShopConfig.DefaultPrice
		local can = Data.coins() >= price
		if priceLabel then priceLabel.Text = `⚡ {price}` end
		actionBtn.Visible = false
		if buyBtn then
			buyBtn.Visible = true
			buyBtn.Text = "BUY"
			buyBtn.BackgroundColor3 = if can then GOLD else Color3.fromRGB(70, 64, 46)
			buyBtn.TextColor3 = if can then INK else SUBTLE
		end
	else
		if buyBtn then buyBtn.Visible = false end
		actionBtn.Visible = true
		if priceLabel then priceLabel.Text = "OWNED" end
		actionBtn.Text = "▶ PREVIEW"
		actionBtn.BackgroundColor3 = BLUE
		actionBtn.TextColor3 = INK
	end
end

-- The authored CTA has TWO slots, each holding a mutually-exclusive pair at equal ZIndex: EQUIP/BUY
-- share the left one, CUSTOMISE/BACK the right. Ability skins are the only mode needing two actions
-- at once, and BACK owns the right slot in customise — so EQUIP and PREVIEW split the left slot in
-- half here, and every other mode restores the authored full-slot geometry via resetCtaSlots.
local ctaSlot: { [string]: any } = {}
local function resetCtaSlots()
	if not ctaSlot.size then
		return
	end
	if actionBtn then
		actionBtn.Size, actionBtn.Position = ctaSlot.size, ctaSlot.equipPos
	end
	if buyBtn then
		buyBtn.Size, buyBtn.Position = ctaSlot.size, ctaSlot.buyPos
	end
end

-- ABILITY SKINS CTA: refreshAbility fills the info panel, then this claims both halves of the left
-- slot — EQUIP on the outer half, PREVIEW on the inner.
local function refreshAbilitySkinCTA()
	local id = currentAbility()
	local st = AbilitySkins.stateFor(id)
	setDual(rarityText, rarityShadow, if st.isNone then "NO SKIN" else `{string.upper(st.rarity)} SKIN · {st.name}`)
	local accent = if st.isNone then SUBTLE else RarityConfig.color(st.rarity)
	rarityText.TextColor3 = accent
	if cardGlow then cardGlow.Color = accent end
	if priceLabel then
		priceLabel.Text = if not st.owned then "🔒 LOCKED" elseif st.equipped then "EQUIPPED" else "OWNED"
	end

	-- Split the left slot so both fit side by side instead of stacking on top of each other.
	local half = if ctaSlot.size then ctaSlot.size.X.Scale * 0.48 else 0.23
	local gap = if ctaSlot.size then ctaSlot.size.X.Scale * 0.04 else 0.02

	actionBtn.Visible = true
	actionBtn.Size = UDim2.new(half, 0, ctaSlot.size and ctaSlot.size.Y.Scale or 0.62, 0)
	actionBtn.Position = ctaSlot.equipPos or actionBtn.Position
	if not st.owned then
		actionBtn.Text = "🔒 LOCKED"
		actionBtn.BackgroundColor3 = Color3.fromRGB(58, 60, 72)
		actionBtn.TextColor3 = SUBTLE
	elseif st.equipped then
		actionBtn.Text = "EQUIPPED ✓"
		actionBtn.BackgroundColor3 = GREEN
		actionBtn.TextColor3 = INK
	else
		actionBtn.Text = "EQUIP"
		actionBtn.BackgroundColor3 = BLUE
		actionBtn.TextColor3 = INK
	end

	if buyBtn then
		buyBtn.Visible = true
		buyBtn.Size = actionBtn.Size
		buyBtn.Position = UDim2.new(
			(ctaSlot.equipPos and ctaSlot.equipPos.X.Scale or 0) + half + gap, 0,
			(ctaSlot.equipPos and ctaSlot.equipPos.Y.Scale or 1), 0
		)
		buyBtn.Text = "▶ PREVIEW"
		buyBtn.BackgroundColor3 = INK2
		buyBtn.TextColor3 = TEXT
	end
end

-- A locked skin is focused (tapped in the paint/skins strip): swap the right panel to a BUY view for
-- it — name + rarity/price + a currency BUY button — exactly like a locked kart or ability.
local function refreshSkinBuy(name: string, subtitle: string, accent: Color3, price: number)
	setDual(nameLabel, nameShadow, name)
	setDual(coinsLabel, coinsShadow, tostring(Data.coins()))
	setDual(rarityText, rarityShadow, subtitle)
	rarityText.TextColor3 = accent
	if cardGlow then cardGlow.Color = accent end
	local can = Data.coins() >= price
	if priceLabel then priceLabel.Text = `⚡ {price}` end
	actionBtn.Visible = false
	if buyBtn then
		buyBtn.Visible = true
		buyBtn.Text = "BUY"
		buyBtn.BackgroundColor3 = if can then GOLD else Color3.fromRGB(70, 64, 46)
		buyBtn.TextColor3 = if can then INK else SUBTLE
	end
end

-- The focused paint is a locked one worth a BUY panel? (owned paints / Default stay on the kart view.)
local function lockedPaintFocus(): { name: string, color: Color3, price: number }?
	if subMode ~= "paint" or selectedSkin == "Default" or Data.ownsSkin(selectedSkin) then
		return nil
	end
	local s = KartShopConfig.skinById(selectedSkin)
	return s and { name = s.Name, color = s.Color, price = s.Price }
end

local function lockedModelSkinFocus(): { name: string, rarity: string, price: number }?
	if subMode ~= "skins" or selectedModelSkin == "Default" or Data.ownsModelSkin(selectedModelSkin) then
		return nil
	end
	local desc = currentKart()
	local s = desc and KartSkinConfig.skinById(desc.Id, selectedModelSkin)
	return s and { name = s.Name, rarity = s.Rarity, price = s.Price }
end

-- The one bottom tile currently selected (kart index / ability index / chosen paint / chosen skin).
local function selectedTileIndex(): number?
	for i, t in kartTiles do
		if t.isSelected and t.isSelected() then
			return i
		end
	end
	return nil
end

-- Highlight the selected tile with the authored SelectEffect glow; blur the rest with HoverOnBlur so
-- the focused kart reads cleanly (hovering a tile clears its blur — wired in makeTile).
local function styleTiles()
	for _, t in kartTiles do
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
	if not kartScroll then
		return
	end
	local i = selectedTileIndex()
	local entry = i and kartTiles[i]
	local tile = entry and entry.btn
	if not (tile and tile:IsA("GuiObject")) then
		return
	end
	task.defer(function()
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

-- Customise-rail highlight (Stage 2): PAINT / SKINS / ABILITIES. railKart is repurposed to the
-- Abilities button, so it lights up in abilities mode rather than on a "stats" sub-mode.
local function styleRailButtons()
	local function sr(b: TextButton?, active: boolean)
		if not b then
			return
		end
		b.BackgroundColor3 = if active then BLUE else INK2
		b.TextColor3 = if active then INK else SUBTLE
	end
	sr(railPaint, mode == "karts" and subMode == "paint")
	sr(railSkins, mode == "karts" and subMode == "skins")
	sr(railKart, mode == "abilities" and subMode ~= "abilitySkins")
	sr(railAbilitySkins, mode == "abilities" and subMode == "abilitySkins")
end

-- CUSTOMISE only makes sense on an OWNED kart (you can't customise a locked one), so it shows in the
-- browse stage AND only when the focused kart is unlocked; BACK shows in customise. Re-run on every
-- refresh so cycling to a locked/owned kart (or buying one) updates it live.
local function updateStageButtons()
	local browse = card.stage ~= "customise"
	local desc = currentKart()
	local owned = desc ~= nil and Data.ownedKartSet()[desc.Id] == true
	if card.customiseBtn then
		card.customiseBtn.Visible = browse and owned
	end
	if card.backBtn then
		card.backBtn.Visible = not browse
	end
end

function refresh()
	resetCtaSlots() -- ability skins halve the left CTA slot; every other mode wants it whole again
	if mode == "abilities" then
		refreshAbility()
		if subMode == "abilitySkins" then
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
	styleRailButtons()
	updateStageButtons()
	styleTiles()
	scrollToSelected()
end
KartShowcaseController._refresh = refresh

-- CHOOSER (bottom rail) — rebuilt for the active tab: kart tiles vs ability tiles, sharing kartTiles.
local function clearChooser()
	if not kartScroll then
		return
	end
	for _, c in kartScroll:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
	table.clear(kartTiles)
end

local function showAbility(i: number)
	if #abilityRoster == 0 then
		return
	end
	abilityIndex = ((i - 1) % #abilityRoster) + 1
	refresh()
end

-- One chooser tile = a CarTemplate clone with title/subtitle/icon + a select closure. Every tab
-- (karts / abilities / paint / skins) builds through this so styling, arrows and scroll stay uniform.
local function makeTile(order: number, title: string, sub: string, opts: { image: string?, emoji: string?, tint: Color3?, keepBg: boolean?, clearImage: boolean?, template: Instance?, accent: Color3, locked: boolean, selected: () -> boolean, activate: () -> () })
	local tmpl = (opts.template or chooserTemplate) :: any
	local tile = tmpl:Clone() :: any
	tile.Name = "Tile" .. order
	tile.Visible = true
	tile.LayoutOrder = order
	-- Authored tile: name in NameTag.KartName, thumbnail = Icon, glow = Effect.SelectEffect,
	-- blur overlay = HoverOnBlur (LockedIcon is baked into the KartLocked template). The
	-- template is shared by kart / ability / paint / skin tiles, hence `Icon`, not `KartIcon`.
	local nameTag = tile:FindFirstChild("NameTag")
	local kartName = nameTag and nameTag:FindFirstChild("KartName")
	if kartName then
		setDual(kartName:FindFirstChild("Title") :: TextLabel?, kartName:FindFirstChild("Shadow") :: TextLabel?, title)
	end
	local icon = tile:FindFirstChild("Icon")
	if icon then
		if opts.clearImage and icon:IsA("ImageLabel") then
			icon.Image = "" -- paint swatch: pure colour, not a thumbnail
		end
		if opts.image or opts.emoji then
			IconBadge.apply(icon, opts.image, opts.emoji or "")
		end
		if opts.tint then
			icon.BackgroundColor3 = opts.tint
			icon.BackgroundTransparency = 0
		end
	end
	local effect = nameTag and nameTag:FindFirstChild("Effect")
	local selectEffect = effect and effect:FindFirstChild("SelectEffect")
	if selectEffect then
		selectEffect.Visible = false
	end
	local hoverBlur = nameTag and nameTag:FindFirstChild("HoverOnBlur")
	-- Transparent hit button over the authored Frame tile: clicks + hover-clears-blur + press feel.
	local hit = Instance.new("TextButton")
	hit.Name = "Hit"
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.Size = UDim2.fromScale(1, 1)
	hit.ZIndex = 30
	hit.Active = true
	hit.Parent = tile
	UIAnim.bindButton(hit, { target = tile })
	hit.Activated:Connect(opts.activate)
	if hoverBlur then
		hit.MouseEnter:Connect(function()
			hoverBlur.Visible = false
		end)
		hit.MouseLeave:Connect(function()
			hoverBlur.Visible = not (opts.selected and opts.selected() == true)
		end)
	end
	tile.Parent = kartScroll
	kartTiles[order] = { btn = tile, selectEffect = selectEffect, hoverBlur = hoverBlur, rarity = opts.accent, keepBg = opts.keepBg, locked = opts.locked, isSelected = opts.selected, activate = opts.activate }
end

local function buildKartTiles()
	if not (kartScroll and chooserTemplate) then
		return
	end
	local ownedKarts = Data.ownedKartSet()
	for i, desc in roster do
		local owned = ownedKarts[desc.Id] == true
		makeTile(i, desc.Name, desc.Rarity, {
			image = kartTileImage(desc),
			template = if owned then chooserTemplate else chooserTemplateLocked,
			accent = RarityConfig.color(desc.Rarity),
			locked = false,
			selected = function()
				return i == index
			end,
			activate = function()
				-- Browsing: first tap focuses a kart; tapping the already-focused one moves into the
				-- customise stage — but only if it's UNLOCKED (you can't customise a locked kart), matching
				-- the CUSTOMISE button. A locked kart just re-focuses.
				if i == index and card.stage ~= "customise" and Data.ownedKartSet()[desc.Id] == true then
					KartShowcaseController._setStage("customise")
				else
					show(i, true)
				end
			end,
		})
	end
end

local function buildAbilityTiles()
	if not (kartScroll and chooserTemplate) then
		return
	end
	local owned = Data.ownedAbilitySet()
	local n = 0
	for _, id in abilityRoster do
		local desc = AbilityConfigs.get(id)
		if not desc then
			continue
		end
		n += 1
		local order, aid = n, id
		local shape = desc.Shape or "self"
		makeTile(order, desc.Name, if owned[id] then (Cfg.SHAPE_LABEL[shape] or "") else "🔒", {
			image = desc.Image,
			emoji = desc.Icon or "❓",
			accent = Cfg.SHAPE_COLOR[shape] or BLUE,
			locked = false,
			selected = function()
				return abilityRoster[abilityIndex] == aid
			end,
			activate = function()
				showAbility(order)
			end,
		})
	end
end

local function buildPaintTiles()
	if not (kartScroll and chooserTemplate) then
		return
	end
	local desc = currentKart()
	if not desc then
		return
	end
	local kartId = desc.Id
	local ownedKart = Data.ownedKartSet()[kartId] == true
	local paints = { { id = "Default", name = "Default", color = Color3.fromRGB(150, 152, 162) } }
	for _, skin in KartShopConfig.Skins do
		table.insert(paints, { id = skin.Id, name = skin.Name, color = skin.Color })
	end
	for i, p in paints do
		local owned = p.id == "Default" or Data.ownsSkin(p.id)
		local equipped = Data.equippedSkinOf(kartId) == p.id
		makeTile(i, p.name, if not owned then "🔒" elseif equipped then "✓ ON" else "PAINT", {
			tint = p.color,
			keepBg = true,
			clearImage = true,
			accent = p.color,
			locked = false, -- selectable: the arrows/panel can reach a locked paint to buy it
			selected = function()
				return p.id == selectedSkin
			end,
			activate = function()
				selectPaint(kartId, p.id, ownedKart, owned)
			end,
		})
	end
end

local function buildSkinTiles()
	if not (kartScroll and chooserTemplate) then
		return
	end
	local desc = currentKart()
	if not desc then
		return
	end
	local kartId = desc.Id
	local ownedKart = Data.ownedKartSet()[kartId] == true
	-- "Default" model = the kart's own model = NO skin; surfaced as a "None" tile (always the default).
	local models = { { id = "Default", name = "None", rarity = "Common" } }
	for _, s in KartSkinConfig.skinsFor(kartId) do
		table.insert(models, { id = s.Id, name = s.Name, rarity = s.Rarity, icon = s.Icon })
	end
	for i, m in models do
		local isNone = m.id == "Default"
		local owned = isNone or Data.ownsModelSkin(m.id)
		local equipped = Data.equippedModelSkinOf(kartId) == m.id
		local accent = if isNone then Color3.fromRGB(150, 152, 162) else RarityConfig.color(m.rarity)
		local sub
		if not owned then
			sub = "🔒"
		elseif isNone then
			sub = if equipped then "✓ NONE" else "NONE"
		elseif equipped then
			sub = "✓ " .. string.upper(m.rarity)
		else
			sub = string.upper(m.rarity)
		end
		makeTile(i, m.name, sub, {
			image = m.icon,
			emoji = if isNone then "⊘" else nil,
			accent = accent,
			locked = false, -- selectable: the arrows/panel can reach a locked skin to buy it
			selected = function()
				return m.id == selectedModelSkin
			end,
			activate = function()
				selectModelSkin(kartId, m.id, ownedKart, owned)
			end,
		})
	end
end

function rebuildChooser()
	clearChooser()
	if mode == "abilities" then
		if subMode == "abilitySkins" then
			AbilitySkins.build(currentAbility(), makeTile, function()
				styleTiles() -- selection-only: EQUIP/PREVIEW are the explicit buttons
				refresh()
			end)
		else
			buildAbilityTiles()
		end
	elseif subMode == "paint" then
		buildPaintTiles()
	elseif subMode == "skins" then
		buildSkinTiles()
	else
		buildKartTiles()
	end
	styleTiles()
end

-- Prev/Next step to the neighbouring SELECTABLE tile (skips locked paints/skins) and activates it.
local function cycle(dir: number)
	local n = #kartTiles
	if n == 0 then
		return
	end
	local cur = selectedTileIndex() or 1
	for step = 1, n do
		local i = ((cur - 1 + dir * step) % n) + 1
		local t = kartTiles[i]
		if t and not t.locked and t.activate then
			t.activate()
			return
		end
	end
end

-- LEVEL CARD + POPUPS (DEPRECATED) ------------------------------------------
-- Legacy binder for the old KartUI.CarFrame level card + Overview/Statistics popups. The KartsGarage
-- design binds the level nodes directly in buildHUD and has no popups, so this is no longer called —
-- kept only for reference until the KartUI fallback is deleted.
local function buildLevelUI(info: Instance, host: Instance)
	-- Refill a popup's List with {label, value} rows cloned from its authored hidden RowTemplate.
	local function populateRows(list: Instance?, rowTmpl: Instance?, rows: { { string } })
		if not (list and rowTmpl) then
			return
		end
		for _, c in list:GetChildren() do
			if c:IsA("GuiObject") and c.Name == "Row" then
				c:Destroy()
			end
		end
		for i, r in rows do
			local row = rowTmpl:Clone()
			row.Name = "Row"
			row.Visible = true
			;(row :: any).LayoutOrder = i
			local lab = row:FindFirstChild("Label") :: TextLabel?
			local val = row:FindFirstChild("Value") :: TextLabel?
			if lab then
				lab.Text = r[1]
			end
			if val then
				val.Text = r[2]
			end
			row.Parent = list
		end
	end

	local function openOverview()
		local desc = currentKart()
		if not (desc and card.overviewPopup) then
			return
		end
		populateRows(card.overviewList, card.overviewRowTmpl, {
			{ "Top Speed", tostring(math.floor(desc.BaseTopSpeed or 0)) },
			{ "Acceleration", tostring(math.floor(desc.BaseAccel or 0)) },
			{ "Braking", tostring(math.floor(desc.BrakeAccel or 0)) },
			{ "Mass", tostring(math.floor(desc.Mass or 0)) },
			{ "Rarity", tostring(desc.Rarity) },
		})
		if card.statsPopup then
			card.statsPopup.Visible = false
		end
		card.overviewPopup.Visible = true
	end

	local function openStats()
		local desc = currentKart()
		if not (desc and card.statsPopup) then
			return
		end
		local kartId = desc.Id
		local lvl = Data.kartLevelOf(kartId)
		local xp = Data.kartXpOf(kartId)
		local need = Progression.xpToNext(lvl)
		populateRows(card.statsList, card.statsRowTmpl, {
			{ "Level", "LV " .. lvl },
			{ "XP", `{xp} / {need}` },
			{ "Matches Played", tostring(Data.kartPlaysOf(kartId)) },
			{ "Owned", if Data.ownedKartSet()[kartId] then "Yes" else "No" },
			{ "Equipped", if DataController:Get("EquippedKart") == kartId then "Yes" else "No" },
		})
		if card.overviewPopup then
			card.overviewPopup.Visible = false
		end
		card.statsPopup.Visible = true
	end

	-- Bind one authored popup (Title/CloseButton/List/RowTemplate). Returns (popup, list, rowTemplate).
	local function bindPopup(name: string): (Instance?, Instance?, Instance?)
		local popup = host:FindFirstChild(name)
		if not popup then
			return nil, nil, nil
		end
		;(popup :: any).Visible = false
		local close = popup:FindFirstChild("CloseButton")
		if close and close:IsA("GuiButton") then
			close.Active = true
			UIAnim.bindButton(close)
			close.Activated:Connect(function()
				(popup :: any).Visible = false
			end)
		end
		local list = popup:FindFirstChild("List")
		local rowTmpl = list and list:FindFirstChild("RowTemplate")
		return popup, list, rowTmpl
	end

	local function bindButton(btn: Instance?, fn: () -> ())
		if btn and btn:IsA("GuiButton") then
			btn.Active = true
			UIAnim.bindButton(btn)
			btn.Activated:Connect(fn)
		end
	end

	-- CARD (authored under InfoPanel).
	card.levelBadge = info:FindFirstChild("LevelBadge")
	local xpBar = info:FindFirstChild("XPBar")
	card.xpFill = xpBar and xpBar:FindFirstChild("Fill")
	card.xpText = xpBar and xpBar:FindFirstChild("XPText")
	card.rewardLine = info:FindFirstChild("RewardLine")
	local overviewBtn = info:FindFirstChild("OverviewButton")
	local statsBtn = info:FindFirstChild("StatisticsButton")
	bindButton(overviewBtn, openOverview)
	bindButton(statsBtn, openStats)

	local bits: { GuiObject } = {}
	for _, n in { card.levelBadge, xpBar, card.rewardLine, overviewBtn, statsBtn } do
		if n then
			table.insert(bits, n)
		end
	end
	card.bits = bits

	-- POPUPS (authored under CarFrame).
	card.overviewPopup, card.overviewList, card.overviewRowTmpl = bindPopup("OverviewPopup")
	card.statsPopup, card.statsList, card.statsRowTmpl = bindPopup("StatisticsPopup")
end

-- STAGE (Stage 1 browse ⇄ Stage 2 customise) --------------------------------
-- (card.stage holds the stage — bundled in `card` to stay under Luau's 200-local cap.)

-- Show/hide the customise chrome for the active stage. Browse = kart pick only (rail + CUSTOMISE
-- button, no paint/skin/ability controls); customise = the PAINT/SKINS/ABILITIES rail + a BACK button.
local function applyStageUI()
	local browse = card.stage ~= "customise"
	local side = carFrame:FindFirstChild("SideButtons")
	if side and side:IsA("GuiObject") then
		side.Visible = not browse
	end
	local tabs = carFrame:FindFirstChild("Tabs")
	if tabs and tabs:IsA("GuiObject") then
		tabs.Visible = false -- the KARTS/ABILITIES tabs are retired; abilities is a rail item now
	end
	updateStageButtons() -- CUSTOMISE only on owned karts; BACK in customise
end

-- Rail pick in customise: PAINT/SKINS are karts-mode sub-modes; ABILITIES swaps the ability browser in.
local function enterSub(sub: string)
	if sub == "abilities" then
		setMode("abilities")
		return
	end
	-- Ability skins ride the ABILITIES browser, so switch mode first (setMode resets subMode) and
	-- only then park on the skins sub-mode.
	if sub == "abilitySkins" then
		if mode ~= "abilities" then
			setMode("abilities")
		end
		subMode = "abilitySkins"
		AbilitySkins.syncTo(currentAbility())
		rebuildChooser()
		refresh()
		return
	end
	if mode ~= "karts" then
		setMode("karts") -- back to the kart view (resets subMode), then pick the requested sub-mode
	end
	if subMode ~= sub then
		subMode = sub
		rebuildChooser()
		refresh()
	end
end

-- Switch stage: reframe the focused kart at the new distance (glide) and swap the chrome. Entering
-- customise lands on PAINT; returning to browse resets to the kart pick.
local function setStage(name: string)
	if card.stage == name then
		return
	end
	card.stage = name
	applyStageUI()
	local pad = focusedPad()
	if pad then
		pad.camCF = padCamCF(pad, name == "customise")
		moveCameraToFocus()
	end
	if name == "customise" then
		enterSub("paint")
	else
		setMode("karts")
	end
end
KartShowcaseController._setStage = setStage -- buildKartTiles (defined earlier) reaches it via the table

-- Bind the module UI refs to the authored StarterGui.KartsGarage (the 2D garage design). Its three art
-- frames (Title / Holder / Right) are reparented under one CarFrame so the whole HUD fades + rises as a
-- unit and the 3D podium reads through the empty centre. The art carries name/desc/level/stats/picker;
-- the functional chrome the design lacks (currency, close, tabs, side rail, arrows, Buy/Equip CTA) is
-- code-built here and parented in — same in-code pattern as the stage buttons.
local function buildHUD()
	local kg = UI.wait("KartsGarage", 12) :: ScreenGui?
	if not (kg and kg:IsA("ScreenGui")) then
		warn("[KartShowcase] KartsGarage not found — garage HUD disabled")
		return
	end
	screen = kg
	screen.DisplayOrder = 8
	screen.Enabled = false

	local holder = kg:WaitForChild("Holder") :: Frame
	local rightPanel = kg:WaitForChild("Right") :: Frame

	carFrame = Instance.new("Frame")
	carFrame.Name = "CarFrame"
	carFrame.Size = UDim2.fromScale(1, 1)
	carFrame.BackgroundTransparency = 1
	-- Move every authored frame (art + any authored chrome buttons) under one CarFrame so the whole HUD
	-- fades/rises as a unit and the 3D podium reads through the empty centre.
	for _, ch in kg:GetChildren() do
		if ch:IsA("GuiObject") then
			ch.Parent = carFrame
		end
	end

	-- CanvasGroup wrapper: open/close fade + the ability-preview clean-view (setCinematic) dim it at once.
	group = Instance.new("CanvasGroup")
	group.Name = "ShowcaseGroup"
	group.Size = UDim2.fromScale(1, 1)
	group.BackgroundTransparency = 1
	group.GroupTransparency = 1
	group.Parent = screen
	carFrame.Parent = group
	carFrame.Visible = true

	-- RIGHT PANEL — name / description / rarity / icon (authored art).
	local rightTop = rightPanel:WaitForChild("Top")
	local nameTitle = rightTop.Text.Title
	nameLabel = firstLabelExcept(nameTitle, "Shadow") :: TextLabel
	nameShadow = nameTitle:FindFirstChild("Shadow") :: TextLabel?
	local descHost = rightTop.Text.Desc.Desc
	descLabel = firstLabelExcept(descHost, "Shadow")
	descShadow = descHost:FindFirstChild("Shadow") :: TextLabel?
	-- Rarity label + kart/ability icon are authored (Rarity under the name, Icon inside Box); bound, not built.
	rarityText = rightTop:FindFirstChild("Rarity", true) :: TextLabel
	rarityShadow = rightTop:FindFirstChild("RarityShadow", true) :: TextLabel?
	local box = rightTop:FindFirstChild("Box")
	iconLabel = box and box:FindFirstChild("Icon") :: ImageLabel?
	cardGlow = (box and box:FindFirstChildOfClass("UIStroke")) :: UIStroke?

	-- LEVEL CARD (authored Right.Middle): level number, XP fill, next-reward line. LevelUp + stat
	-- NextButtons get bound as juice-only taps (no backend) per the design.
	local middle = rightPanel:WaitForChild("Middle")
	local mContent = middle:WaitForChild("Content")
	card.levelBadge = firstLabelExcept(mContent.Top.Bar.Level.Title, "Shadow")
	card.xpFill = mContent.Top.Bar.Fill:FindFirstChild("Fill")
	card.rewardLine = firstLabelExcept(mContent.Bottom.Title, "Shadow")
	card.xpText = mContent.Top.Bar:FindFirstChild("XPText") -- optional authored label; nil-guarded in updateLevelCard
	local levelUpBtn = mContent.Top.LevelUp:FindFirstChild("LevelUpButton")
	if levelUpBtn and levelUpBtn:IsA("GuiButton") then
		levelUpBtn.Active = true
		UIAnim.bindButton(levelUpBtn)
	end
	card.bits = { middle } -- hidden in the ABILITIES mode by setMode

	-- STAT ROWS (authored Right.Bottom): first three rows → Speed / Accel / Brake.
	local bottom = rightPanel:WaitForChild("Bottom")
	local bContent = bottom:WaitForChild("Content")
	local STAT_ROWS = { { "Speed", "TOP SPEED" }, { "Accel", "ACCELERATION" }, { "Brake", "BRAKING" } }
	for i, pair in STAT_ROWS do
		local rowFrame = bContent:FindFirstChild(tostring(i))
		if rowFrame then
			local statName = rowFrame:FindFirstChild("Title")
			statName = statName and statName:FindFirstChild("Statistics")
			if statName then
				setDual(firstLabelExcept(statName, "Shadow"), statName:FindFirstChild("Shadow") :: TextLabel?, pair[2])
			end
			local vMain = rowFrame:FindFirstChild("Desc")
			vMain = vMain and vMain:FindFirstChild("Main")
			if vMain then
				statBars[pair[1]] = { value = firstLabelExcept(vMain, "Shadow"), shadow = vMain:FindFirstChild("Shadow") :: TextLabel? }
			end
			local nb = rowFrame:FindFirstChild("NextButton")
			if nb and nb:IsA("GuiButton") then
				nb.Active = true
				UIAnim.bindButton(nb)
			end
		end
	end
	kartParts = { bottom } -- KARTS-only; hidden while the ABILITIES codex shows

	-- KART PICKER (authored Holder.Content scroll): the two authored tiles are the templates —
	-- KartUnLocked for owned karts / paint / skins / abilities, KartLocked (has LockedIcon) for locked.
	kartScroll = holder:WaitForChild("Content") :: ScrollingFrame
	kartListPanel = holder
	-- Make the strip actually scroll: a horizontal list needs Active + clipping, and the mouse wheel is
	-- routed to it explicitly in Start (a vertical wheel doesn't drive an X-only ScrollingFrame by default).
	kartScroll.Active = true
	kartScroll.ScrollingEnabled = true
	kartScroll.ClipsDescendants = true
	kartScroll.ScrollingDirection = Enum.ScrollingDirection.X
	-- NOT AutomaticCanvasSize: it only accumulates OFFSET from children, and the authored tiles are
	-- pure Scale ({0.189,0} wide), so the canvas never grew past the window and the strip wouldn't
	-- scroll. The layout's AbsoluteContentSize measures the laid-out content in real pixels either way.
	kartScroll.AutomaticCanvasSize = Enum.AutomaticSize.None
	local stripLayout = kartScroll:FindFirstChildOfClass("UIListLayout")
	if stripLayout then
		local function syncCanvas()
			kartScroll.CanvasSize = UDim2.fromOffset(stripLayout.AbsoluteContentSize.X, 0)
		end
		stripLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(syncCanvas)
		syncCanvas()
	end
	local unlocked = kartScroll:FindFirstChild("KartUnLocked")
	local locked = kartScroll:FindFirstChild("KartLocked")
	if unlocked then
		chooserTemplate = unlocked:Clone()
	end
	if locked then
		chooserTemplateLocked = locked:Clone()
	end
	for _, c in kartScroll:GetChildren() do
		if c:IsA("GuiObject") and (c.Name == "KartUnLocked" or c.Name == "KartLocked") then
			c:Destroy()
		end
	end

	-- AUTHORED CHROME — layout lives in Studio; this only binds it. Every lookup is nil-guarded so a
	-- not-yet-authored control never crashes the garage. Expected authored nodes under KartsGarage:
	--   CurrencyDisplay.Money · CloseButton · PrevButton · NextButton
	--   CTA{ EquipButton, BuyButton, PriceLabel, CustomiseBtn, BackBtn }
	--   SideButtons{ PaintButton, SkinButton, StatsButton }   (StatsButton = ABILITIES; hidden in browse)
	local function bindBtn(b: Instance?, fn: () -> ())
		if b and b:IsA("GuiButton") then
			b.Active = true
			UIAnim.bindButton(b)
			b.Activated:Connect(fn)
		end
	end

	local currency = carFrame:FindFirstChild("CurrencyDisplay", true)
	coinsLabel = (currency and currency:FindFirstChild("Money", true)) :: TextLabel
	coinsShadow = currency and currency:FindFirstChild("Shadow", true) :: TextLabel?
	bindBtn(carFrame:FindFirstChild("CloseButton", true), function()
		MenuManager.close("Garage")
	end)
	bindBtn(carFrame:FindFirstChild("PrevButton", true), function()
		cycle(-1)
	end)
	bindBtn(carFrame:FindFirstChild("NextButton", true), function()
		cycle(1)
	end)

	local cta = carFrame:FindFirstChild("CTA", true)
	if cta then
		actionBtn = cta:FindFirstChild("EquipButton", true) :: TextButton
		buyBtn = cta:FindFirstChild("BuyButton", true) :: TextButton?
		priceLabel = cta:FindFirstChild("PriceLabel", true) :: TextLabel?
		-- Authored slot geometry, captured before any mode reshapes it (see resetCtaSlots).
		if actionBtn then
			ctaSlot.size = actionBtn.Size
			ctaSlot.equipPos = actionBtn.Position
			ctaSlot.buyPos = if buyBtn then buyBtn.Position else actionBtn.Position
		end
		bindBtn(actionBtn, onAction)
		-- Secondary slot: BUY everywhere else, PREVIEW on the ability-skins sub-mode (no buy path yet).
		bindBtn(buyBtn, function()
			if mode == "abilities" and subMode == "abilitySkins" then
				previewAbilitySkin()
			else
				onAction() -- buys when locked, equips when owned
			end
		end)
		card.customiseBtn = cta:FindFirstChild("CustomiseBtn", true)
		card.backBtn = cta:FindFirstChild("BackBtn", true)
		bindBtn(card.customiseBtn, function()
			setStage("customise")
		end)
		bindBtn(card.backBtn, function()
			setStage("browse")
		end)
	end

	local side = carFrame:FindFirstChild("SideButtons", true)
	if side then
		railPaint = side:FindFirstChild("PaintButton", true) :: TextButton
		railSkins = side:FindFirstChild("SkinButton", true) :: TextButton
		railKart = side:FindFirstChild("StatsButton", true) :: TextButton

		-- The design ships three rail slots; ability skins need a fourth. Clone the authored SKINS
		-- button so it inherits the art, then drive order explicitly — the authored layout sorts by
		-- NAME, which would file any new name into an arbitrary slot.
		railAbilitySkins = side:FindFirstChild("AbilitySkinButton", true) :: TextButton?
		if not railAbilitySkins and railSkins then
			local clone = railSkins:Clone()
			clone.Name = "AbilitySkinButton"
			clone.Text = "AB. SKINS"
			clone.Parent = side
			railAbilitySkins = clone
		end
		local layout = side:FindFirstChildOfClass("UIListLayout")
		if layout then
			layout.SortOrder = Enum.SortOrder.LayoutOrder
		end
		-- Four buttons at the authored 0.3 height overflow the rail; even them out.
		for order, b in { railPaint, railSkins, railKart, railAbilitySkins } do
			if b then
				b.LayoutOrder = order
				b.Size = UDim2.new(1, 0, 0.235, 0)
			end
		end

		for b, sub in { [railPaint] = "paint", [railSkins] = "skins", [railKart] = "abilities", [railAbilitySkins] = "abilitySkins" } do
			bindBtn(b, function()
				enterSub(sub)
			end)
		end
	end

	rebuildChooser()
end

-- OPEN/CLOSE ANIMATION ------------------------------------------------------

local function animateIn()
	group.GroupTransparency = 1
	UIAnim.fade(group, 0)
	UIAnim.riseIn(carFrame, 36) -- HUD panels rise + assemble as the camera dollies into the podium
end

-- Clean-view for an ability preview: fade the whole HUD chrome (top bar, ‹ › arrows, dots) so only
-- the 3D effect reads. The ability panel slides its own pieces away + calls this; both restore when
-- the preview ends. Camera framing is left to the per-ability preview (CAMERA[id] / its ctx.cam).
local function setCinematic(on: boolean)
	if group then
		UIAnim.fade(group, if on then 1 else 0)
	end
	-- Locked-kart outlines draw through the preview VFX (occluded Highlight), so kill them for the
	-- clean-view and restore them when we return to browsing.
	GarageShowroom.setHighlightsEnabled(not on)
end
KartShowcaseController.setCinematic = setCinematic

-- LIFECYCLE -----------------------------------------------------------------

-- Deep-link target (card.pendingTarget) captured by OpenTo before Open runs, so Open's (async,
-- under-fade) setup can land on the right kart/ability instead of the default kart tab. Consumed
-- once, then cleared. (Bundled in `card` to stay under Luau's 200-local module cap.)
function KartShowcaseController.Open()
	if open then
		return
	end
	open = true
	local target = card.pendingTarget
	card.pendingTarget = nil
	-- The garage is ~2000 studs from spawn, so the camera jump into it (and any stream-in hitch)
	-- would be jarring if seen. Do all of it UNDER a fade cover: fade to black, cut, then reveal
	-- the dolly-in. Runs on its own thread so button handlers / OpenTo don't block on the fade.
	task.spawn(function()
		local tk = ScreenFade.fadeOut()
		-- Force the garage to stream in before we read its podiums; hidden under black.
		pcall(function()
			player:RequestStreamAroundAsync(Cfg.ROOM_FOCUS, 6)
		end)
		if not open then -- closed during the fade-out
			ScreenFade.fadeIn(0.25, tk)
			return
		end
		if not GarageShowroom.ensureResolved() then
			open = false
			ScreenFade.fadeIn(0.25, tk)
			warn("[KartShowcase] Open: Garage didn't stream in (podiums unresolved)")
			-- Tell the registry we never opened, or it keeps us flagged open: prompts would stay
			-- suppressed and the hotbar button would try to close a garage that isn't there.
			MenuManager.close("Garage")
			return
		end
		-- Keep the garage streamed in while open (character is far away; a one-shot request streams
		-- back out from under the karts). Released to nil in Close so streaming follows the character.
		local anchor = GarageShowroom.garageAnchor()
		if anchor then
			player.ReplicationFocus = anchor
		end
		-- Open focused on the deep-link kart if given, else the first unlocked kart.
		index = firstOwnedIndex()
		if target and target.tab ~= "abilities" and target.id then
			for i, desc in roster do
				if desc.Id == target.id then
					index = i
					break
				end
			end
		end
		GarageShowroom.build() -- place every kart on its podium + colour any LEDs by rarity
		GarageShowroom.applyFocusVisibility() -- reveal only the focused kart
		UI.setContext("showcase", true)
		-- Kick off the rise reveal: drop every Upper Part and cascade them (+ their karts) up the ring.
		GarageShowroom.triggerRiseAll(Cfg.RISE_TIME, Cfg.RISE_STAGGER)
		card.stage = "browse" -- every open starts in the browse (kart-pick) stage
		-- The pads' camCF was computed in makePad, BEFORE build() placed any karts, so it carries no
		-- size fit. Re-frame the focused pad now or the dolly-in lands at the unscaled distance and
		-- only self-corrects on the first kart switch. (do-block: the local's register is freed, this
		-- function is near Luau's 200-local cap.)
		do
			local pad = focusedPad()
			if pad then
				pad.camCF = padCamCF(pad, false)
			end
		end
		enterRoom() -- snapTo the entry pose (under black) then dolly to the hero shot as we fade in
		screen.Enabled = true
		animateIn()
		abilityIndex = 1
		if target and target.tab == "abilities" then
			-- Deep-link to an ability → jump straight into the customise stage on the ABILITIES rail.
			card.stage = "customise"
			applyStageUI()
			local pad = focusedPad()
			if pad then
				pad.camCF = padCamCF(pad, true)
				moveCameraToFocus()
			end
			setMode("abilities")
			if target.id then
				for i, id in abilityRoster do
					if id == target.id then
						showAbility(i)
						break
					end
				end
			end
		else
			applyStageUI() -- browse chrome: CUSTOMISE button, rail + tabs hidden
			setMode("karts")
			index = defaultIndex()
			if target and target.id then
				-- Deep-link to a specific kart (world shop pads) wins over the equipped default.
				for i, desc in roster do
					if desc.Id == target.id then
						index = i
						break
					end
				end
			end
			show(index)
		end
		ScreenFade.fadeIn(0.36, tk) -- reveal the dolly-in + HUD rise
	end)
end

-- Deep-link open (used by the world shop pads): open the garage and land on a specific tab +
-- focused item. tab = "abilities" | "karts" (default); targetId = an ability id or kart id.
function KartShowcaseController.OpenTo(tab: string?, targetId: string?)
	if open then
		-- Already open: navigate in place, no re-fade.
		if tab == "abilities" then
			setStage("customise") -- abilities live on the customise-stage rail
			setMode("abilities")
			if targetId then
				for i, id in abilityRoster do
					if id == targetId then
						showAbility(i)
						break
					end
				end
			end
		else
			setStage("browse")
			if targetId then
				for i, desc in roster do
					if desc.Id == targetId then
						show(i, true)
						break
					end
				end
			end
		end
		return
	end
	card.pendingTarget = { tab = tab, id = targetId }
	MenuManager.open("Garage") -- closes the other panels first; its setOpen calls Open()
end

-- onDone fires once the teardown + reveal has finished (the Panels registry waits on it before it
-- opens the next panel, so nothing rises under our fade).
function KartShowcaseController.Close(onDone: (() -> ())?)
	if not open then
		if onDone then
			onDone()
		end
		return
	end
	open = false
	-- Fade to black, then tear everything down UNDER black — the camera fly-back to the lobby, the
	-- lens/kart-pose reset, and the lobby chrome coming back all happen unseen, and we reveal on the
	-- clean lobby.
	task.spawn(function()
		local tk = ScreenFade.fadeOut()
		if open then
			if onDone then
				onDone()
			end
			return -- re-opened during the fade-out; Open owns the overlay + teardown now
		end
		player.ReplicationFocus = nil -- release the garage; streaming follows the character again
		GarageShowroom.clearPreviewPose()
		GarageCamera.setPreview(nil, nil) -- reset the lens so a reopen starts on the clean hero shot
		if card.overviewPopup then
			card.overviewPopup.Visible = false
		end
		if card.statsPopup then
			card.statsPopup.Visible = false
		end
		UI.setContext("showcase", false) -- lobby chrome returns under black
		exitRoom() -- snap the camera back to the lobby (hidden under black)
		screen.Enabled = false
		GarageShowroom.clear()
		ScreenFade.fadeIn(nil, tk)
		if onDone then
			onDone()
		end
	end)
end

function KartShowcaseController.IsOpen(): boolean
	return open
end

function KartShowcaseController:Init()
	-- async: Close tears down under a fade, so a panel opening after us waits for onDone rather than
	-- rising into the black.
	MenuManager.register("Garage", {
		group = "panel",
		async = true,
		setOpen = function(on, onDone)
			if on then
				KartShowcaseController.Open()
			else
				KartShowcaseController.Close(onDone)
			end
		end,
	})

	for _, desc in KartConfigs.allDescriptors() do
		-- Skip karts that only exist as a skin's swap model (Kart8 = Kart5's Titan skin), not their own kart.
		if desc.Id:match("^Kart%d+$") and not KartSkinConfig.isSkinModel(desc.Id) then
			table.insert(roster, desc)
			statMax.Speed = math.max(statMax.Speed, desc.BaseTopSpeed)
			statMax.Accel = math.max(statMax.Accel, desc.BaseAccel)
			statMax.Brake = math.max(statMax.Brake, desc.BrakeAccel)
		end
	end
	-- Order by rarity ascending (Common -> Mythic), then by Id, so the aisle reads low-to-high.
	table.sort(roster, function(a, b)
		local ra, rb = RarityConfig.rank(a.Rarity), RarityConfig.rank(b.Rarity)
		if ra ~= rb then
			return ra < rb
		end
		return a.Id < b.Id
	end)
	for _, id in AbilityConfigs.playerIds() do
		table.insert(abilityRoster, id)
	end
	GarageShowroom.setRoster(roster) -- pads pair 1:1 with roster; the scene reads it to place karts
	GarageShowroom.init() -- bind KartTemplates + make the live holder

	-- resolvePads() is deferred to Open() via GarageShowroom.ensureResolved(): the room is far from spawn and
	-- StreamingEnabled means it isn't replicated to the client at Init time.
	buildHUD()
end

function KartShowcaseController:Start()
	RunService.RenderStepped:Connect(function(dt)
		if open then
			GarageShowroom.step(index, dt) -- reveal + turntable + idle drift for the focused pad
		end
	end)

	-- Drag-to-rotate: click/touch the 3D view and drag to spin the focused kart. `gameProcessed`
	-- is true when the input landed on the HUD, so buttons/arrows aren't hijacked.
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if not open or gameProcessed then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			GarageShowroom.beginDrag(input.Position.X)
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		if not open then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
			GarageShowroom.updateDrag(input.Position.X)
		elseif input.UserInputType == Enum.UserInputType.MouseWheel and kartScroll then
			-- Route the vertical wheel to the horizontal kart strip (it won't drive an X-only frame itself).
			local maxX = math.max(0, kartScroll.AbsoluteCanvasSize.X - kartScroll.AbsoluteSize.X)
			local x = math.clamp(kartScroll.CanvasPosition.X - input.Position.Z * 90, 0, maxX)
			kartScroll.CanvasPosition = Vector2.new(x, 0)
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			GarageShowroom.endDrag()
		end
	end)

	local function refreshIfOpen()
		if open then
			refresh()
		end
	end
	DataController:OnReady(function()
		DataController:OnChange("Coins", refreshIfOpen)
		DataController:OnChange("KartLevels", refreshIfOpen)
		DataController:OnChange("KartXP", refreshIfOpen)
		DataController:OnChange("OwnedAbilities", function()
			if open and mode == "abilities" then
				rebuildChooser()
				refresh()
			end
		end)
		-- Buying the focused kart flips it from locked silhouette to its real look, so re-place it
		-- (placeKart re-checks ownership) rather than only refreshing the panel text.
		DataController:OnChange("OwnedKarts", function()
			if not open then
				return
			end
			local pad = focusedPad()
			if pad then
				if pad.kart then
					pad.kart:Destroy()
				end
				pad.kart, pad.baseHalfHeight = GarageShowroom.placeKart(currentKart().Id, pad, selectedSkin, selectedModelSkin)
				GarageShowroom.applyFocusVisibility()
			end
			refresh()
		end)
		DataController:OnChange("EquippedKart", refreshIfOpen)
		-- Ownership/equip badges are baked into the paint/skin tiles, so rebuild the strip when the
		-- matching sub-mode is showing (a crate grant or an equip elsewhere should update the ✓/🔒).
		DataController:OnChange("OwnedKartSkins", function()
			if open then
				if subMode == "paint" then rebuildChooser() end
				refresh()
			end
		end)
		DataController:OnChange("OwnedKartModelSkins", function()
			if open then
				if subMode == "skins" then rebuildChooser() end
				refresh()
			end
		end)
		DataController:OnChange("EquippedKartSkins", function()
			if open then
				selectedSkin = Data.equippedSkinOf(currentKart().Id)
				replaceFocusedSkin(selectedSkin)
				GarageShowroom.applyFocusVisibility()
				if subMode == "paint" then rebuildChooser() end
				refresh()
			end
		end)
		DataController:OnChange("EquippedKartModelSkins", function()
			if open then
				selectedModelSkin = Data.equippedModelSkinOf(currentKart().Id)
				replaceFocusedModelSkin(selectedModelSkin)
				GarageShowroom.applyFocusVisibility()
				if subMode == "skins" then rebuildChooser() end
				refresh()
			end
		end)
		local function refreshAbilitySkins()
			if not open then
				return
			end
			if subMode == "abilitySkins" then
				AbilitySkins.syncTo(currentAbility())
				rebuildChooser()
			end
			refresh()
		end
		DataController:OnChange("OwnedAbilitySkins", refreshAbilitySkins)
		DataController:OnChange("EquippedAbilitySkins", refreshAbilitySkins)
	end)
end

return KartShowcaseController
