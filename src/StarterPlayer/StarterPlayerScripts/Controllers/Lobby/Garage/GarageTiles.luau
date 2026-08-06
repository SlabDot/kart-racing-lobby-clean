--!nonstrict
--@title: GarageTiles
--[[@description:
	Builders for the garage's bottom chooser rail: the shared tile factory plus the kart / ability /
	paint / model-skin strips. Split out of KartShowcaseController to keep it under Luau's 200-local
	cap; all showcase state stays in the controller and is reached through the Ctx passed to init.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local IconBadge = require(Controllers:WaitForChild("Shared"):WaitForChild("IconBadge"))
local AbilityConfigs = require(Shared.Abilities)
local KartShopConfig = require(Config.KartShopConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local RarityConfig = require(Config.RarityConfig)
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local Data = require(script.Parent:WaitForChild("GarageData"))
local GarageAudio = require(script.Parent:WaitForChild("GarageAudio"))
local AbilitySkins = require(script.Parent:WaitForChild("GarageAbilitySkins"))
local SprayPreview = require(script.Parent:WaitForChild("SprayPreview"))
local W = require(script.Parent:WaitForChild("GarageWidgets"))

-- Anything the controller reassigns (the scroll, the templates, the selection indices) arrives as a
-- getter so the tile closures keep reading it live; stable tables and functions arrive by value.
export type Ctx = {
	scroll: () -> ScrollingFrame?,
	template: () -> Instance?,
	templateLocked: () -> Instance?,
	tiles: { [number]: any },
	card: { [string]: any },
	roster: { any },
	abilityRoster: { string },
	currentKart: () -> any,
	index: () -> number,
	abilityIndex: () -> number,
	selectedSkin: () -> string,
	selectedModelSkin: () -> string,
	setDual: (TextLabel?, TextLabel?, string) -> (),
	kartTileImage: (any) -> string?,
	onPickKart: (number, boolean?) -> (),
	onPickAbility: (number) -> (),
	onPickPaint: (string, string, boolean, boolean) -> (),
	onPickModelSkin: (string, string, boolean, boolean) -> (),
	onCustomise: () -> (),
}

local GarageTiles = {}

local ctx: Ctx

function GarageTiles.init(c: Ctx)
	ctx = c
end

-- Re-hue the authored tile art to the item's accent. The template is a single hard-coded orange, so
-- without this every kart, ability and skin card looks identical whatever its tier. The palette is
-- built from `accent`, which every strip already supplies (rarity colour for karts/skins, shape colour
-- for abilities, the paint's own colour). Colour only: the gradients are never rotated — a sweeping
-- halo under the selected tile read as a spinning smear, not as "you are here".
local function paintRarity(tile: Instance, accent: Color3)
	local function setGradient(node: Instance?, seq: ColorSequence)
		local gradient = node and node:FindFirstChildOfClass("UIGradient")
		if gradient then
			gradient.Color = seq
		end
	end
	local bg = tile:FindFirstChild("BG", true)
	setGradient(bg, RarityConfig.cardGradient(accent))
	setGradient(bg and bg:FindFirstChild("InnerStroke"), RarityConfig.rimGradient(accent))
	setGradient(tile:FindFirstChild("OuterGlow", true), RarityConfig.glowGradient(accent))
end

-- Every tab (karts / abilities / paint / skins) builds through this so styling, arrows and scroll
-- stay uniform.
-- `locked` and `showLock` are deliberately different questions. `locked` is about NAVIGATION -- the ‹ ›
-- arrows skip it -- and everything currently answers false, because a locked paint still has to be
-- reachable for the panel to offer it. `showLock` is about PRESENTATION: the padlock badge and the
-- greyed-out art. Tying the badge to `locked` is what left unbought skins looking owned.
-- Re-ask every tile whether it is still locked. This is what a purchase runs instead of rebuilding the
-- rail: the tiles, their order and the scroll position all stay exactly where they were, and only the
-- badge and the art tint move.
function GarageTiles.repaintLocks()
	for _, t in ctx.tiles do
		if t.showLock and t.paintLock then
			t.paintLock(t.showLock() == true)
		end
	end
end

-- `showLock` is a PREDICATE, not a value, and the padlock is toggled on the tile rather than baked in
-- by cloning a locked template. Buying something can then just re-ask every tile (repaintLocks) instead
-- of rebuilding the rail — which re-dealt every tile with a stagger and threw away the scroll position
-- to change one badge.
function GarageTiles.makeTile(order: number, title: string, sub: string, opts: { image: string?, emoji: string?, tint: Color3?, keepBg: boolean?, clearImage: boolean?, template: Instance?, accent: Color3, rarity: string?, locked: boolean, showLock: (() -> boolean)?, selected: () -> boolean, activate: () -> () })
	local showLock = if opts.showLock then opts.showLock() else opts.locked
	local tmpl = (opts.template or ctx.template()) :: any
	local tile = tmpl:Clone() :: any
	tile.Name = "Tile" .. order
	tile.Visible = true
	tile.LayoutOrder = order
	-- Authored tile layout: SlotHolder{ Title, Icon, LockedIcon, Background.BG{ … }, Background.OuterGlow }.
	-- Lookups are recursive because the art nests part of it under Background; the template is shared by
	-- kart / ability / paint / skin tiles, hence `Icon`, not `KartIcon`.
	-- The name is a flat `Title` label on the current design and a Name[Shadow]/Name[Text] pair on the
	-- imported one, so take whichever this build ships.
	local nameShadow = tile:FindFirstChild("Name[Shadow]", true)
	if nameShadow then
		ctx.setDual(nameShadow:FindFirstChild("Name[Text]") :: TextLabel?, nameShadow :: TextLabel?, title)
	else
		local titleLabel = tile:FindFirstChild("Title", true)
		if titleLabel and titleLabel:IsA("TextLabel") then
			titleLabel.Text = title
		end
	end
	local icon = tile:FindFirstChild("Icon", true)
	if icon then
		-- Geometry is the design's: the art places and sizes Icon itself. It used to be overridden from
		-- Cfg.TileIcon, whose numbers were scales of the SMALL bottom plate the icon hung inside; the
		-- icon is a direct child of the whole tile now, so the same multipliers resolved against a box
		-- ~3.8x taller and blew it up to 2.7x the rail height, parked mostly above the clip.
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
		-- A locked tile's art is blacked out to match the silhouette its kart wears on the podium, so
		-- the rail and the showroom tell the same story about what you don't own yet. ImageColor3
		-- MULTIPLIES, so this darkens the artwork rather than replacing it — the shape still reads.
		-- Paint swatches are exempt: their colour IS the product, and a grey swatch says nothing.
	end
	-- The padlock ships on every clone; only its Visible differs, so a purchase can switch it off in
	-- place. Paint swatches keep full-brightness art (their colour IS the product), hence the
	-- clearImage exemption on the tint.
	local lockIcon = tile:FindFirstChild("LockedIcon", true)
	local function paintLock(locked: boolean)
		if lockIcon and lockIcon:IsA("GuiObject") then
			lockIcon.Visible = locked
		end
		if icon and icon:IsA("ImageLabel") and not opts.clearImage then
			icon.ImageColor3 = if locked then Cfg.TILE_LOCKED_TINT else Color3.new(1, 1, 1)
		end
	end
	paintLock(showLock)
	paintRarity(tile, opts.accent)
	-- The tile is the layout child; `Slot` is its single inner node. All motion goes on Slot — scaling
	-- the layout child would grow its footprint and shove every tile after it along the rail.
	local slot = (tile:FindFirstChild("Slot") or tile) :: GuiObject
	local selectEffect = tile:FindFirstChild("OuterGlow", true)
	if selectEffect then
		-- Kept Visible and faded out instead of hidden, so selecting can fade it back in. Duration 0 is
		-- an instant apply that still captures the authored transparency as the "lit" end of the fade.
		selectEffect.Visible = true
		UIAnim.fadeTree(selectEffect, 1, 0)
	end
	-- The imported slot has no hover-blur layer; Halftone is the closest overlay the art ships.
	local hoverBlur = tile:FindFirstChild("Halftone", true)
	-- The authored tile is a Frame, so clicks need a transparent button laid over it.
	local hit = Instance.new("TextButton")
	hit.Name = "Hit"
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.Size = UDim2.fromScale(1, 1)
	hit.ZIndex = 30
	hit.Active = true
	hit.Parent = tile
	UIAnim.bindButton(hit, { target = slot, lift = 4 })
	-- Re-picking the tile you are already on changes nothing, so the content swap has no cue to play;
	-- the click is what keeps that press from reading as a dead button. When a swap DOES follow, the
	-- throttle collapses the two into one blip.
	hit.Activated:Connect(function()
		GarageAudio.click()
		opts.activate()
	end)

	-- ICON MOTION. The authored tile is a small bottom name-plate (`Slot`) with the art (`Icon`) towering
	-- above it, so animating the plate barely touches what the player is actually pointing at. The icon
	-- therefore gets its own reaction, and it owns its scale outright — nothing else animates it, so
	-- hover can spring it freely and simply return it to whichever rest its selection state calls for.
	local function setIconHover(on: boolean)
		if not icon then
			return
		end
		local selected = opts.selected ~= nil and opts.selected() == true
		local entry = ctx.tiles[order]
		if entry then
			entry.iconHover = on
		end
		-- Hover has to out-scale whichever RESTING state this tile is in, and an unselected tile rests
		-- smaller — so a single hover number would read as a shrink on the selected one.
		local Sel = Cfg.TileIcon
		local target = if on
			then (if selected then Sel.HOVER_SEL else Sel.HOVER)
			else (if selected then Sel.REST else Sel.DIM)
		UIAnim.scaleTo(icon, target)
		-- No tilt: the icon fills its tile now (the art sizes it, where this used to shrink it), so a
		-- rotation throws its corners up over the Skins/Customize/Paints row sitting above the rail.
	end

	hit.MouseEnter:Connect(function()
		setIconHover(true)
		if hoverBlur then
			-- The screen dims every UNSELECTED tile; pointing at one clears it. Faded rather than
			-- toggled so running the rail doesn't strobe.
			UIAnim.fadeTree(hoverBlur, 1)
		end
	end)
	hit.MouseLeave:Connect(function()
		setIconHover(false)
		if hoverBlur then
			UIAnim.fadeTree(hoverBlur, if opts.selected and opts.selected() == true then 1 else 0)
		end
	end)
	-- Touch has no hover, so the tap itself is the icon's only chance to react.
	hit.InputBegan:Connect(function(io)
		if io.UserInputType == Enum.UserInputType.Touch and icon then
			UIAnim.punch(icon, 1.2)
		end
	end)
	tile.Parent = ctx.scroll()
	ctx.tiles[order] = { btn = tile, slot = slot, icon = icon, selectEffect = selectEffect, hoverBlur = hoverBlur, rarity = opts.accent, keepBg = opts.keepBg, locked = opts.locked, isSelected = opts.selected, activate = opts.activate, showLock = opts.showLock, paintLock = paintLock }
end

function GarageTiles.buildKartTiles()
	if not (ctx.scroll() and ctx.template()) then
		return
	end
	local ownedKarts = Data.ownedKartSet()
	for i, desc in ctx.roster do
		local owned = ownedKarts[desc.Id] == true
		GarageTiles.makeTile(i, desc.Name, desc.Rarity, {
			image = ctx.kartTileImage(desc),
			accent = RarityConfig.color(desc.Rarity),
			rarity = desc.Rarity,
			locked = false,
			-- Re-read live, not captured: buying this kart repaints the badge without a rebuild.
			showLock = function()
				return Data.ownedKartSet()[desc.Id] ~= true
			end,
			selected = function()
				return i == ctx.index()
			end,
			activate = function()
				-- Tapping the already-focused kart moves into the customise stage, but only if it is
				-- UNLOCKED, matching the CUSTOMISE button. A locked kart just re-focuses.
				if i == ctx.index() and ctx.card.stage ~= "customise" and Data.ownedKartSet()[desc.Id] == true then
					ctx.onCustomise()
				else
					ctx.onPickKart(i, true)
				end
			end,
		})
	end
end

function GarageTiles.buildAbilityTiles()
	if not (ctx.scroll() and ctx.template()) then
		return
	end
	local owned = Data.ownedAbilitySet()
	local n = 0
	for _, id in ctx.abilityRoster do
		local desc = AbilityConfigs.get(id)
		if not desc then
			continue
		end
		n += 1
		local order, aid = n, id
		local shape = desc.Shape or "self"
		local look = AbilitySkins.displayFor(id)
		-- Coloured by RARITY so an ability card reads the same way a kart card does; an equipped skin's
		-- tier wins, so the tile matches the skin rail you just came out of. The subtitle still carries
		-- the targeting shape -- that's gameplay info the colour was never really conveying.
		local abilityRarity = AbilitySkins.rarityFor(id)
		GarageTiles.makeTile(order, look.name, if owned[id] then (Cfg.SHAPE_LABEL[shape] or "") else "🔒", {
			image = look.image,
			emoji = look.emoji,
			accent = RarityConfig.color(abilityRarity),
			rarity = abilityRarity,
			locked = false,
			showLock = function()
				return Data.ownedAbilitySet()[aid] ~= true
			end,
			selected = function()
				return ctx.abilityRoster[ctx.abilityIndex()] == aid
			end,
			activate = function()
				ctx.onPickAbility(order)
			end,
		})
	end
end

function GarageTiles.buildPaintTiles()
	if not (ctx.scroll() and ctx.template()) then
		return
	end
	local desc = ctx.currentKart()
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
		GarageTiles.makeTile(i, p.name, if not owned then "🔒" elseif equipped then "✓ ON" else "PAINT", {
			keepBg = true,
			clearImage = true,
			accent = p.color,
			locked = false, -- selectable: the arrows/panel can reach a locked paint to buy it
			showLock = function()
				return not (p.id == "Default" or Data.ownsSkin(p.id))
			end,
			selected = function()
				return p.id == ctx.selectedSkin()
			end,
			activate = function()
				ctx.onPickPaint(kartId, p.id, ownedKart, owned)
			end,
		})
		-- The wrap sells itself in the can rather than as a colour block: a swatch could only ever show
		-- `Color`, which says nothing about the wraps whose product is a texture or a finish.
		local entry = ctx.tiles[i]
		if entry and entry.icon then
			SprayPreview.mount(entry.icon, p.id)
		end
	end
end

function GarageTiles.buildSkinTiles()
	if not (ctx.scroll() and ctx.template()) then
		return
	end
	local desc = ctx.currentKart()
	if not desc then
		return
	end
	local kartId = desc.Id
	local ownedKart = Data.ownedKartSet()[kartId] == true
	-- "Default" model = the kart's own model = NO skin; surfaced as a "None" tile wearing the KART's
	-- own art (like the ability rail's default tile). Deliberately desc.Image and not
	-- ctx.kartTileImage: that one PREFERS the equipped skin's icon (and falls back to any skin's icon
	-- when the kart has no art of its own), so the tile meaning "no skin" would wear a skin. No art =
	-- the ⊘ glyph below.
	local baseArt = if type(desc.Image) == "string" and #desc.Image > 0 then desc.Image else nil
	local models = { { id = "Default", name = "None", rarity = "Common", icon = baseArt } }
	local userId = game:GetService("Players").LocalPlayer.UserId
	-- A personal skin is invisible until you have a claim on it: your own, or one you won off its
	-- dev in a 1v1. Anyone else never learns the tile exists.
	for _, s in KartSkinConfig.skinsFor(kartId) do
		if KartSkinConfig.isInnate(s, userId) or Data.ownsModelSkin(s.Id) then
			table.insert(models, { id = s.Id, name = s.Name, rarity = s.Rarity, icon = s.Icon })
		end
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
			sub = if equipped then "✓ None" else "None"
		elseif equipped then
			sub = "✓ " .. m.rarity
		else
			sub = m.rarity
		end
		GarageTiles.makeTile(i, m.name, sub, {
			image = m.icon,
			emoji = if isNone then "⊘" else nil,
			accent = accent,
			rarity = if isNone then nil else m.rarity,
			locked = false, -- selectable: the arrows/panel can reach a locked skin to buy it
			showLock = function()
				return not (isNone or Data.ownsModelSkin(m.id))
			end,
			selected = function()
				return m.id == ctx.selectedModelSkin()
			end,
			activate = function()
				ctx.onPickModelSkin(kartId, m.id, ownedKart, owned)
			end,
		})
	end
end

return GarageTiles
