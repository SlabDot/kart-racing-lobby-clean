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
local AbilitySkins = require(script.Parent:WaitForChild("GarageAbilitySkins"))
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

-- Every tab (karts / abilities / paint / skins) builds through this so styling, arrows and scroll
-- stay uniform.
function GarageTiles.makeTile(order: number, title: string, sub: string, opts: { image: string?, emoji: string?, tint: Color3?, keepBg: boolean?, clearImage: boolean?, template: Instance?, accent: Color3, locked: boolean, selected: () -> boolean, activate: () -> () })
	local tmpl = (opts.template or ctx.template()) :: any
	local tile = tmpl:Clone() :: any
	tile.Name = "Tile" .. order
	tile.Visible = true
	tile.LayoutOrder = order
	-- Authored (Studio) tile layout: Slot.BG{ Icon, Name[Shadow].Name[Text], LockedIcon } + Slot.OuterGlow.
	-- Lookups are recursive because the art nests everything under BG; the template is shared by
	-- kart / ability / paint / skin tiles, hence `Icon`, not `KartIcon`.
	local nameShadow = tile:FindFirstChild("Name[Shadow]", true)
	if nameShadow then
		ctx.setDual(nameShadow:FindFirstChild("Name[Text]") :: TextLabel?, nameShadow :: TextLabel?, title)
	end
	local icon = tile:FindFirstChild("Icon", true)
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
	local selectEffect = tile:FindFirstChild("OuterGlow", true)
	if selectEffect then
		selectEffect.Visible = false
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
	tile.Parent = ctx.scroll()
	ctx.tiles[order] = { btn = tile, selectEffect = selectEffect, hoverBlur = hoverBlur, rarity = opts.accent, keepBg = opts.keepBg, locked = opts.locked, isSelected = opts.selected, activate = opts.activate }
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
			template = if owned then ctx.template() else ctx.templateLocked(),
			accent = RarityConfig.color(desc.Rarity),
			locked = false,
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
		GarageTiles.makeTile(order, look.name, if owned[id] then (Cfg.SHAPE_LABEL[shape] or "") else "🔒", {
			image = look.image,
			emoji = look.emoji,
			accent = Cfg.SHAPE_COLOR[shape] or W.BLUE,
			locked = false,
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
			tint = p.color,
			keepBg = true,
			clearImage = true,
			accent = p.color,
			locked = false, -- selectable: the arrows/panel can reach a locked paint to buy it
			selected = function()
				return p.id == ctx.selectedSkin()
			end,
			activate = function()
				ctx.onPickPaint(kartId, p.id, ownedKart, owned)
			end,
		})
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
	-- "Default" model = the kart's own model = NO skin; surfaced as a "None" tile.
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
		GarageTiles.makeTile(i, m.name, sub, {
			image = m.icon,
			emoji = if isNone then "⊘" else nil,
			accent = accent,
			locked = false, -- selectable: the arrows/panel can reach a locked skin to buy it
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
