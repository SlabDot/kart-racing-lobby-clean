--[[
	StatsPanel — floating champion-stats card, anchored to the RIGHT edge,
	vertically centered. Matches TFT, where the champion info panel lives
	on the right side of the screen and reads at a glance from the board.

	Driven imperatively (no continuous state subscription):
	  :ShowForModel(model)  -- read ChampionId / Star / Items attrs and render
	  :Hide()               -- close the card

	Read-only. Data sources are the unit model's attributes + Champions /
	Items modules in ReplicatedStorage. No remote roundtrip.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local Champions = require(ReplicatedStorage:WaitForChild("Champions"))
local Items     = require(ReplicatedStorage:WaitForChild("Items"))

local COST_COLOR = {
	[1] = Color3.fromRGB(180, 180, 180),
	[2] = Color3.fromRGB(120, 200, 120),
	[3] = Color3.fromRGB(80, 160, 220),
	[4] = Color3.fromRGB(200, 100, 220),
	[5] = Color3.fromRGB(240, 200, 80),
}

local PANEL_W = 300
local PANEL_H = 260

local StatsPanel = Component.extend("StatsPanel")
Component.bindNew(StatsPanel)

local function parseItemsCsv(csv)
	local out = {}
	if not csv or csv == "" then return out end
	for chunk in string.gmatch(csv, "([^,]+)") do
		local trimmed = chunk:match("^%s*(.-)%s*$")
		if trimmed ~= "" then out[#out + 1] = trimmed end
	end
	return out
end

function StatsPanel:Render()
	local refs = self.refs

	return e("ScreenGui", {
		Name = "StatsPanel",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Children = {
			Primitives.Panel({
				Name = "Card",
				-- Right edge, vertically centered. Matches TFT's right-side
				-- champion info panel.
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -16, 0.5, 0),
				Size = UDim2.fromOffset(PANEL_W, PANEL_H),
				Visible = false,
				Ref = function(i) refs.card = i end,
				Padding = {
					PaddingLeft   = UDim.new(0, 12),
					PaddingRight  = UDim.new(0, 12),
					PaddingTop    = UDim.new(0, 10),
					PaddingBottom = UDim.new(0, 10),
				},
				Layout = {
					Type = "UIListLayout",
					FillDirection = Enum.FillDirection.Vertical,
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 6),
				},
				Children = {
					-- Header row: cost stripe + name + star icons
					e("Frame", {
						Name = "Header",
						BackgroundTransparency = 1,
						Size = UDim2.new(1, 0, 0, 24),
						LayoutOrder = 1,
						Children = {
							e("Frame", {
								Name = "CostStripe",
								Size = UDim2.fromOffset(4, 24),
								BackgroundColor3 = Color3.fromRGB(180, 180, 180),
								BorderSizePixel = 0,
								Ref = function(i) refs.costStripe = i end,
							}),
							Primitives.Label({
								Text = "—",
								Position = UDim2.fromOffset(10, 0),
								Size = UDim2.new(1, -10, 1, 0),
								Font = Theme.Font,
								TextSize = 18,
								TextXAlignment = Enum.TextXAlignment.Left,
								Ref = function(i) refs.name = i end,
							}),
						},
					}),
					-- Traits chip row
					Primitives.Label({
						Text = "",
						Size = UDim2.new(1, 0, 0, 14),
						LayoutOrder = 2,
						TextSize = 12,
						TextColor3 = Theme.Colors.TextMuted,
						TextXAlignment = Enum.TextXAlignment.Left,
						Ref = function(i) refs.traits = i end,
					}),
					-- Stats grid (HP / AD / AS / Range / Mana)
					Primitives.Label({
						Text = "",
						Size = UDim2.new(1, 0, 0, 60),
						LayoutOrder = 3,
						TextSize = 14,
						TextColor3 = Theme.Colors.Text,
						TextXAlignment = Enum.TextXAlignment.Left,
						TextYAlignment = Enum.TextYAlignment.Top,
						TextWrapped = true,
						Ref = function(i) refs.stats = i end,
					}),
					-- Ability block
					Primitives.Label({
						Text = "",
						Size = UDim2.new(1, 0, 0, 48),
						LayoutOrder = 4,
						TextSize = 13,
						TextColor3 = Theme.Colors.Text,
						TextXAlignment = Enum.TextXAlignment.Left,
						TextYAlignment = Enum.TextYAlignment.Top,
						TextWrapped = true,
						Ref = function(i) refs.ability = i end,
					}),
					-- Items row
					Primitives.Label({
						Text = "",
						Size = UDim2.new(1, 0, 0, 14),
						LayoutOrder = 5,
						TextSize = 12,
						TextColor3 = Theme.Colors.TextMuted,
						TextXAlignment = Enum.TextXAlignment.Left,
						Ref = function(i) refs.items = i end,
					}),
				},
			}),
		},
	})
end

function StatsPanel:ShowForModel(model)
	local refs = self.refs
	if not refs.card then return end
	if not model then self:Hide() return end

	local champId = model:GetAttribute("ChampionId")
	local def = champId and Champions.Get(champId)
	if not def then self:Hide() return end

	local star = model:GetAttribute("Star") or 1
	local stars = string.rep("★", star)
	local stats = Champions.CombatStats(champId, star) or {}

	-- Header
	refs.costStripe.BackgroundColor3 = COST_COLOR[def.cost] or Color3.fromRGB(180, 180, 180)
	refs.name.Text = string.format("%s  %s", def.name, stars)
	refs.name.TextColor3 = COST_COLOR[def.cost] or Theme.Colors.Text

	-- Traits
	refs.traits.Text = def.traits and table.concat(def.traits, " · ") or ""

	-- Stats block. We show base + items-adjusted values via the same path
	-- the sim uses (Champions.CombatStats already folds in star scaling;
	-- items are layered separately so we display them as the "+X" hint).
	local itemList = parseItemsCsv(model:GetAttribute("Items"))
	local agg = Items.AggregateStats(itemList) or {}
	local hp = math.floor((stats.hp or 0) + (agg.hp or 0))
	local ad = math.floor((stats.ad or 0) + (agg.ad or 0))
	local asVal = (stats.as or 0) * (1 + (agg.asMult or 0))
	refs.stats.Text = string.format(
		"HP %d   AD %d   AS %.2f\nRange %d   Mana %d   Cost %dg",
		hp, ad, asVal,
		stats.range or def.range or 0,
		def.ability and def.ability.manaCost or 0,
		def.cost or 0
	)

	-- Ability
	if def.ability then
		refs.ability.Text = string.format(
			"%s — %s",
			def.ability.name or "(ability)",
			def.ability.description or ""
		)
	else
		refs.ability.Text = "No ability."
	end

	-- Items list
	if #itemList == 0 then
		refs.items.Text = "Items: —"
	else
		local names = {}
		for _, id in ipairs(itemList) do
			local idef = Items.Get(id)
			names[#names + 1] = (idef and idef.name) or id
		end
		refs.items.Text = "Items: " .. table.concat(names, ", ")
	end

	refs.card.Visible = true
end

function StatsPanel:Hide()
	local refs = self.refs
	if refs.card then refs.card.Visible = false end
end

return StatsPanel
