--!strict
--@title: AdminScreenGift
--[[@description:
	The Gift screen: hand the selected target any catalogue entry or inventory item. Pick a category,
	optionally filter by name, click a card -- it sends { action = "gift", kind, id, qty } and
	AdminGifts decides whether it lands.

	The category tiles are all authored as "Action", so they are bound by their label rather than by
	child order.
]]

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local StateArt = require(Controllers.Shared.StateArt)
local CatalogKinds = Import("Config/CatalogKinds")
local ItemConfig = Import("Config/ItemConfig")
local AbilityConfigs = Import("Scripts/Abilities")
local AdminKit = require(script.Parent.AdminKit)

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
}

type Entry = { id: string, name: string, image: string? }

local function entriesOf(kind: string): { Entry }
	local out: { Entry } = {}
	if kind == "Items" then
		for id, item in ItemConfig.Items do
			table.insert(out, { id = id, name = item.name })
		end
	else
		local spec = CatalogKinds.Kinds[kind]
		if spec then
			for _, id in spec.ids() do
				local name = CatalogKinds.describe(kind, id)
				local cfg = if kind == "Abilities" then AbilityConfigs.get(id) else nil
				table.insert(out, { id = id, name = name, image = cfg and cfg.Image })
			end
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

	local currentKind = "Karts"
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
			local main = card:FindFirstChild("Main")
			local icon = main and main:FindFirstChild("AbilityIcon") :: ImageLabel?
			if icon and entry.image then
				icon.Image = entry.image
			end

			local btn = AdminKit.clicker(card)
			ctx.motion(btn)
			local kind, id = currentKind, entry.id
			ctx.bind(btn.Activated:Connect(function()
				local qty = if qtyBox then tonumber(qtyBox.Text) else nil
				ctx.send({ action = "gift", kind = kind, id = id, qty = qty })
				ctx.status(string.format("%s → %s", entry.name, ctx.targetLabel()), true)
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

	for _, tile in categories:GetChildren() do
		if not tile:IsA("GuiObject") then
			continue
		end
		local label = AdminKit.title(tile)
		local kind = label and KIND_OF_LABEL[label.Text]
		if not kind then
			continue
		end
		tiles[kind] = tile
		local btn = AdminKit.clicker(tile)
		ctx.motion(btn)
		ctx.bind(btn.Activated:Connect(function()
			setKind(kind)
		end))
	end

	if searchBox then
		ctx.bind(searchBox:GetPropertyChangedSignal("Text"):Connect(render))
	end
	setKind(currentKind)
end

return AdminScreenGift
