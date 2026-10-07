--!strict
--@title: AdminScreenPicker
--[[@description:
	"Which one?" as a full screen: every kart or every ability as a card, with a search box, and a
	click that hands the answer back to whoever opened it.

	It exists because typing was the only way to name a thing. The Stock box wants a kart or ability
	name and the Force block's pickers cycle one step per click -- both assume you already know what
	exists, which is exactly what an admin opening a panel does not. Browsing IS the question here.

	Built on a runtime clone of the authored Gift screen, because that screen already is this shape: a
	category row, a search box, a scrolling grid of cards and a Back button. Nothing new is authored,
	and the two screens keep the same look for free.

	  AdminScreenPicker.open({ kinds = { "Karts" }, onPick = function(id, name) ... end })

	`open` returns to Main on a pick or on Back -- the caller sees a pick or nothing, and never has to
	care which screen the player is looking at.
]]

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local StateArt = require(Controllers.Shared.StateArt)
local AbilityConfigs = Import("Scripts/Abilities")
local KartConfigs = Import("Scripts/Kart/Config/KartConfigs")
local AdminKit = require(script.Parent.AdminKit)

local AdminScreenPicker = {}

export type Kind = "Karts" | "Abilities"

export type Request = {
	kinds: { Kind }, -- which tabs to offer; a single-entry list hides the row entirely
	onPick: (id: string, name: string, kind: Kind) -> (),
}

type Entry = { id: string, name: string, image: string? }

-- What each tab lists. Karts are gated on having a spawnable model, the same bar AdminVehicleSwap
-- applies, so the picker never offers one the server would refuse.
local function entriesOf(kind: Kind): { Entry }
	local out: { Entry } = {}
	if kind == "Karts" then
		local ReplicatedStorage = game:GetService("ReplicatedStorage")
		local base = ReplicatedStorage:FindFirstChild("KartTemplates")
		base = base and base:FindFirstChild("Base")
		for _, id in KartConfigs.allKartIds() do
			if base and base:FindFirstChild(id) then
				local cfg = KartConfigs.descriptorOf(id)
				table.insert(out, { id = id, name = (cfg and cfg.Name) or id })
			end
		end
	else
		for _, id in AbilityConfigs.playerIds() do
			local cfg = AbilityConfigs.get(id)
			table.insert(out, { id = id, name = (cfg and cfg.Name) or id, image = cfg and cfg.Image })
		end
	end
	table.sort(out, function(a, b)
		return a.name < b.name
	end)
	return out
end

local live: Request? = nil
local showScreen: ((string) -> ())? = nil
local setRequest: ((Request) -> ())? = nil

-- Open the picker. A second call replaces the first: there is one screen, and the caller that opened
-- it earlier is no longer the one being answered.
function AdminScreenPicker.open(request: Request)
	if not (showScreen and setRequest) then
		warn("[AdminScreenPicker] picker screen was never built; nothing to open")
		return
	end
	live = request
	setRequest(request)
	showScreen("Picker")
end

-- Back, or anything else that leaves. The caller is simply never called.
function AdminScreenPicker.cancel()
	live = nil
end

function AdminScreenPicker.build(screen: Frame, ctx: AdminKit.Ctx)
	local categories = screen:FindFirstChild("Categories")
	local grid = screen:FindFirstChild("Main") :: ScrollingFrame?
	local searchHolder = screen:FindFirstChild("ItemName")
	local searchBox = searchHolder and searchHolder:FindFirstChildWhichIsA("TextBox")
	local template = grid and AdminKit.template(grid, "Ability", "Frame")
	if not (categories and grid and template) then
		warn("[AdminScreenPicker] picker screen missing Categories / Main / Ability; picker disabled")
		return
	end
	AdminKit.hideAll(grid, "PADDING")
	AdminKit.hideAll(grid, "Ability")
	-- Same reason as the Gift screen: AutomaticCanvasSize does not count the authored inset, so the
	-- canvas comes out exactly that much short of the content and the last row cannot be reached.
	local inset = grid:FindFirstChildOfClass("UIPadding")
	if inset then
		inset:Destroy()
	end
	-- The quantity box is the Gift screen's; a picker has nothing to count.
	local amount = screen:FindFirstChild("Amount")
	if amount and amount:IsA("GuiObject") then
		amount.Visible = false
	end

	local currentKind: Kind = "Karts"
	local allowed: { [string]: boolean } = { Karts = true, Abilities = true }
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
			-- Name AND id, because an admin who half-remembers "kart5" should find it as readily as one
			-- who remembers "Truck".
			if #needle > 0
				and not string.find(string.lower(entry.name), needle, 1, true)
				and not string.find(string.lower(entry.id), needle, 1, true) then
				continue
			end
			order += 1
			local card = AdminKit.clone(template, grid, "Pick_" .. entry.id, order)
			ctx.track(card)
			table.insert(cards, card)

			local name = AdminKit.title(card, "Ability")
			if name then
				name.Text = entry.name
			end
			AdminKit.icon(card, entry.image)

			local btn = AdminKit.clicker(card)
			ctx.motion(btn)
			local id, label = entry.id, entry.name
			local kind: Kind = currentKind
			ctx.bind(btn.Activated:Connect(function()
				local request = live
				live = nil
				ctx.show("Main") -- back first, so the caller's own status line is what you land on
				if request then
					request.onPick(id, label, kind)
				end
			end))
		end
	end

	local function setKind(kind: Kind)
		currentKind = kind
		for name, tile in tiles do
			StateArt.toggle(tile, name == kind, "Selected", "Unselected")
		end
		if searchBox then
			searchBox.Text = ""
		end
		render()
	end

	for _, tile in categories:GetChildren() do
		if not tile:IsA("GuiObject") then
			continue
		end
		local label = AdminKit.title(tile)
		local text = label and label.Text
		if text ~= "Karts" and text ~= "Abilities" then
			-- The Gift screen's other categories mean nothing here, and a tile that does nothing is
			-- worse than one that is absent.
			tile.Visible = false
			continue
		end
		tiles[text] = tile
		local btn = AdminKit.clicker(tile)
		ctx.motion(btn)
		local kind: Kind = if text == "Karts" then "Karts" else "Abilities"
		ctx.bind(btn.Activated:Connect(function()
			if allowed[kind] then
				setKind(kind)
			end
		end))
	end

	if searchBox then
		searchBox.PlaceholderText = "search"
		ctx.bind(searchBox:GetPropertyChangedSignal("Text"):Connect(render))
	end

	setRequest = function(request: Request)
		allowed = {}
		for _, kind in request.kinds do
			allowed[kind] = true
		end
		for name, tile in tiles do
			-- One kind means there is nothing to choose between, so the row goes away rather than
			-- showing a single tile that cannot be unselected.
			tile.Visible = allowed[name] == true and #request.kinds > 1
		end
		setKind(if allowed[currentKind] then currentKind else request.kinds[1])
	end
	showScreen = ctx.show
	setKind(currentKind)
end

return AdminScreenPicker
