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
local NewBadge = require(Controllers:WaitForChild("Shared"):WaitForChild("NewBadge"))
local RarityPaint = require(Controllers:WaitForChild("Shared"):WaitForChild("RarityPaint"))
local AbilityConfigs = require(Shared.Abilities)
local KartShopConfig = require(Config.KartShopConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local RarityConfig = require(Config.RarityConfig)
local Cfg = require(script.Parent:WaitForChild("KartShowcaseConfig"))
local Data = require(script.Parent:WaitForChild("GarageData"))
local Stock = require(script.Parent:WaitForChild("GarageStock"))
local GarageAudio = require(script.Parent:WaitForChild("GarageAudio"))
local GarageNew = require(script.Parent:WaitForChild("GarageNew"))
local GarageNewMap = require(script.Parent:WaitForChild("GarageNewMap"))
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
	kartTileLook: (any) -> (string, string),
	onPickKart: (number, boolean?) -> (),
	onPickAbility: (number) -> (),
	onPickPaint: (string, string, boolean, boolean) -> (),
	onPickModelSkin: (string, string, boolean, boolean) -> (),
	onCustomise: () -> (),
	-- Equips whatever the tap just selected. Equip-only by construction (GarageActions.equipSelected),
	-- so a tap on a locked tile can never reach a purchase.
	onEquip: () -> (),
}

local GarageTiles = {}

-- How far down the slot's right edge the "new" dot sits, as a fraction of the tile's height. The
-- buttons keep it on the corner (0); a tile is tall enough that the corner reads as floating beside
-- the rail rather than on the item.
local NEW_DOT_Y = 0.22

-- A locked tile keeps its TIER and loses its BRIGHTNESS: the same treatment the icon already gets,
-- where ImageColor3 MULTIPLIES the artwork by Cfg.TILE_LOCKED_TINT. Applied to the colours the card
-- art is built from, so the whole tile dims as one piece.
--
-- Replacing the tier with a flat grey was tried and is wrong: this design draws no rarity text on a
-- tile (makeTile takes a `sub`, the authored SlotHolder has nowhere to put it), so the card colour is
-- the ONLY thing carrying rarity — grey it and a locked Legendary is indistinguishable from a locked
-- Common. Dimming keeps the hue and still reads as "not yours".
-- Every piece of card art under Background, so the WHOLE card dims rather than just the panel: the
-- authored slot is a stack (BG, InnerStroke, Halftone, OuterStroke, OuterGlow) and tinting one of
-- them leaves the others lit over the top of it.
--
-- The padlock is deliberately not in here — it is the thing SAYING locked, so it stays bright. The
-- icon is handled on its own line, because a paint swatch opts out of that one.
local function dimmableArt(tile: Instance): { ImageLabel }
	local nodes: { ImageLabel } = {}
	local background = tile:FindFirstChild("Background", true)
	if background then
		for _, d in background:GetDescendants() do
			if d:IsA("ImageLabel") then
				table.insert(nodes, d)
			end
		end
	end
	return nodes
end

local function multiply(a: Color3, b: Color3): Color3
	return Color3.new(a.R * b.R, a.G * b.G, a.B * b.B)
end

-- Copied off UpdatedSprays.Default, the artist's own can: white bodywork, black trim.
local DEFAULT_BODY = Color3.fromRGB(248, 248, 248)
local DEFAULT_TRIM = Color3.fromRGB(17, 17, 17)

-- The angle StarterGui.KartsGarage's SlotHolder ships on all three of its rarity gradients (BG,
-- BG.InnerStroke, OuterGlow). Written rather than left alone so a tier repaint can't inherit whatever a
-- re-import leaves behind, and one number so the three layers of a tile can never disagree.
local TILE_ROTATION = 90


local ctx: Ctx

local newBound = false

function GarageTiles.init(c: Ctx)
	ctx = c
	-- A crate opened, a gift delivered or a code redeemed WITH the garage already up has to dot the tile
	-- it just granted. Bound once, not per init: init re-runs on every open and the tile table it walks
	-- is the live one, so a second subscription would only repaint everything twice.
	if not newBound then
		newBound = true
		GarageNew.onChanged(GarageTiles.repaintLocks)
	end
end

-- Re-hue the authored tile art. The template is a single hard-coded orange, so without this every
-- kart, ability and skin card looks identical whatever its tier.
--
-- A tile that HAS a tier goes through RarityPaint — the same body/rim/halo the in-race ability bar,
-- the pickers and the shop shelves take — so a Legendary reads as the same Legendary wherever the
-- player meets it. Only the ones with no row on the ladder (a paint, the "None" skin) fall back to
-- re-hueing their own accent, because their colour IS the product and no tier describes it.
--
-- The three layers are PINNED rather than found by name: this tile's stack hangs under a `Background`
-- holder, which is also the name a shop card gives its body.
--
-- The tier path takes the card's COLOURS but the rail's own angle: a tile is short and wide, so the
-- card's 40 crosses it corner to corner and drags the tier's dark ends across the icon. The accent
-- fallback keeps whatever angle the art shipped. Static either way — nothing here ANIMATES rotation,
-- which is what once made the selected tile's halo read as a spinning smear rather than "you are here".
--
-- `cardAngle` takes the ABILITY CARD's rake instead of the rail's: the ability-skin and spray rails sell
-- the same tiers the in-race bar shows, so their tiles wear the card's own angle rather than a second
-- reading of the same Legendary.
local function paintRarity(tile: Instance, accent: Color3, trim: Color3?, rarity: string?, cardAngle: boolean?)
	-- An item with TWO colours (Default is white bodywork over black trim) paints its card as the ramp
	-- BETWEEN them, so the tile shows what the can shows — that wins over a tier it doesn't have.
	local bg = tile:FindFirstChild("BG", true)
	RarityPaint.card(tile :: GuiObject, rarity, {
		body = bg or {},
		rim = (bg and bg:FindFirstChild("InnerStroke")) or {},
		glow = tile:FindFirstChild("OuterGlow", true) or {},
		-- Only the tier path is re-raked: an accent tile keeps whatever angle the art shipped.
		rotation = if not rarity then nil elseif cardAngle then RarityConfig.CARD_ROTATION else TILE_ROTATION,
		accent = accent,
		trim = trim,
	})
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
		-- The tick rides the same pass: equipping is the other thing that changes a tile without
		-- changing the LIST, and rebuilding the rail to move one badge throws away the scroll position.
		if t.isEquipped and t.paintEquipped then
			t.paintEquipped(t.isEquipped() == true)
		end
		-- ...and so does the "new" dot, for the same reason: a grant landing while the rail is open
		-- changes one badge, not the roster.
		if t.paintNew and t.stillNew then
			t.paintNew(t.stillNew())
		end
	end
end

-- `showLock` is a PREDICATE, not a value, and the padlock is toggled on the tile rather than baked in
-- by cloning a locked template. Buying something can then just re-ask every tile (repaintLocks) instead
-- of rebuilding the rail — which re-dealt every tile with a stagger and threw away the scroll position
-- to change one badge.
-- `newEntry` names the profile list + id this tile stands for ({ key = "OwnedKartSkins", id = … }), which
-- is all GarageNew needs to answer whether it is still unread. Nil = a tile with nothing to be new about.
function GarageTiles.makeTile(order: number, title: string, sub: string, opts: { image: string?, emoji: string?, tint: Color3?, keepBg: boolean?, clearImage: boolean?, template: Instance?, accent: Color3, trim: Color3?, rarity: string?, cardAngle: boolean?, locked: boolean, showLock: (() -> boolean)?, offered: (() -> boolean)?, equipped: (() -> boolean)?, newEntry: { key: string, id: string, scope: string? }?, newCount: (() -> number)?, selected: () -> boolean, activate: () -> () })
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
	-- Only the LIT half is tracked. On the shadow-twin design the parent is the drop shadow, and a
	-- greyed shadow is just a second washed-out word behind the first.
	local titleLabel: TextLabel? = nil
	if nameShadow then
		titleLabel = nameShadow:FindFirstChild("Name[Text]") :: TextLabel?
		ctx.setDual(titleLabel, nameShadow :: TextLabel?, title)
	else
		local flat = tile:FindFirstChild("Title", true)
		if flat and flat:IsA("TextLabel") then
			titleLabel = flat :: TextLabel
			flat.Text = title
		end
	end
	-- Captured before anything greys it, so unlocking restores what the art shipped rather than white.
	local titleRest = if titleLabel then titleLabel.TextColor3 else nil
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
	-- The tier is painted ONCE and always true. Locking never re-hues it — it multiplies the art on
	-- top (below), so the gradients keep the rarity and simply go darker. Painting a grey tier instead
	-- made every locked card identical, which is the one thing this rail cannot afford: the authored
	-- slot has nowhere to print a rarity word (makeTile takes a `sub` and drops it), so colour is the
	-- only rarity signal a tile has.
	paintRarity(tile, opts.accent, opts.trim, opts.rarity, opts.cardAngle)
	local shine = tile:FindFirstChild("Shine", true)
	-- Captured per node: the art does not ship uniformly white, and unlocking has to put back what the
	-- designer chose rather than a guess.
	local art = dimmableArt(tile)
	local artRest: { [ImageLabel]: Color3 } = {}
	for _, node in art do
		artRest[node] = node.ImageColor3
	end

	-- Rides the lock rather than being applied once at build: buying re-asks every tile
	-- (repaintLocks) instead of rebuilding the rail, and a card left bright under a padlock — or dim
	-- after a purchase — is the whole reason that path exists.
	-- STOCK WORD. Authored on the slot as `InStock` ("*in stock*"), and it answers the question the
	-- padlock cannot: not "do you own this" but "is it buyable right now". It ships Visible from the art,
	-- so it is driven on EVERY tile rather than only on the ones that offer -- otherwise a strip with no
	-- notion of stock would wear the word on all of it.
	local stockWord = tile:FindFirstChild("InStock", true)

	local function paintLock(locked: boolean)
		local tint = Cfg.TILE_LOCKED_TINT
		-- The padlock and the grey answer two different questions. The padlock is OWNERSHIP: you do not
		-- have this. The grey is REACH: nothing is selling it to you today. Something on a shelf right
		-- now wears NEITHER: full-brightness art, and the "*in stock*" word where the padlock would be,
		-- which says the useful half (buy it now) rather than the discouraging one. The rail reads as a
		-- shop rather than a wall of things you can't have, and it agrees with the CTA, which is already
		-- quoting a price for exactly these.
		local offered = opts.offered ~= nil and opts.offered() == true
		local dim = locked and not offered
		-- Both only on something you do not already own: the shelf keeps offering karts that are already
		-- in your garage, and neither the word nor the padlock has anything to say about those.
		local onShelf = offered and locked
		if stockWord and stockWord:IsA("GuiObject") then
			stockWord.Visible = onShelf
		end
		if lockIcon and lockIcon:IsA("GuiObject") then
			lockIcon.Visible = locked and not onShelf
		end
		if icon and icon:IsA("ImageLabel") and not opts.clearImage then
			icon.ImageColor3 = if dim then tint else Color3.new(1, 1, 1)
		end
		for _, node in art do
			node.ImageColor3 = if dim then tint else artRest[node]
		end
		-- The halo is the one piece already carrying the tier as a flat colour rather than a ramp, so
		-- it takes the multiply by hand instead of through its own ImageColor3.
		if shine and shine:IsA("ImageLabel") then
			shine.ImageColor3 = if dim then multiply(opts.accent, tint) else opts.accent
		end
		if titleLabel and titleRest then
			titleLabel.TextColor3 = if dim then multiply(titleRest, tint) else titleRest
		end
	end
	-- EQUIPPED TICK. The authored slot carries it (SlotHolder.Equipped) and it replaces the CTA's Equip
	-- button: the rail says what is on, per item, instead of one button describing whichever tile
	-- happens to be focused. A strip that has no notion of "equipped" (locked karts on the buy rail)
	-- passes no predicate and the tick simply never shows.
	local tick = tile:FindFirstChild("Equipped", true)
	-- The tick ships a UIShadow. Hiding the label should take its shadow with it, but the effect
	-- carries its own Enabled and is the kind of thing that leaves a shadow floating under a badge
	-- that is not there, so both are driven rather than one being trusted to imply the other.
	local tickShadow = if tick then tick:FindFirstChildOfClass("UIShadow") else nil
	local function paintEquipped(on: boolean)
		if tick and tick:IsA("GuiObject") then
			tick.Visible = on
		end
		if tickShadow then
			tickShadow.Enabled = on
		end
	end
	paintEquipped(opts.equipped ~= nil and opts.equipped() == true)

	-- NEW DOT. Authored as `Notification` on the slot when the art ships one; the current SlotHolder
	-- does NOT, which is why this badge never appeared — so NewBadge clones the lobby hotbar's own dot
	-- onto the tile instead. Same art either way, and the player meets it first on the button that
	-- brought them here.
	--
	-- A rail whose items have no profile list behind them (the buy shelf's stock offers) asks nothing
	-- and never dots.
	local authored = tile:FindFirstChild("Notification", true)
	local setNewArt: ((number) -> ())? = nil
	if authored and authored:IsA("GuiObject") then
		local shadow = authored:FindFirstChildOfClass("UIShadow")
		NewBadge.fitAuthored(authored) -- writes the mark, and cuts it to phone size on touch
		setNewArt = function(n: number)
			local on = n > 0
			if on and not authored.Visible then
				UIAnim.punch(authored, 1.35) -- only on the way IN; a repaint pass must not re-pop it
			end
			authored.Visible = on
			if shadow then
				shadow.Enabled = on
			end
		end
	else
		setNewArt = NewBadge.mount(tile, NEW_DOT_Y)
	end
	-- `newCount` widens the question past this tile's own entry: a kart is the DOOR to its skins, so it
	-- counts anything unread underneath (GarageNewMap). Tiles that are only ever themselves — a spray,
	-- a skin — leave it nil and fall back to their own entry, which is 1 or nothing.
	local function stillNew(): number
		if opts.newCount then
			return opts.newCount()
		end
		if opts.newEntry and GarageNew.isNew(opts.newEntry.key, opts.newEntry.id, opts.newEntry.scope) then
			return 1
		end
		return 0
	end
	local function paintNew(n: number)
		if setNewArt then
			setNewArt(n)
		end
	end
	paintNew(stillNew())

	paintLock(showLock)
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
		-- The click is what reads it, not focusing or scrolling past it — "pana nu apas pe el". Marked
		-- before activate() so the dot is already gone by the time the content swap animates.
		if opts.newEntry then
			GarageNew.markSeen(opts.newEntry.key, opts.newEntry.id, opts.newEntry.scope)
			-- Re-ASKED rather than forced off: a kart tile also stands for the skins behind it, and
			-- those are not read by opening their door. Clicking it clears the kart and leaves the dot
			-- saying there is still something in there.
			paintNew(stillNew())
		end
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
	ctx.tiles[order] = { btn = tile, slot = slot, icon = icon, selectEffect = selectEffect, hoverBlur = hoverBlur, rarity = opts.accent, keepBg = opts.keepBg, locked = opts.locked, isSelected = opts.selected, activate = opts.activate, showLock = opts.showLock, paintLock = paintLock, isEquipped = opts.equipped, paintEquipped = paintEquipped, newEntry = opts.newEntry, paintNew = paintNew, stillNew = stillNew }
end

function GarageTiles.buildKartTiles()
	if not (ctx.scroll() and ctx.template()) then
		return
	end
	local ownedKarts = Data.ownedKartSet()
	for i, desc in ctx.roster do
		local owned = ownedKarts[desc.Id] == true
		local name, rarity = ctx.kartTileLook(desc)
		GarageTiles.makeTile(i, name, rarity, {
			image = ctx.kartTileImage(desc),
			accent = RarityConfig.color(rarity),
			rarity = rarity,
			locked = false,
			-- Re-read live, not captured: buying this kart repaints the badge without a rebuild.
			showLock = function()
				return Data.ownedKartSet()[desc.Id] ~= true
			end,
			offered = function()
				return Stock.offered("Karts", desc.Id)
			end,
			equipped = function()
				return Data.equippedKart() == desc.Id
			end,
			newEntry = { key = "OwnedKarts", id = desc.Id },
			-- The kart is also the way in to its model skins, so the tile counts those too.
			newCount = function()
				return GarageNewMap.kart(desc.Id)
			end,
			selected = function()
				return i == ctx.index()
			end,
			activate = function()
				-- FOCUS ONLY. The kart strip keeps its EQUIP button, so a tap here must not equip as
				-- well — clicking along the rail would re-equip every kart you passed. Sprays and skins
				-- are the ones that equip on tap, because they have no button of their own.
				--
				-- It also never opens a strip: the row's SKINS / SPRAYS buttons are the only way in, so
				-- a second tap on the same tile can't mean something different from the first.
				ctx.onPickKart(i, true)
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
		-- The targeting shape whether or not it is yours: the padlock badge is what says locked.
		GarageTiles.makeTile(order, look.name, Cfg.SHAPE_LABEL[shape] or "", {
			image = look.image,
			emoji = look.emoji,
			accent = RarityConfig.color(abilityRarity),
			rarity = abilityRarity,
			locked = false,
			showLock = function()
				return Data.ownedAbilitySet()[aid] ~= true
			end,
			offered = function()
				return Stock.offered("Abilities", aid)
			end,
			newEntry = { key = "OwnedAbilities", id = aid },
			newCount = function()
				return GarageNewMap.ability(aid)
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
	-- Default's swatch is the artist's own Default can (UpdatedSprays.Default): white bodywork over
	-- black trim. It is NOT a KartShopConfig row and must not become one — applySkin reads "Default"
	-- as "strip the wrap and restore the kart's authored look", so a row here would make it paint
	-- instead of restore. The two colours are copied rather than read off the staging model, which
	-- lives in Workspace and is not shipped content.
	local paints = { { id = "Default", name = "Default", color = DEFAULT_BODY, trim = DEFAULT_TRIM } }
	for _, skin in KartShopConfig.Skins do
		table.insert(paints, { id = skin.Id, name = skin.Name, color = skin.Color })
	end
	for i, p in paints do
		local owned = p.id == "Default" or Data.ownsSkin(p.id, kartId)
		local equipped = Data.equippedSkinOf(kartId) == p.id
		GarageTiles.makeTile(i, p.name, if equipped and owned then "✓ ON" else "PAINT", {
			keepBg = true,
			clearImage = true,
			accent = p.color,
			trim = p.trim, -- only Default carries one; every wrap sells on its single colour
			-- A spray HAS a tier (it is what prices it), so the plate behind it says so. Default is the
			-- absence of a wrap rather than a Common one — it keeps its own two-colour can.
			rarity = if p.id == "Default" then nil else KartShopConfig.rarityOf(p.id),
			cardAngle = true,

			locked = false, -- selectable: the arrows/panel can reach a locked paint to buy it
			showLock = function()
				return not (p.id == "Default" or Data.ownsSkin(p.id, kartId))
			end,
			offered = function()
				return Stock.offered("Paints", p.id)
			end,
			equipped = function()
				return Data.equippedSkinOf(kartId) == p.id
			end,
			-- Default is not a profile entry (it is the absence of a wrap), so it can never be new.
			-- Scoped: a paint can be owned on this kart alone, and an unscoped dot showed up on all of them.
			newEntry = if p.id == "Default" then nil else { key = "OwnedKartSkins", id = p.id, scope = kartId },
			selected = function()
				return p.id == ctx.selectedSkin()
			end,
			activate = function()
				ctx.onPickPaint(kartId, p.id, ownedKart, owned)
				ctx.onEquip() -- tapping a slot IS equipping now; the Equip button is gone
			end,
		})
		-- The wrap sells itself in the can rather than as a colour block: a swatch could only ever show
		-- `Color`, which says nothing about the wraps whose product is a texture or a finish.
		local entry = ctx.tiles[i]
		if entry then
			-- Which spray this tile IS. The rail is a list of anonymous slots otherwise -- makeTile is
			-- handed a display name, not an id -- and the onboarding guide has to find one tile by id.
			entry.paintId = p.id
		end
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
		-- The TIER, owned or not — the padlock badge says locked, this says what it is. Same rule as the
		-- info panel's rarity line.
		local sub
		if isNone then
			sub = if equipped and owned then "✓ None" else "None"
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
			offered = function()
				return Stock.offered("ModelSkins", m.id)
			end,
			equipped = function()
				return Data.equippedModelSkinOf(kartId) == m.id
			end,
			-- "None" is the kart's own model, not a grant, so it has no profile entry to be new about.
			newEntry = if isNone then nil else { key = "OwnedKartModelSkins", id = m.id },
			selected = function()
				return m.id == ctx.selectedModelSkin()
			end,
			activate = function()
				ctx.onPickModelSkin(kartId, m.id, ownedKart, owned)
				ctx.onEquip()
			end,
		})
	end
end

return GarageTiles
