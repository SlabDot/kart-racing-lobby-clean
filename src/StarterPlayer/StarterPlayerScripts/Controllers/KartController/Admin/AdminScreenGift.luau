--!strict
--@title: AdminScreenGift
--[[@description:
	The Gift screen: hand the selected target any catalogue entry or inventory item, or take one back.
	Pick a category, optionally filter by name, click a card -- it sends
	{ action = "gift", kind, id, qty, take } and AdminGifts decides whether it lands.

	The category tiles are all authored as "Action", so they are bound by their label rather than by
	child order.
]]

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local StateArt = require(Controllers.Shared.StateArt)
local CatalogKinds = Import("Config/CatalogKinds")
local ItemConfig = Import("Config/ItemConfig")
local ShopConfig = Import("Config/ShopConfig")
local AbilityConfigs = Import("Scripts/Abilities")
local AbilityCard = Import("AbilityCard")
local AdminKit = require(script.Parent.AdminKit)
local AdminScope = require(script.Parent.AdminScope)
local Msg = Import("Config/AdminMessages")

local AdminScreenGift = {}

-- Authored tile label -> CatalogKinds key. "Items" is not a catalogue kind (never owned, always
-- quantified), so it is resolved separately below.
local KIND_OF_LABEL = {
	["Karts"] = "Karts",
	["Abilities"] = "Abilities",
	["Paints"] = "Paints",
	["Kart Skins"] = "ModelSkins",
	["Ab. Skins"] = "AbilitySkins",
	["Items"] = "Items",
	-- Not authored in the Categories grid (it is three-wide and exactly two rows deep); a tile for it
	-- is built below, the same way the GIVE/TAKE arm is. Bound by label all the same, so authoring a
	-- real one later takes over from the built one.
	["Passes"] = "Passes",
}

type Entry = { id: string, name: string, image: string?, rarity: string? }

local function entriesOf(kind: string): { Entry }
	local out: { Entry } = {}
	if kind == "Items" then
		for id, item in ItemConfig.Items do
			table.insert(out, { id = id, name = item.name })
		end
	elseif kind == "Passes" then
		-- VIP and the two bundles. The card names the pass, not what is inside it -- the grant is the
		-- server's business (AdminGifts), and it is what actually lands.
		for _, row in ShopConfig.Gamepasses do
			table.insert(out, { id = row.name, name = row.title, rarity = row.rarity })
		end
	else
		-- adminIds, not ids: the admin-only abilities and the personal karts are exactly what this screen
		-- exists to hand over, and they are the ones no other surface will ever list.
		for _, id in CatalogKinds.adminIds(kind) do
			-- describe() hands back the tier too, and it is the only thing on this screen that says
			-- which of these are the dev-only entries — the list is otherwise one flat wall of cards.
			local name, rarity = CatalogKinds.describe(kind, id)
			local cfg = if kind == "Abilities" then AbilityConfigs.get(id) else nil
			table.insert(out, { id = id, name = name, image = cfg and cfg.Image, rarity = rarity })
		end
	end
	table.sort(out, function(a, b)
		return a.name < b.name
	end)
	return out
end

local function boxIn(parent: Instance, name: string): TextBox?
	local holder = parent:FindFirstChild(name)
	return if holder then holder:FindFirstChildWhichIsA("TextBox") else nil
end

-- Footer widgets, built from a spare category tile because that is the only thing on this screen that
-- ships the Selected/Unselected pair. Parented to the SCREEN rather than the Categories grid: the
-- grid is authored three-wide and exactly two rows deep, so a seventh cell would start a third row
-- hanging over the item list. The footer row is free either side of the centred Back button
-- (x 0.29..0.71), which is what these two x positions are.
local FOOTER_Y = 1.0169
local TILE_SIZE = UDim2.fromScale(0.24, 0.1089)
local TOGGLE_X = 0.16
local PASSES_X = 0.84

local function makeFooterTile(screen: Frame, template: GuiObject, name: string, x: number): (GuiObject, TextLabel?)
	local tile = template:Clone()
	tile.Name = name
	tile.Visible = true
	tile.AnchorPoint = Vector2.new(0.5, 0)
	tile.Position = UDim2.fromScale(x, FOOTER_Y)
	tile.Size = TILE_SIZE
	tile.Parent = screen
	return tile, AdminKit.title(tile)
end

function AdminScreenGift.build(screen: Frame, ctx: AdminKit.Ctx)
	local categories = screen:FindFirstChild("Categories")
	local grid = screen:FindFirstChild("Main") :: ScrollingFrame?
	local searchBox = boxIn(screen, "ItemName")
	local qtyBox = boxIn(screen, "Amount")
	local template = grid and AdminKit.template(grid, "Ability", "Frame")
	if not (categories and grid and template) then
		warn("[AdminScreenGift] Gift screen missing Categories / Main / Ability; screen disabled")
		return
	end
	AdminKit.hideAll(grid, "PADDING")
	AdminKit.hideAll(grid, "Ability") -- also catches the leftover caption label, not just the card
	-- The authored UIPadding is the whole reason this list couldn't be scrolled to its end:
	-- AutomaticCanvasSize doesn't count it, so the canvas came out exactly that much short of the
	-- content (measured at 39 cards: 888 content, 859 canvas). A grid can't take a slack tail the way
	-- a list can — an extra child is an extra CELL, which only adds height when it happens to wrap —
	-- so the inset is dropped instead, and the canvas then matches the content exactly.
	local inset = grid:FindFirstChildOfClass("UIPadding")
	if inset then
		inset:Destroy()
	end

	local currentKind = "Karts"
	local taking = false
	local cards: { GuiObject } = {}
	local tiles: { [string]: GuiObject } = {}

	local function render()
		for _, card in cards do
			card:Destroy()
		end
		cards = {}
		local needle = string.lower(if searchBox then searchBox.Text else "")
		local order = 0
		for _, entry in entriesOf(currentKind) do
			if #needle > 0
				and not string.find(string.lower(entry.name), needle, 1, true)
				and not string.find(string.lower(entry.id), needle, 1, true) then
				continue
			end
			order += 1
			local card = AdminKit.clone(template, grid, "Give_" .. entry.id, order)
			ctx.track(card)
			table.insert(cards, card)

			local name = AdminKit.title(card, "Ability")
			if name then
				name.Text = entry.name
			end
			AdminKit.icon(card, entry.image)
			-- Admin-tier entries (the personal karts, the dev-only abilities) wear the Admin green
			-- rather than the card's authored gold, so "this one is not part of the economy" is
			-- readable at a glance in a list that is mostly things players can actually buy.
			if entry.rarity == "Admin" then
				AbilityCard.paint(card, "Admin")
			end

			local btn = AdminKit.clicker(card)
			ctx.motion(btn)
			local kind, id = currentKind, entry.id
			ctx.bind(btn.Activated:Connect(function()
				local qty = if qtyBox then tonumber(qtyBox.Text) else nil
				local global = AdminScope.isGlobal()
				-- Two clicks for the two things that cannot be walked back: TAKE, which removes
				-- something a player may have paid for, and anything global -- the relay aims at
				-- EVERY player on EVERY server whatever the target rail has picked, so the rail is
				-- not the warning here, this line is.
				local confirm: string? = nil
				if taking then
					confirm = Msg.fill(Msg.Gift.ConfirmTake, {
						name = entry.name,
						who = if global then AdminScope.reach() else ctx.targetLabel(),
					})
				elseif global then
					confirm = Msg.fill(Msg.Gift.Confirm,
						{ name = entry.name, count = qty or 1, reach = AdminScope.reach() })
				end
				ctx.send({
					action = "gift", kind = kind, id = id, qty = qty, take = taking,
					scope = AdminScope.field(),
				}, confirm)
				if not (taking or global) then
					ctx.status(Msg.fill(Msg.Gift.Sent, { name = entry.name, who = ctx.targetLabel() }), true)
				end
			end))
		end
		if order == 0 then
			ctx.status("Nothing in " .. currentKind .. " matches that", false)
		end
	end

	local function setKind(kind: string)
		currentKind = kind
		for id, tile in tiles do
			StateArt.toggle(tile, id == kind, "Selected", "Unselected")
		end
		render()
	end

	local categoryTile: GuiObject? = nil
	for _, tile in categories:GetChildren() do
		if not tile:IsA("GuiObject") then
			continue
		end
		local label = AdminKit.title(tile)
		local kind = label and KIND_OF_LABEL[label.Text]
		if not kind then
			continue
		end
		categoryTile = tile
		tiles[kind] = tile
		local btn = AdminKit.clicker(tile)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			setKind(kind)
		end))
	end

	-- The passes (VIP, the bundles) have no authored tile, so one is built next to the arm. Skipped if
	-- a "Passes" tile is ever authored into the grid -- that one is already bound above.
	if categoryTile and not tiles.Passes then
		local tile, label = makeFooterTile(screen, categoryTile, "PassesCategory", PASSES_X)
		ctx.track(tile)
		if label then
			label.Text = "Passes"
		end
		tiles.Passes = tile
		local btn = AdminKit.clicker(tile)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			setKind("Passes")
		end))
	end

	if categoryTile then
		local toggle, toggleLabel = makeFooterTile(screen, categoryTile, "GiveTakeToggle", TOGGLE_X)
		ctx.track(toggle)
		local function paintMode()
			if toggleLabel then
				toggleLabel.Text = if taking then "TAKE" else "GIVE"
			end
			StateArt.toggle(toggle, taking, "Selected", "Unselected")
		end
		local btn = AdminKit.clicker(toggle)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			taking = not taking
			paintMode()
			ctx.status(if taking then Msg.Gift.TakeArmed else Msg.Gift.GiveArmed, not taking)
		end))
		paintMode()
	end

	if searchBox then
		ctx.bind(searchBox:GetPropertyChangedSignal("Text"):Connect(render))
	end
	setKind(currentKind)
end

return AdminScreenGift
